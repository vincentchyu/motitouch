import CoreGraphics
import Foundation
import os

/// 四指 / 五指物理点按拦截器（CGEventTap）
///
/// 1. CGEventTap 运行在独立高优先级线程的 RunLoop，不受主线程 UI 卡顿影响；
/// 2. 四指 / 五指按下时即时拦截：系统没有四指/五指拖拽，无需暂扣、无需等待震动回馈；
/// 3. 按下/拖动/抬起的吞噬时序统一交由纯值 `ClickEventSequencer` 编排。
public final class EventTapInterceptor: @unchecked Sendable {
    public typealias SnapshotProvider = @Sendable () -> ActiveTouchSnapshot
    public typealias PhysicalClickConsumedHandler = @Sendable () -> Void
    public typealias GestureTriggeredHandler = @Sendable (GestureKind, GestureAction, Bool) -> Void
    public typealias ClickDecisionDebugHandler = @Sendable (String) -> Void

    private let actionDispatcher: ActionDispatcher
    private let snapshotProvider: SnapshotProvider
    private let onPhysicalClickConsumed: PhysicalClickConsumedHandler
    private let onGestureTriggered: GestureTriggeredHandler
    private let onClickDecisionDebug: ClickDecisionDebugHandler?

    private let stateLock = OSAllocatedUnfairLock(initialState: InternalState())

    private struct InternalState: @unchecked Sendable {
        var eventTap: CFMachPort?
        var runLoopSource: CFRunLoopSource?
        var tapRunLoop: CFRunLoop?
        var isRunning: Bool = false
        var lifecycleGeneration: UInt64 = 0
        var sequencer = ClickEventSequencer()
    }

    public init(
        actionDispatcher: ActionDispatcher,
        snapshotProvider: @escaping SnapshotProvider,
        onPhysicalClickConsumed: @escaping PhysicalClickConsumedHandler,
        onGestureTriggered: @escaping GestureTriggeredHandler,
        onClickDecisionDebug: ClickDecisionDebugHandler? = nil
    ) {
        self.actionDispatcher = actionDispatcher
        self.snapshotProvider = snapshotProvider
        self.onPhysicalClickConsumed = onPhysicalClickConsumed
        self.onGestureTriggered = onGestureTriggered
        self.onClickDecisionDebug = onClickDecisionDebug
    }

    deinit {
        stop()
    }

    public var isRunning: Bool {
        stateLock.withLock { $0.isRunning }
    }

    /// 通知事件拦截器刚刚触发了一次有效 TipTap 手势，开启短暂的伴生左右键点击抑制窗口
    public func notifyTipTapTriggered() {
        let now = ProcessInfo.processInfo.systemUptime
        stateLock.withLock {
            $0.sequencer.recordTipTapTriggered(at: now)
        }
    }

    /// 通知事件拦截器 TipTap 触摸周期已结束（全部抬指），开启尾帧伴生点击抑制窗口
    public func notifyTipTapCycleEnded() {
        let now = ProcessInfo.processInfo.systemUptime
        stateLock.withLock {
            $0.sequencer.recordTipTapCycleEnded(at: now)
        }
    }

    /// 通知事件拦截器刚刚触发了一次有效三指合并手势，开启短暂的伴生左键拖拽抑制窗口
    public func notifyThreeFingerMergeTriggered() {
        let now = ProcessInfo.processInfo.systemUptime
        stateLock.withLock {
            $0.sequencer.recordThreeFingerMergeTriggered(at: now)
        }
    }

    /// 通知事件拦截器三指合并触摸周期已结束（全部抬指），开启尾帧伴生左键抑制窗口
    public func notifyThreeFingerMergeCycleEnded() {
        let now = ProcessInfo.processInfo.systemUptime
        stateLock.withLock {
            $0.sequencer.recordThreeFingerMergeCycleEnded(at: now)
        }
    }

    /// 启动事件拦截（独立线程 RunLoop）
    @discardableResult
    public func start() -> Bool {
        stop()

        let mask = (UInt64(1) << CGEventType.leftMouseDown.rawValue)
            | (UInt64(1) << CGEventType.leftMouseUp.rawValue)
            | (UInt64(1) << CGEventType.leftMouseDragged.rawValue)
            | (UInt64(1) << CGEventType.rightMouseDown.rawValue)
            | (UInt64(1) << CGEventType.rightMouseUp.rawValue)
            | (UInt64(1) << CGEventType.rightMouseDragged.rawValue)
        let userInfo = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { proxy, type, event, refcon in
                guard let refcon else {
                    return Unmanaged.passUnretained(event)
                }
                let interceptor = Unmanaged<EventTapInterceptor>.fromOpaque(refcon).takeUnretainedValue()
                return interceptor.handleEvent(proxy: proxy, type: type, event: event)
            },
            userInfo: userInfo
        ) else {
            DiagnosticLogStore.shared.error("EventTap", "CGEvent.tapCreate 失败（通常因缺少辅助功能权限）")
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        let tapBox = SendableBox(value: tap)
        let sourceBox = SendableBox(value: source)

        let generation = stateLock.withLock { state -> UInt64 in
            state.lifecycleGeneration &+= 1
            state.eventTap = tapBox.value
            state.runLoopSource = sourceBox.value
            state.tapRunLoop = nil
            state.isRunning = true
            state.sequencer = ClickEventSequencer()
            return state.lifecycleGeneration
        }

        let readySemaphore = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            let currentRunLoop = CFRunLoopGetCurrent()
            let runLoopBox = SendableBox(value: currentRunLoop)
            CFRunLoopAddSource(currentRunLoop, sourceBox.value, .commonModes)
            let didAttach = self?.stateLock.withLock { state -> Bool in
                guard state.lifecycleGeneration == generation, state.isRunning else { return false }
                state.tapRunLoop = runLoopBox.value
                return true
            } ?? false
            guard didAttach else {
                readySemaphore.signal()
                return
            }
            CGEvent.tapEnable(tap: tapBox.value, enable: true)
            readySemaphore.signal()
            CFRunLoopRun()
        }
        thread.name = "com.vincentchyu.motitouch.eventtap"
        thread.qualityOfService = .userInteractive
        thread.start()
        guard readySemaphore.wait(timeout: .now() + 1.0) == .success,
              CGEvent.tapIsEnabled(tap: tapBox.value) else {
            emitDebug("事件拦截器启动失败或 1 秒内未就绪")
            stop()
            return false
        }
        return true
    }

    /// 停止事件拦截并释放资源
    public func stop() {
        let removed = stateLock.withLock { state -> (SendableBox<CFMachPort?>, SendableBox<CFRunLoop?>) in
            let tap = state.eventTap
            let runLoop = state.tapRunLoop
            state.eventTap = nil
            state.runLoopSource = nil
            state.tapRunLoop = nil
            state.isRunning = false
            state.lifecycleGeneration &+= 1
            state.sequencer = ClickEventSequencer()
            return (SendableBox(value: tap), SendableBox(value: runLoop))
        }

        if let tap = removed.0.value {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoop = removed.1.value {
            CFRunLoopStop(runLoop)
        }
    }

    // MARK: - CGEventTap 回调入口

    private func handleEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        _ = proxy

        // 系统超时或用户输入导致 Tap 被禁用时，立即自动重新启用
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let tapBox = stateLock.withLock { SendableBox(value: $0.eventTap) }
            if let tap = tapBox.value {
                CGEvent.tapEnable(tap: tap, enable: true)
                emitDebug("事件拦截器被系统禁用，已请求重新启用 [type=\(type.rawValue)]")
            }
            return Unmanaged.passUnretained(event)
        }

        // 放行由 MotiTouch 自身注入的鼠键事件，杜绝死循环
        if event.getIntegerValueField(.eventSourceUserData) == ActionDispatcher.selfInjectedUserData {
            return Unmanaged.passUnretained(event)
        }

        let now = ProcessInfo.processInfo.systemUptime
        let effects: [ClickEffect]
        switch type {
        case .leftMouseDown:
            let snapshot = snapshotProvider()
            let fourFingerClickActive = actionDispatcher.resolvedAction(for: .fourFingerClick).isActive
            let fiveFingerClickActive = actionDispatcher.resolvedAction(for: .fiveFingerClick).isActive
            let tipTapActionActive = actionDispatcher.isTipTapEnabledInCurrentContext()
            let threeFingerMergeActionActive = actionDispatcher.isThreeFingerMergeEnabledInCurrentContext()
            let (decisionEffects, swallowReason) = stateLock.withLock { state -> ([ClickEffect], LeftPressSuppressionReason?) in
                let result = state.sequencer.handleMouseDown(
                    activeFingerCount: snapshot.activeCount,
                    actionIsActive: fourFingerClickActive,
                    fiveFingerClickActive: fiveFingerClickActive,
                    tipTapInteractionActive: snapshot.isTipTapInteractionActive,
                    tipTapActionActive: tipTapActionActive,
                    threeFingerMergeInteractionActive: snapshot.isThreeFingerMergeInteractionActive,
                    threeFingerMergeActionActive: threeFingerMergeActionActive,
                    now: now
                )
                return (result, state.sequencer.lastLeftSwallowReason)
            }
            effects = decisionEffects
            if effects.contains(.swallowOriginal) {
                switch swallowReason {
                case .physicalClick:
                    emitDebug("拦截 \(snapshot.activeCount)指物理按压 [fingers=\(snapshot.activeCount)]")
                case .tipTap:
                    emitDebug("抑制 TipTap 伴生左键点击 [fingers=\(snapshot.activeCount) active=\(snapshot.isTipTapInteractionActive ? 1 : 0)]")
                case .threeFingerMerge:
                    emitDebug("抑制三指合并伴生左键拖拽 [fingers=\(snapshot.activeCount) mergeActive=\(snapshot.isThreeFingerMergeInteractionActive ? 1 : 0)]")
                case nil:
                    break
                }
            }

        case .leftMouseDragged:
            effects = stateLock.withLock { $0.sequencer.handleMouseDragged() }

        case .leftMouseUp:
            effects = stateLock.withLock { $0.sequencer.handleMouseUp() }

        case .rightMouseDown:
            let snapshot = snapshotProvider()
            let tipTapActionActive = actionDispatcher.isTipTapEnabledInCurrentContext()
            effects = stateLock.withLock {
                $0.sequencer.handleRightMouseDown(
                    tipTapInteractionActive: snapshot.isTipTapInteractionActive,
                    tipTapActionActive: tipTapActionActive,
                    now: now
                )
            }
            if effects.contains(.swallowOriginal) {
                emitDebug("抑制 TipTap 伴生右键点击 [fingers=\(snapshot.activeCount) active=\(snapshot.isTipTapInteractionActive ? 1 : 0)]")
            }

        case .rightMouseDragged:
            effects = stateLock.withLock { $0.sequencer.handleRightMouseDragged() }

        case .rightMouseUp:
            effects = stateLock.withLock { $0.sequencer.handleRightMouseUp() }

        default:
            return Unmanaged.passUnretained(event)
        }

        return perform(effects) ? Unmanaged.passUnretained(event) : nil
    }

    // MARK: - 副作用执行器（始终在 stateLock 锁外调用）

    /// 执行副作用，返回是否应原样放行当前事件
    private func perform(_ effects: [ClickEffect]) -> Bool {
        var shouldPassOriginal = false

        for effect in effects {
            switch effect {
            case .passOriginal:
                shouldPassOriginal = true

            case .swallowOriginal:
                shouldPassOriginal = false

            case .markPhysicalClickConsumed:
                onPhysicalClickConsumed()

            case .dispatch(let gesture):
                let callback = onGestureTriggered
                actionDispatcher.dispatchIfActive(gesture: gesture) { executedAction, isSimulated in
                    callback(gesture, executedAction, isSimulated)
                }
            }
        }

        return shouldPassOriginal
    }

    private func emitDebug(_ message: String) {
        DiagnosticLogStore.shared.info("EventTap", message)
        onClickDecisionDebug?(message)
    }
}
