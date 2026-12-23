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
    private var hotplugMonitor: MultitouchHotplugMonitor?
    private var eventTapInterceptor: EventTapInterceptor?

    private let diagnosticLock = OSAllocatedUnfairLock(initialState: DiagnosticSubscriber())
    private let tapSequenceLock = OSAllocatedUnfairLock(initialState: TapSequenceRuntimeState())
    private let tapSequenceQueue = DispatchQueue(label: "com.vincentchyu.motitouch.tap-sequence", qos: .userInteractive)
    private var gestureEventHandler: GestureEventHandler?
    private var clickDecisionDebugHandler: ClickDecisionDebugHandler?
    private var devicesChangedHandler: DevicesChangedHandler?

    private var wakeObservers: [NSObjectProtocol] = []
    private var reloadWorkItem: DispatchWorkItem?
    private let reloadQueue = DispatchQueue(label: "com.vincentchyu.motitouch.reload")
    private let reloadQueueKey = DispatchSpecificKey<UInt8>()
    private let reloadGeneration = OSAllocatedUnfairLock<UInt64>(initialState: 0)

    private struct DiagnosticSubscriber {
        var handler: DiagnosticHandler?
        var lastEmitTime: CFAbsoluteTime = 0
        /// 诊断面板刷新上限 30fps（间隔约 33ms），避免高频刷新污染主线程
        let minInterval: CFAbsoluteTime = 1.0 / 30.0
    }

    private struct TapSequenceKey: Hashable, Sendable {
        let deviceID: UInt64
        let id: UInt64
    }

    private struct TapSequenceRuntimeState: @unchecked Sendable {
        var recognizers: [UInt64: TapSequenceRecognizer] = [:]
        var timeoutWorkItems: [TapSequenceKey: SendableBox<DispatchWorkItem>] = [:]
    }

    public init(actionDispatcher: ActionDispatcher) {
        self.actionDispatcher = actionDispatcher
        reloadQueue.setSpecific(key: reloadQueueKey, value: 1)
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

    /// 设置点击事件放行/拦截调试回调（用于触控雷达排查四指物理点按判定）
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
        cancelScheduledReload()

        if eventTapInterceptor == nil {
            eventTapInterceptor = EventTapInterceptor(
                actionDispatcher: actionDispatcher,
                snapshotProvider: { [weak self] in
                    self?.snapshotLock.withLock { $0 } ?? .empty
                },
                onPhysicalClickConsumed: { [weak self] in
                    guard let self else { return }
                    self.engineLock.withLock {
                        self.engine.markPhysicalClickConsumed()
                    }
                },
                onGestureTriggered: { [weak self] gesture, action, isSimulated in
                    self?.gestureEventHandler?(gesture, action, isSimulated)
                },
                onClickDecisionDebug: { [weak self] debugMessage in
                    self?.clickDecisionDebugHandler?(debugMessage)
                }
            )
        }

        let hotplugStarted = hotplugMonitor?.start() ?? false
        let eventTapStarted = eventTapInterceptor?.start() ?? false
        let bridgeStarted = bridge.start { [weak self] deviceID, timestamp, touchesPtr, count in
            guard let self else { return }
            self.handleBridgeFrame(deviceID: deviceID, timestamp: timestamp, touchesPtr: touchesPtr, count: count)
        }
        let startMessage = "监听启动 [hotplug=\(hotplugStarted ? 1 : 0) eventTap=\(eventTapStarted ? 1 : 0) bridge=\(bridgeStarted ? 1 : 0) devices=\(connectedDeviceCount)]"
        DiagnosticLogStore.shared.info("DeviceManager", startMessage)
        clickDecisionDebugHandler?(startMessage)
        return bridgeStarted
    }

    /// 停止监听与事件拦截
    public func stop() {
        cancelScheduledReload()
        resetTapSequenceRecognizers()
        hotplugMonitor?.stop()
        bridge.stop()
        eventTapInterceptor?.stop()
        engineLock.withLock {
            engine.reset()
        }
        snapshotLock.withLock { $0 = .empty }
    }

    /// 重新启动事件拦截器（用户在系统设置授予权限后调用）
    @discardableResult
    public func refreshEventTap() -> Bool {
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

        if result.didEnterThreeFingerDragLock {
            let dragMessage = "进入三指拖拽保护锁定，本周期屏蔽三指合并 [device=\(deviceID)]"
            DiagnosticLogStore.shared.info("GestureEngine", dragMessage)
            clickDecisionDebugHandler?(dragMessage)
        }

        if result.didEndTipTapCycle && actionDispatcher.isTipTapEnabledInCurrentContext() {
            eventTapInterceptor?.notifyTipTapCycleEnded()
        }

        if result.didEndThreeFingerMergeCycle && actionDispatcher.isThreeFingerMergeEnabledInCurrentContext() {
            eventTapInterceptor?.notifyThreeFingerMergeCycleEnded()
        }

        if let triggered = result.triggeredGesture {
            routeGesture(triggered, deviceID: deviceID, timestamp: timestamp)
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
            let generation = self.reloadGeneration.withLock { current -> UInt64 in
                current &+= 1
                return current
            }
            self.reloadWorkItem?.cancel()
            self.bridge.stop()
            self.engineLock.withLock {
                self.engine.reset()
            }
            self.snapshotLock.withLock { $0 = .empty }
            self.resetTapSequenceRecognizers()

            let work = DispatchWorkItem { [weak self] in
                self?.reloadDevicesAfterWake(generation: generation)
            }
            self.reloadWorkItem = work
            self.reloadQueue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    /// 唤醒后单次重建触控设备；失败时由热插拔通知或用户手动重连再次尝试。
    private func reloadDevicesAfterWake(generation: UInt64) {
        guard reloadGeneration.withLock({ $0 == generation }) else { return }

        let bridgeStarted = bridge.start { [weak self] deviceID, timestamp, touchesPtr, count in
            self?.handleBridgeFrame(deviceID: deviceID, timestamp: timestamp, touchesPtr: touchesPtr, count: count)
        }
        guard reloadGeneration.withLock({ $0 == generation }) else { return }
        let eventTapStarted = eventTapInterceptor?.start() ?? false
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard self.reloadGeneration.withLock({ $0 == generation }) else { return }
            let wakeMessage = "唤醒恢复 [eventTap=\(eventTapStarted ? 1 : 0) bridge=\(bridgeStarted ? 1 : 0) devices=\(self.connectedDeviceCount)]"
            DiagnosticLogStore.shared.info("DeviceManager", wakeMessage)
            self.clickDecisionDebugHandler?(wakeMessage)
            self.devicesChangedHandler?()
        }
    }

    private func routeGesture(_ gesture: GestureKind, deviceID: UInt64, timestamp: Double) {
        guard let doubleGesture = gesture.doubleTapCounterpart else {
            dispatchGesture(gesture)
            return
        }

        let doubleTapEnabled = actionDispatcher.resolvedAction(for: doubleGesture).isActive
        let (effects, dispatchImmediately) = tapSequenceLock.withLock { state -> ([TapSequenceEffect], Bool) in
            var recognizer = state.recognizers[deviceID] ?? TapSequenceRecognizer()
            if !doubleTapEnabled {
                guard let pending = recognizer.pending else { return ([], true) }
                let settledSingle = recognizer.resolveSingle(id: pending.id)
                state.recognizers[deviceID] = recognizer
                return ([.cancelSingle(id: pending.id)] + settledSingle + [.dispatch(gesture)], false)
            }

            let effects = recognizer.receiveTap(gesture: gesture, timestamp: timestamp)
            state.recognizers[deviceID] = recognizer
            return (effects, false)
        }
        if dispatchImmediately {
            dispatchGesture(gesture)
            return
        }
        performTapSequenceEffects(effects, deviceID: deviceID)
    }

    private func performTapSequenceEffects(_ effects: [TapSequenceEffect], deviceID: UInt64) {
        for effect in effects {
            switch effect {
            case .scheduleSingle(let id, _, let delay):
                let key = TapSequenceKey(deviceID: deviceID, id: id)
                let workItem = DispatchWorkItem { [weak self] in
                    self?.resolvePendingSingleTap(key)
                }
                let workItemBox = SendableBox(value: workItem)
                tapSequenceLock.withLock { state in
                    state.timeoutWorkItems[key] = workItemBox
                }
                tapSequenceQueue.asyncAfter(deadline: .now() + delay, execute: workItemBox.value)

            case .cancelSingle(let id):
                let key = TapSequenceKey(deviceID: deviceID, id: id)
                let removed = tapSequenceLock.withLock { $0.timeoutWorkItems.removeValue(forKey: key) }
                removed?.value.cancel()

            case .dispatch(let triggeredGesture):
                dispatchGesture(triggeredGesture)
            }
        }
    }

    private func resolvePendingSingleTap(_ key: TapSequenceKey) {
        let effects = tapSequenceLock.withLock { state -> [TapSequenceEffect] in
            state.timeoutWorkItems.removeValue(forKey: key)
            guard var recognizer = state.recognizers[key.deviceID] else { return [] }
            let effects = recognizer.resolveSingle(id: key.id)
            state.recognizers[key.deviceID] = recognizer
            return effects
        }
        performTapSequenceEffects(effects, deviceID: key.deviceID)
    }

    private func resetTapSequenceRecognizers() {
        let workItems = tapSequenceLock.withLock { state -> [SendableBox<DispatchWorkItem>] in
            let items = Array(state.timeoutWorkItems.values)
            state.timeoutWorkItems.removeAll()
            state.recognizers.removeAll()
            return items
        }
        for item in workItems {
            item.value.cancel()
        }
    }

    private func dispatchGesture(_ gesture: GestureKind) {
        if (gesture == .tipTapLeft || gesture == .tipTapRight),
           actionDispatcher.isTipTapEnabledInCurrentContext() {
            eventTapInterceptor?.notifyTipTapTriggered()
        }
        if gesture == .threeFingerMerge,
           actionDispatcher.isThreeFingerMergeEnabledInCurrentContext() {
            eventTapInterceptor?.notifyThreeFingerMergeTriggered()
        }
        let notifyHandler = gestureEventHandler
        actionDispatcher.dispatchIfActive(gesture: gesture) { executedAction, isSimulated in
            notifyHandler?(gesture, executedAction, isSimulated)
        }
    }

    /// 使已排队的唤醒重连失效，避免手动重连完成后旧任务再次重启监听器。
    private func cancelScheduledReload() {
        let invalidate = {
            self.reloadGeneration.withLock { $0 &+= 1 }
            self.reloadWorkItem?.cancel()
            self.reloadWorkItem = nil
        }

        if DispatchQueue.getSpecific(key: reloadQueueKey) != nil {
            invalidate()
        } else {
            reloadQueue.sync(execute: invalidate)
        }
    }
}
