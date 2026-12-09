import AppKit
import Foundation
import os

/// 触控设备与手势引擎总控中心
public final class MultitouchDeviceManager: @unchecked Sendable {
    public typealias DiagnosticHandler = @Sendable (ActiveTouchSnapshot) -> Void
    public typealias GestureEventHandler = @Sendable (GestureKind, GestureAction, Bool) -> Void
    public typealias ClickDecisionDebugHandler = @Sendable (String) -> Void
    public typealias DevicesChangedHandler = @Sendable () -> Void

    private let bridge = MultitouchBridge.shared()
    private let engine = MultiDeviceGestureEngine()
    private let engineLock = OSAllocatedUnfairLock()
    private let snapshotLock = OSAllocatedUnfairLock<ActiveTouchSnapshot>(initialState: .empty)

    private let actionDispatcher: ActionDispatcher
    private let hidButtonMonitor = IOHIDButtonMonitor()
    private var hotplugMonitor: MultitouchHotplugMonitor?
    private var eventTapInterceptor: EventTapInterceptor?

    private let diagnosticLock = OSAllocatedUnfairLock(initialState: DiagnosticSubscriber())
    private var gestureEventHandler: GestureEventHandler?
    private var clickDecisionDebugHandler: ClickDecisionDebugHandler?
    private var devicesChangedHandler: DevicesChangedHandler?

    private var wakeObservers: [NSObjectProtocol] = []
    private var reloadWorkItem: DispatchWorkItem?
    private let reloadQueue = DispatchQueue(label: "com.vincentchyu.motitouch.reload")

    private struct DiagnosticSubscriber {
        var handler: DiagnosticHandler?
        var lastEmitTime: CFAbsoluteTime = 0
        /// 诊断面板刷新上限 30fps（间隔约 33ms），避免高频刷新污染主线程
        let minInterval: CFAbsoluteTime = 1.0 / 30.0
    }

    public init(actionDispatcher: ActionDispatcher) {
        self.actionDispatcher = actionDispatcher
        self.hotplugMonitor = MultitouchHotplugMonitor(queue: reloadQueue) { [weak self] in
            self?.scheduleDeviceReload(delay: 1.0)
        }
        observeSystemWakeNotifications()
    }

    deinit {
        stop()
        for observer in wakeObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    public var isMultitouchFrameworkAvailable: Bool {
        bridge.isAvailable
    }

    public var connectedDeviceCount: Int {
        Int(bridge.connectedDeviceCount)
    }

    public var isEventTapRunning: Bool {
        eventTapInterceptor?.isRunning ?? false
    }

    public var isHIDButtonMonitorRunning: Bool {
        hidButtonMonitor.isRunning
    }

    public var hidOpenStatusHex: String {
        hidButtonMonitor.lastOpenStatusHex
    }

    public var hidDeviceNames: [String] {
        hidButtonMonitor.openedDeviceNames
    }

    /// 更新手势配置（同步推送给动作调度器与多设备状态机阈值）
    public func applyConfig(_ config: MotiTouchConfig) {
        actionDispatcher.updateConfig(config)
        engineLock.withLock {
            engine.updateThresholds(config.thresholds)
        }
    }

    /// 开启/关闭本应用前台触控雷达演练屏蔽模式
    public func setDryRunInSelfApp(_ enabled: Bool) {
        actionDispatcher.setDryRunInSelfApp(enabled)
    }

    /// 设置手势触发提示回调（仅用于菜单栏/设置页展示最近一次触发名称）
    public func setGestureEventHandler(_ handler: @escaping GestureEventHandler) {
        gestureEventHandler = handler
    }

    /// 设置点击事件放行/拦截调试回调（用于触控雷达排查三指拖拽与物理点按判定）
    public func setClickDecisionDebugHandler(_ handler: @escaping ClickDecisionDebugHandler) {
        clickDecisionDebugHandler = handler
    }

    /// 设置触控设备数量或热插拔状态变更回调（供 UI 刷新设备数与监听态）
    public func setDevicesChangedHandler(_ handler: @escaping DevicesChangedHandler) {
        devicesChangedHandler = handler
    }

    /// 按需订阅诊断帧（仅在触控雷达界面可见时启用，退出立即传 nil 退订）
    public func setDiagnosticHandler(_ handler: DiagnosticHandler?) {
        diagnosticLock.withLock {
            $0.handler = handler
            $0.lastEmitTime = 0
        }
    }

    /// 启动底层多点触控监听与物理点按拦截
    @discardableResult
    public func start() -> Bool {
        if eventTapInterceptor == nil {
            eventTapInterceptor = EventTapInterceptor(
                actionDispatcher: actionDispatcher,
                snapshotProvider: { [weak self] in
                    self?.snapshotLock.withLock { $0 } ?? .empty
                },
                hardwareButtonStateProvider: { [weak self] in
                    self?.hidButtonMonitor.currentSnapshot() ?? (false, false, false, 0)
                },
                onPhysicalClickConsumed: { [weak self] in
                    guard let self else { return }
                    self.engineLock.withLock {
                        self.engine.markPhysicalClickConsumed()
                    }
                },
                onSystemDragPassthrough: { [weak self] in
                    guard let self else { return }
                    let updatedSnapshot = self.engineLock.withLock {
                        self.engine.markSystemThreeFingerDragDetected()
                    }
                    self.snapshotLock.withLock { $0 = updatedSnapshot }
                },
                onGestureTriggered: { [weak self] gesture, action, isSimulated in
                    self?.gestureEventHandler?(gesture, action, isSimulated)
                },
                onClickDecisionDebug: { [weak self] debugMessage in
                    self?.clickDecisionDebugHandler?(debugMessage)
                }
            )
        }

        _ = hotplugMonitor?.start()
        _ = hidButtonMonitor.start()
        _ = eventTapInterceptor?.start()

        return bridge.start { [weak self] deviceID, timestamp, touchesPtr, count in
            guard let self else { return }
            self.handleBridgeFrame(deviceID: deviceID, timestamp: timestamp, touchesPtr: touchesPtr, count: count)
        }
    }

    /// 停止监听与事件拦截
    public func stop() {
        reloadWorkItem?.cancel()
        reloadWorkItem = nil
        hotplugMonitor?.stop()
        bridge.stop()
        eventTapInterceptor?.stop()
        hidButtonMonitor.stop()
        engineLock.withLock {
            engine.reset()
        }
        snapshotLock.withLock { $0 = .empty }
    }

    /// 刷新事件拦截器与硬件按键监听（用户在系统设置授予权限后调用）
    @discardableResult
    public func refreshEventTap() -> Bool {
        _ = hidButtonMonitor.start()
        return eventTapInterceptor?.start() ?? false
    }

    private func handleBridgeFrame(
        deviceID: UInt64,
        timestamp: Double,
        touchesPtr: UnsafePointer<MTBridgeTouch>?,
        count: Int32
    ) {
        var points: [TouchPoint] = []
        if let touchesPtr, count > 0 {
            points.reserveCapacity(Int(count))
            for idx in 0..<Int(count) {
                let raw = touchesPtr[idx]
                let phase = TouchPhase(rawValue: raw.state) ?? .notTracking
                points.append(
                    TouchPoint(
                        id: raw.identifier,
                        x: Double(raw.x),
                        y: Double(raw.y),
                        size: Double(raw.size),
                        density: Double(raw.density),
                        phase: phase
                    )
                )
            }
        }

        let frame = TouchFrame(timestamp: timestamp, points: points)
        let result = engineLock.withLock {
            engine.process(deviceID: deviceID, frame: frame)
        }

        snapshotLock.withLock { $0 = result.snapshot }

        if let triggered = result.triggeredGesture {
            let notifyHandler = gestureEventHandler
            actionDispatcher.dispatchIfActive(gesture: triggered) { executedAction, isSimulated in
                notifyHandler?(triggered, executedAction, isSimulated)
            }
        }

        emitDiagnosticIfSubscribed(snapshot: result.snapshot)
    }

    private func emitDiagnosticIfSubscribed(snapshot: ActiveTouchSnapshot) {
        let now = CFAbsoluteTimeGetCurrent()
        let callback: DiagnosticHandler? = diagnosticLock.withLock { state in
            guard let handler = state.handler else { return nil }
            // 当手指全部归零时直接放行，确保雷达画面干净归零
            if snapshot.activeCount == 0 || (now - state.lastEmitTime) >= state.minInterval {
                state.lastEmitTime = now
                return handler
            }
            return nil
        }
        callback?(snapshot)
    }

    /// 监听合盖休眠唤醒与屏幕唤醒，停用失效设备句柄并延迟 0.5s 重建
    private func observeSystemWakeNotifications() {
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.scheduleDeviceReload(delay: 0.5)
            }
            wakeObservers.append(token)
        }
    }

    private func scheduleDeviceReload(delay: Double) {
        reloadQueue.async { [weak self] in
            guard let self else { return }
            self.reloadWorkItem?.cancel()
            self.bridge.stop()
            self.engineLock.withLock {
                self.engine.reset()
            }
            self.snapshotLock.withLock { $0 = .empty }

            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                _ = self.bridge.reloadDevices()
                if !self.bridge.isRunning {
                    _ = self.bridge.start { [weak self] deviceID, timestamp, touchesPtr, count in
                        self?.handleBridgeFrame(deviceID: deviceID, timestamp: timestamp, touchesPtr: touchesPtr, count: count)
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    _ = self.hidButtonMonitor.start()
                    _ = self.eventTapInterceptor?.start()
                    self.devicesChangedHandler?()
                }
            }
            self.reloadWorkItem = work
            self.reloadQueue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }
}
