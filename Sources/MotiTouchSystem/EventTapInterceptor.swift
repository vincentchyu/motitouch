import AppKit
import CoreGraphics
import Foundation
import os

/// 基于 CGEventTap + IOHID 硬件按键 + NSEvent Pressure (22ms 震动裁决) 的物理点按拦截器
/// 解决 macOS 下 leftMouseDown 比 Force Touch stage=1 早到 6~10ms 的时序竞争：
/// 1. 收到 3/4 指原地 leftMouseDown 时暂扣最多 22ms 等待硬件震动回馈；
/// 2. 22ms 内收到 stage >= 1 -> 吞噬原左键并触发三/四指点按；
/// 3. 期间开始滑动（leftMouseDragged）或 22ms 超时无震动 -> 补发原 leftMouseDown，100% 保护系统三指拖拽。
public final class EventTapInterceptor: @unchecked Sendable {
    public typealias SnapshotProvider = @Sendable () -> ActiveTouchSnapshot
    public typealias HardwareButtonStateProvider = @Sendable () -> (isRunning: Bool, isPressed: Bool, hasRecentPress: Bool, openStatus: Int32)
    public typealias PhysicalClickConsumedHandler = @Sendable () -> Void
    public typealias SystemDragPassthroughHandler = @Sendable () -> Void
    public typealias GestureTriggeredHandler = @Sendable (GestureKind, GestureAction, Bool) -> Void
    public typealias ClickDecisionDebugHandler = @Sendable (String) -> Void

    /// kCGEventGesture（底层承载跨进程 Force Touch 压力阶段事件）
    private static let gestureEventRawValue: UInt32 = 29

    private let actionDispatcher: ActionDispatcher
    private let snapshotProvider: SnapshotProvider
    private let hardwareButtonStateProvider: HardwareButtonStateProvider
    private let onPhysicalClickConsumed: PhysicalClickConsumedHandler
    private let onSystemDragPassthrough: SystemDragPassthroughHandler
    private let onGestureTriggered: GestureTriggeredHandler
    private let onClickDecisionDebug: ClickDecisionDebugHandler?

    private let stateLock = OSAllocatedUnfairLock(initialState: InternalState())

    private struct SendableBox<T>: @unchecked Sendable {
        let value: T
    }

    private struct PendingDeferredClick: @unchecked Sendable {
        let id: UUID
        let gesture: GestureKind
        let fingerCount: Int
        let location: CGPoint
        let clickState: Int64
        let flags: CGEventFlags
        let createdAt: CFAbsoluteTime
        let averageDensity: Double
        let displacement: Double
        var timeoutWorkItem: SendableBox<DispatchWorkItem>?
    }

    private struct InternalState: @unchecked Sendable {
        var eventTap: CFMachPort?
        var runLoopSource: CFRunLoopSource?
        var globalPressureMonitor: Any?
        var localPressureMonitor: Any?
        var swallowedMouseDown: Bool = false
        var isRunning: Bool = false
        var lastPressureStage: Int = 0
        var isPhysicalPressureActive: Bool = false
        var lastPhysicalPressureTimestamp: CFAbsoluteTime = 0
        var lastPhysicalClickDispatchTime: CFAbsoluteTime = 0
        var consumedPhysicalClickInCurrentPress: Bool = false
        var pendingClick: PendingDeferredClick?
    }

    public init(
        actionDispatcher: ActionDispatcher,
        snapshotProvider: @escaping SnapshotProvider,
        hardwareButtonStateProvider: @escaping HardwareButtonStateProvider,
        onPhysicalClickConsumed: @escaping PhysicalClickConsumedHandler,
        onSystemDragPassthrough: @escaping SystemDragPassthroughHandler,
        onGestureTriggered: @escaping GestureTriggeredHandler,
        onClickDecisionDebug: ClickDecisionDebugHandler? = nil
    ) {
        self.actionDispatcher = actionDispatcher
        self.snapshotProvider = snapshotProvider
        self.hardwareButtonStateProvider = hardwareButtonStateProvider
        self.onPhysicalClickConsumed = onPhysicalClickConsumed
        self.onSystemDragPassthrough = onSystemDragPassthrough
        self.onGestureTriggered = onGestureTriggered
        self.onClickDecisionDebug = onClickDecisionDebug
    }

    deinit {
        stop()
    }

    public var isRunning: Bool {
        stateLock.withLock { $0.isRunning }
    }

    /// 启动事件拦截与 NSEvent Force Touch 压力监听
    @discardableResult
    public func start() -> Bool {
        stop()

        let mask = (UInt64(1) << CGEventType.leftMouseDown.rawValue)
            | (UInt64(1) << CGEventType.leftMouseUp.rawValue)
            | (UInt64(1) << CGEventType.leftMouseDragged.rawValue)
            | (UInt64(1) << Self.gestureEventRawValue)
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
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        let tapBox = SendableBox(value: tap)
        let sourceBox = SendableBox(value: source)
        stateLock.withLock { state in
            state.eventTap = tapBox.value
            state.runLoopSource = sourceBox.value
            state.swallowedMouseDown = false
            state.isRunning = true
            state.lastPressureStage = 0
            state.isPhysicalPressureActive = false
            state.lastPhysicalPressureTimestamp = 0
            state.lastPhysicalClickDispatchTime = 0
            state.consumedPhysicalClickInCurrentPress = false
            state.pendingClick = nil
        }

        installPressureMonitors()
        return true
    }

    /// 停止事件拦截与压力监听并释放资源
    public func stop() {
        let removed = stateLock.withLock { state -> (
            SendableBox<CFMachPort?>,
            SendableBox<CFRunLoopSource?>,
            SendableBox<Any?>,
            SendableBox<Any?>,
            SendableBox<DispatchWorkItem>?
        ) in
            let tap = state.eventTap
            let source = state.runLoopSource
            let globalMonitor = state.globalPressureMonitor
            let localMonitor = state.localPressureMonitor
            let workItem = state.pendingClick?.timeoutWorkItem
            state.eventTap = nil
            state.runLoopSource = nil
            state.globalPressureMonitor = nil
            state.localPressureMonitor = nil
            state.pendingClick = nil
            state.swallowedMouseDown = false
            state.isRunning = false
            state.lastPressureStage = 0
            state.isPhysicalPressureActive = false
            state.lastPhysicalPressureTimestamp = 0
            state.lastPhysicalClickDispatchTime = 0
            state.consumedPhysicalClickInCurrentPress = false
            return (
                SendableBox(value: tap),
                SendableBox(value: source),
                SendableBox(value: globalMonitor),
                SendableBox(value: localMonitor),
                workItem
            )
        }

        removed.4?.value.cancel()
        if let tap = removed.0.value {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = removed.1.value {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        let globalMonitorBox = removed.2
        let localMonitorBox = removed.3
        if globalMonitorBox.value != nil || localMonitorBox.value != nil {
            DispatchQueue.main.async {
                if let gm = globalMonitorBox.value {
                    NSEvent.removeMonitor(gm)
                }
                if let lm = localMonitorBox.value {
                    NSEvent.removeMonitor(lm)
                }
            }
        }
    }

    private func installPressureMonitors() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRunning else { return }
            let globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .pressure) { [weak self] event in
                self?.handlePressureNSEvent(event)
            }
            let localMonitor = NSEvent.addLocalMonitorForEvents(matching: .pressure) { [weak self] event in
                self?.handlePressureNSEvent(event)
                return event
            }
            let gmBox = SendableBox(value: globalMonitor)
            let lmBox = SendableBox(value: localMonitor)
            self.stateLock.withLock { state in
                state.globalPressureMonitor = gmBox.value
                state.localPressureMonitor = lmBox.value
            }
        }
    }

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
            }
            return Unmanaged.passUnretained(event)
        }

        // 放行由 MotiTouch 自身注入（包含超时补发）的事件，杜绝死循环
        if event.getIntegerValueField(.eventSourceUserData) == ActionDispatcher.selfInjectedUserData {
            return Unmanaged.passUnretained(event)
        }

        // 全局跨应用解析 kCGEventGesture(29) 承载的 Force Touch 压力事件
        if type.rawValue == Self.gestureEventRawValue {
            if let nsEvent = NSEvent(cgEvent: event), nsEvent.type == .pressure {
                handlePressureNSEvent(nsEvent)
            }
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .leftMouseDown:
            return handleLeftMouseDown(event)

        case .leftMouseDragged:
            // 若在 22ms 等待期间已开始拖拽移动，不等超时立即补发左键按下并锁定拖拽，确保三指拖拽零卡顿
            let pendingID = stateLock.withLock { $0.pendingClick?.id }
            if let pendingID {
                flushPendingClickAsPassthrough(id: pendingID, reason: "开始拖拽立即放行", lockThreeFingerDrag: true)
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseUp:
            let pendingInfo = stateLock.withLock { state -> (UUID, CFAbsoluteTime)? in
                guard let pending = state.pendingClick else { return nil }
                return (pending.id, pending.createdAt)
            }
            if let (pendingID, createdAt) = pendingInfo {
                let elapsedMs = (CFAbsoluteTimeGetCurrent() - createdAt) * 1000.0
                switch PhysicalClickArbiter.evaluateMouseUpWhilePending(elapsedMs: elapsedMs) {
                case .ignoreConcurrentUp:
                    // 系统三指引擎常在按下瞬间并发 0ms 的 leftMouseUp；保留 pendingClick 继续等待 1~10ms 后到达的 stage=1 震动回馈
                    return Unmanaged.passUnretained(event)
                case .passthroughWithoutDragLock:
                    flushPendingClickAsPassthrough(id: pendingID, reason: "抬指无震动放行", lockThreeFingerDrag: false)
                    return Unmanaged.passUnretained(event)
                }
            }

            let shouldSwallow = stateLock.withLock { state -> Bool in
                if state.swallowedMouseDown {
                    state.swallowedMouseDown = false
                    return true
                }
                return false
            }
            return shouldSwallow ? nil : Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func handlePressureNSEvent(_ nsEvent: NSEvent) {
        let stage = nsEvent.stage
        let now = CFAbsoluteTimeGetCurrent()

        enum PressureResolution {
            case resolvedPending(PendingDeferredClick)
            case risingEdgeFallback
            case none
        }

        let resolution = stateLock.withLock { state -> PressureResolution in
            let prevStage = state.lastPressureStage
            state.lastPressureStage = stage

            if stage >= 1 {
                state.isPhysicalPressureActive = true
                state.lastPhysicalPressureTimestamp = now

                // 优先裁决正在等待的 22ms 暂扣点击（实测 leftMouseDown 比 stage=1 早到 6~10ms）
                if let pending = state.pendingClick {
                    state.pendingClick = nil
                    state.swallowedMouseDown = true
                    let canDispatch = PhysicalClickArbiter.canDispatchClick(
                        now: now,
                        lastDispatchTime: state.lastPhysicalClickDispatchTime,
                        alreadyConsumed: false
                    )
                    state.consumedPhysicalClickInCurrentPress = true
                    if canDispatch {
                        state.lastPhysicalClickDispatchTime = now
                        return .resolvedPending(pending)
                    }
                    return .none
                }

                let isRisingEdge = (prevStage == 0)
                if isRisingEdge && PhysicalClickArbiter.canDispatchClick(
                    now: now,
                    lastDispatchTime: state.lastPhysicalClickDispatchTime,
                    alreadyConsumed: state.consumedPhysicalClickInCurrentPress
                ) {
                    return .risingEdgeFallback
                }
                return .none
            } else {
                state.isPhysicalPressureActive = false
                state.consumedPhysicalClickInCurrentPress = false
                return .none
            }
        }

        switch resolution {
        case .resolvedPending(let pending):
            pending.timeoutWorkItem?.value.cancel()
            onPhysicalClickConsumed()
            let delayMs = Int((now - pending.createdAt) * 1000)
            let callback = onGestureTriggered
            actionDispatcher.dispatchIfActive(gesture: pending.gesture) { executedAction, isSimulated in
                callback(pending.gesture, executedAction, isSimulated)
            }
            emitDebug(
                "拦截 \(pending.fingerCount)指物理按压(震动确认) [delay=\(delayMs)ms stage=\(stage) dens=\(String(format: "%.2f", pending.averageDensity)) disp=\(String(format: "%.3f", pending.displacement))]"
            )

        case .risingEdgeFallback:
            let snapshot = snapshotProvider()
            let targetGesture: GestureKind?
            switch snapshot.activeCount {
            case 3 where !snapshot.isThreeFingerDragging && snapshot.maxFingerDisplacement <= 0.035:
                targetGesture = .threeFingerClick
            case 4:
                targetGesture = .fourFingerClick
            default:
                targetGesture = nil
            }

            guard let gesture = targetGesture else { return }
            let action = actionDispatcher.resolvedAction(for: gesture)
            guard action.isActive else { return }

            let didClaim = stateLock.withLock { state -> Bool in
                guard PhysicalClickArbiter.canDispatchClick(
                    now: now,
                    lastDispatchTime: state.lastPhysicalClickDispatchTime,
                    alreadyConsumed: state.consumedPhysicalClickInCurrentPress
                ) else {
                    return false
                }
                state.consumedPhysicalClickInCurrentPress = true
                state.lastPhysicalClickDispatchTime = now
                return true
            }
            guard didClaim else { return }

            onPhysicalClickConsumed()
            let callback = onGestureTriggered
            actionDispatcher.dispatchIfActive(gesture: gesture) { executedAction, isSimulated in
                callback(gesture, executedAction, isSimulated)
            }
            emitDebug(
                "拦截 \(snapshot.activeCount)指震动上升沿 [stage=\(stage) dens=\(String(format: "%.2f", snapshot.averageDensity)) disp=\(String(format: "%.3f", snapshot.maxFingerDisplacement))]"
            )

        case .none:
            break
        }
    }

    private func handleLeftMouseDown(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let snapshot = snapshotProvider()
        let prelimGesture: GestureKind?
        switch snapshot.activeCount {
        case 3: prelimGesture = .threeFingerClick
        case 4: prelimGesture = .fourFingerClick
        default: prelimGesture = nil
        }

        let actionIsActive = prelimGesture.map { actionDispatcher.resolvedAction(for: $0).isActive } ?? false
        let hidState = hardwareButtonStateProvider()
        let now = CFAbsoluteTimeGetCurrent()
        let hasHapticClickStage = stateLock.withLock { state in
            state.isPhysicalPressureActive || (now - state.lastPhysicalPressureTimestamp) < 0.08
        }
        let hasPhysicalSignal = hidState.hasRecentPress || hasHapticClickStage

        let decision = PhysicalClickArbiter.evaluateMouseDown(
            snapshot: snapshot,
            actionIsActive: actionIsActive,
            hasPhysicalSignal: hasPhysicalSignal
        )

        switch decision {
        case .passthrough(let lockThreeFingerDrag, let reason):
            if lockThreeFingerDrag {
                onSystemDragPassthrough()
                emitDebug("放行 3指(\(reason)) [disp=\(String(format: "%.3f", snapshot.maxFingerDisplacement))]")
            }
            return Unmanaged.passUnretained(event)

        case .interceptImmediately(let gesture, let reason):
            let shouldDispatch = stateLock.withLock { state -> Bool in
                state.swallowedMouseDown = true
                guard PhysicalClickArbiter.canDispatchClick(
                    now: now,
                    lastDispatchTime: state.lastPhysicalClickDispatchTime,
                    alreadyConsumed: state.consumedPhysicalClickInCurrentPress
                ) else {
                    return false
                }
                state.consumedPhysicalClickInCurrentPress = true
                state.lastPhysicalClickDispatchTime = now
                return true
            }
            if shouldDispatch {
                onPhysicalClickConsumed()
                let callback = onGestureTriggered
                actionDispatcher.dispatchIfActive(gesture: gesture) { executedAction, isSimulated in
                    callback(gesture, executedAction, isSimulated)
                }
                emitDebug(
                    "拦截 \(snapshot.activeCount)指物理按压(\(reason)) [hidBtn=\(hidState.hasRecentPress ? 1 : 0) stage=\(hasHapticClickStage ? 1 : 0) dens=\(String(format: "%.2f", snapshot.averageDensity)) disp=\(String(format: "%.3f", snapshot.maxFingerDisplacement))]"
                )
            }
            return nil

        case .deferForHaptic(let gesture):
            let clickID = UUID()
            let location = event.location
            let clickState = event.getIntegerValueField(.mouseEventClickState)
            let flags = event.flags
            let averageDensity = snapshot.averageDensity
            let displacement = snapshot.maxFingerDisplacement
            let fingerCount = snapshot.activeCount

            let timeoutWork = DispatchWorkItem { [weak self] in
                self?.handlePendingClickTimeout(id: clickID)
            }
            let timeoutWorkBox = SendableBox(value: timeoutWork)

            let previousPending = stateLock.withLock { state -> PendingDeferredClick? in
                let old = state.pendingClick
                state.pendingClick = PendingDeferredClick(
                    id: clickID,
                    gesture: gesture,
                    fingerCount: fingerCount,
                    location: location,
                    clickState: clickState,
                    flags: flags,
                    createdAt: now,
                    averageDensity: averageDensity,
                    displacement: displacement,
                    timeoutWorkItem: timeoutWorkBox
                )
                return old
            }
            previousPending?.timeoutWorkItem?.value.cancel()

            DispatchQueue.main.asyncAfter(
                deadline: .now() + .milliseconds(PhysicalClickArbiter.hapticArbitrationTimeoutMs),
                execute: timeoutWork
            )
            return nil
        }
    }

    private func handlePendingClickTimeout(id: UUID) {
        let peek = stateLock.withLock { state -> PendingDeferredClick? in
            guard let current = state.pendingClick, current.id == id else { return nil }
            return current
        }
        guard let pending = peek else { return }

        let now = CFAbsoluteTimeGetCurrent()
        let hidState = hardwareButtonStateProvider()
        let hasPressure = stateLock.withLock { state in
            state.isPhysicalPressureActive || (now - state.lastPhysicalPressureTimestamp) < 0.08
        }
        let snapshot = snapshotProvider()
        let hasPhysicalSignal = hidState.hasRecentPress || hasPressure

        switch PhysicalClickArbiter.evaluateTimeout(
            pendingDensity: pending.averageDensity,
            pendingDisplacement: pending.displacement,
            currentSnapshot: snapshot,
            hasPhysicalSignal: hasPhysicalSignal
        ) {
        case .intercept(let reason):
            let claimed = stateLock.withLock { state -> PendingDeferredClick? in
                guard let current = state.pendingClick, current.id == id else { return nil }
                state.pendingClick = nil
                state.swallowedMouseDown = true
                guard PhysicalClickArbiter.canDispatchClick(
                    now: now,
                    lastDispatchTime: state.lastPhysicalClickDispatchTime,
                    alreadyConsumed: state.consumedPhysicalClickInCurrentPress
                ) else {
                    return nil
                }
                state.consumedPhysicalClickInCurrentPress = true
                state.lastPhysicalClickDispatchTime = now
                return current
            }
            if let claimed {
                onPhysicalClickConsumed()
                let callback = onGestureTriggered
                actionDispatcher.dispatchIfActive(gesture: claimed.gesture) { executedAction, isSimulated in
                    callback(claimed.gesture, executedAction, isSimulated)
                }
                let peakDensity = max(claimed.averageDensity, snapshot.averageDensity)
                emitDebug(
                    "拦截 \(claimed.fingerCount)指物理按压(\(reason)) [wait=\(Int((now - claimed.createdAt) * 1000))ms dens=\(String(format: "%.2f", peakDensity)) disp=\(String(format: "%.3f", snapshot.maxFingerDisplacement))]"
                )
            }

        case .passthroughAndLockDrag:
            flushPendingClickAsPassthrough(id: id, reason: "22ms 无震动/系统拖拽", lockThreeFingerDrag: true)
        }
    }

    private func flushPendingClickAsPassthrough(id: UUID, reason: String, lockThreeFingerDrag: Bool) {
        let pending = stateLock.withLock { state -> PendingDeferredClick? in
            guard let current = state.pendingClick, current.id == id else {
                return nil
            }
            state.pendingClick = nil
            return current
        }

        guard let pending else { return }
        pending.timeoutWorkItem?.value.cancel()

        if lockThreeFingerDrag && pending.gesture == .threeFingerClick {
            onSystemDragPassthrough()
        }

        // 补发原 leftMouseDown（携带 selfInjectedUserData 避免自身拦截器再次处理）
        if let source = CGEventSource(stateID: .hidSystemState),
           let reposted = CGEvent(
               mouseEventSource: source,
               mouseType: .leftMouseDown,
               mouseCursorPosition: pending.location,
               mouseButton: .left
           ) {
            reposted.setIntegerValueField(.mouseEventClickState, value: pending.clickState)
            reposted.flags = pending.flags
            reposted.setIntegerValueField(.eventSourceUserData, value: ActionDispatcher.selfInjectedUserData)
            reposted.post(tap: .cghidEventTap)
        }

        let waitMs = Int((CFAbsoluteTimeGetCurrent() - pending.createdAt) * 1000)
        emitDebug(
            "放行 \(pending.fingerCount)指(\(reason)) [wait=\(waitMs)ms dens=\(String(format: "%.2f", pending.averageDensity)) disp=\(String(format: "%.3f", pending.displacement))]"
        )
    }

    private func emitDebug(_ message: String) {
        onClickDecisionDebug?(message)
    }
}
