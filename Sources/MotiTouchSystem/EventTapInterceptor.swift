import AppKit
import CoreGraphics
import Foundation
import os

/// 基于 CGEventTap + IOHID 硬件按键 + NSEvent Pressure (22ms 震动裁决) 的物理点按拦截器
///
/// 1. CGEventTap 运行在独立高优先级线程的 RunLoop，22ms 裁决计时跑在专用并发隔离队列，避免被主线程 UI 卡顿拖慢；
/// 2. 鼠标按下/拖动/抬起与压力阶段的时序统一交由纯值 `ClickEventSequencer` 编排，保证补发事件严格遵循「按下 → 拖动/抬起」顺序；
/// 3. 15ms 内并发到达的抬起事件先吞掉并暂扣，待震动裁决或超时后再决定丢弃还是成对补发，杜绝左键卡死或误吞下一次抬起。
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
    private let timerQueue = DispatchQueue(label: "com.vincentchyu.motitouch.eventtap.timer", qos: .userInteractive)

    private struct SendableBox<T>: @unchecked Sendable {
        let value: T
    }

    private struct HeldMouseDown: Sendable {
        let location: CGPoint
        let clickState: Int64
        let flags: CGEventFlags
        let fingerCount: Int
        let averageDensity: Double
        let displacement: Double
        let createdAt: CFAbsoluteTime
    }

    private struct InternalState: @unchecked Sendable {
        var eventTap: CFMachPort?
        var runLoopSource: CFRunLoopSource?
        var tapRunLoop: CFRunLoop?
        var globalPressureMonitor: Any?
        var localPressureMonitor: Any?
        var isRunning: Bool = false
        var lastPressureStage: Int = 0
        var isPhysicalPressureActive: Bool = false
        var lastPhysicalPressureTimestamp: CFAbsoluteTime = 0
        var sequencer = ClickEventSequencer()
        var heldEvents: [UInt64: HeldMouseDown] = [:]
        var timeoutWorkItems: [UInt64: SendableBox<DispatchWorkItem>] = [:]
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

    /// 启动事件拦截（独立线程 RunLoop）与 NSEvent Force Touch 压力监听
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
        let tapBox = SendableBox(value: tap)
        let sourceBox = SendableBox(value: source)

        stateLock.withLock { state in
            state.eventTap = tapBox.value
            state.runLoopSource = sourceBox.value
            state.tapRunLoop = nil
            state.isRunning = true
            state.lastPressureStage = 0
            state.isPhysicalPressureActive = false
            state.lastPhysicalPressureTimestamp = 0
            state.sequencer = ClickEventSequencer()
            state.heldEvents.removeAll(keepingCapacity: false)
            state.timeoutWorkItems.removeAll(keepingCapacity: false)
        }

        let readySemaphore = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            let currentRunLoop = CFRunLoopGetCurrent()
            if let src = sourceBox.value {
                CFRunLoopAddSource(currentRunLoop, src, .commonModes)
            }
            CGEvent.tapEnable(tap: tapBox.value, enable: true)
            if let self {
                let rlBox = SendableBox(value: currentRunLoop)
                self.stateLock.withLock { state in
                    state.tapRunLoop = rlBox.value
                }
            }
            readySemaphore.signal()
            CFRunLoopRun()
        }
        thread.name = "com.vincentchyu.motitouch.eventtap"
        thread.qualityOfService = .userInteractive
        thread.start()
        _ = readySemaphore.wait(timeout: .now() + 1.0)

        installPressureMonitors()
        return true
    }

    /// 停止事件拦截与压力监听并释放资源
    public func stop() {
        let removed = stateLock.withLock { state -> (
            SendableBox<CFMachPort?>,
            SendableBox<CFRunLoop?>,
            SendableBox<Any?>,
            SendableBox<Any?>,
            [SendableBox<DispatchWorkItem>]
        ) in
            let tap = state.eventTap
            let runLoop = state.tapRunLoop
            let globalMonitor = state.globalPressureMonitor
            let localMonitor = state.localPressureMonitor
            let workItems = Array(state.timeoutWorkItems.values)
            state.eventTap = nil
            state.runLoopSource = nil
            state.tapRunLoop = nil
            state.globalPressureMonitor = nil
            state.localPressureMonitor = nil
            state.isRunning = false
            state.lastPressureStage = 0
            state.isPhysicalPressureActive = false
            state.lastPhysicalPressureTimestamp = 0
            state.sequencer = ClickEventSequencer()
            state.heldEvents.removeAll(keepingCapacity: false)
            state.timeoutWorkItems.removeAll(keepingCapacity: false)
            return (
                SendableBox(value: tap),
                SendableBox(value: runLoop),
                SendableBox(value: globalMonitor),
                SendableBox(value: localMonitor),
                workItems
            )
        }

        for item in removed.4 {
            item.value.cancel()
        }
        if let tap = removed.0.value {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoop = removed.1.value {
            CFRunLoopStop(runLoop)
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
            }
            return Unmanaged.passUnretained(event)
        }

        // 放行由 MotiTouch 自身注入（包含补发事件）的鼠键事件，杜绝死循环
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
            return handleLeftMouseDragged(event)

        case .leftMouseUp:
            return handleLeftMouseUp(event)

        default:
            return Unmanaged.passUnretained(event)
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

        let heldSnapshot = HeldMouseDown(
            location: event.location,
            clickState: event.getIntegerValueField(.mouseEventClickState),
            flags: event.flags,
            fingerCount: snapshot.activeCount,
            averageDensity: snapshot.averageDensity,
            displacement: snapshot.maxFingerDisplacement,
            createdAt: now
        )

        let effects = stateLock.withLock { state -> [ClickEffect] in
            let generated = state.sequencer.handleMouseDown(decision: decision, now: now)
            for effect in generated {
                if case .holdOriginal(let id) = effect {
                    state.heldEvents[id] = heldSnapshot
                }
            }
            return generated
        }

        let shouldPass = perform(effects, currentEvent: event)

        switch decision {
        case .passthrough(let lockThreeFingerDrag, let reason):
            if lockThreeFingerDrag {
                emitDebug("放行 3指(\(reason)) [disp=\(String(format: "%.3f", snapshot.maxFingerDisplacement))]")
            }
        case .interceptImmediately(_, let reason):
            if effects.contains(where: { if case .dispatch = $0 { return true }; return false }) {
                emitDebug(
                    "拦截 \(snapshot.activeCount)指物理按压(\(reason)) [hidBtn=\(hidState.hasRecentPress ? 1 : 0) stage=\(hasHapticClickStage ? 1 : 0) dens=\(String(format: "%.2f", snapshot.averageDensity)) disp=\(String(format: "%.3f", snapshot.maxFingerDisplacement))]"
                )
            }
        case .deferForHaptic:
            break
        }

        return shouldPass ? Unmanaged.passUnretained(event) : nil
    }

    private func handleLeftMouseDragged(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let now = CFAbsoluteTimeGetCurrent()
        let (effects, releasedHeld) = stateLock.withLock { state -> ([ClickEffect], HeldMouseDown?) in
            let pendingID = state.sequencer.pending?.id
            let held = pendingID.flatMap { state.heldEvents[$0] }
            let generated = state.sequencer.handleMouseDragged(now: now)
            return (generated, held)
        }

        let shouldPass = perform(effects, currentEvent: event)

        if let held = releasedHeld {
            let waitMs = Int((now - held.createdAt) * 1000)
            emitDebug(
                "放行 \(held.fingerCount)指(开始拖拽立即放行) [wait=\(waitMs)ms dens=\(String(format: "%.2f", held.averageDensity)) disp=\(String(format: "%.3f", held.displacement))]"
            )
        }

        return shouldPass ? Unmanaged.passUnretained(event) : nil
    }

    private func handleLeftMouseUp(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let now = CFAbsoluteTimeGetCurrent()
        let (effects, pendingHeld, wasPending) = stateLock.withLock { state -> ([ClickEffect], HeldMouseDown?, Bool) in
            let pendingID = state.sequencer.pending?.id
            let held = pendingID.flatMap { state.heldEvents[$0] }
            let generated = state.sequencer.handleMouseUp(now: now)
            return (generated, held, pendingID != nil)
        }

        let shouldPass = perform(effects, currentEvent: event)

        if wasPending, let held = pendingHeld {
            let elapsedMs = Int((now - held.createdAt) * 1000)
            if effects == [.swallowOriginal] {
                emitDebug("暂扣 \(held.fingerCount)指并发抬起 [elapsed=\(elapsedMs)ms]")
            } else {
                emitDebug(
                    "放行 \(held.fingerCount)指(抬指无震动放行) [wait=\(elapsedMs)ms dens=\(String(format: "%.2f", held.averageDensity)) disp=\(String(format: "%.3f", held.displacement))]"
                )
            }
        }

        return shouldPass ? Unmanaged.passUnretained(event) : nil
    }

    // MARK: - 压力震动与 22ms 超时裁决

    private func handlePressureNSEvent(_ nsEvent: NSEvent) {
        let stage = nsEvent.stage
        let now = CFAbsoluteTimeGetCurrent()

        enum PressureResolution {
            case resolvedPending([ClickEffect], HeldMouseDown?)
            case risingEdgeFallback
            case none
        }

        let resolution = stateLock.withLock { state -> PressureResolution in
            let prevStage = state.lastPressureStage
            state.lastPressureStage = stage

            if stage >= 1 {
                state.isPhysicalPressureActive = true
                state.lastPhysicalPressureTimestamp = now

                if let pendingID = state.sequencer.pending?.id {
                    let held = state.heldEvents[pendingID]
                    let effects = state.sequencer.handleHapticConfirmed(now: now)
                    return .resolvedPending(effects, held)
                }

                let isRisingEdge = (prevStage == 0)
                if isRisingEdge && state.sequencer.canClaimDispatch(now: now) {
                    return .risingEdgeFallback
                }
                return .none
            } else {
                state.isPhysicalPressureActive = false
                state.sequencer.handlePressureReleased()
                return .none
            }
        }

        switch resolution {
        case .resolvedPending(let effects, let held):
            _ = perform(effects, currentEvent: nil)
            if let held, effects.contains(where: { if case .dispatch = $0 { return true }; return false }) {
                let delayMs = Int((now - held.createdAt) * 1000)
                emitDebug(
                    "拦截 \(held.fingerCount)指物理按压(震动确认) [delay=\(delayMs)ms stage=\(stage) dens=\(String(format: "%.2f", held.averageDensity)) disp=\(String(format: "%.3f", held.displacement))]"
                )
            }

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

            let didClaim = stateLock.withLock { state in
                state.sequencer.claimDispatch(now: now)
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

    private func handlePendingClickTimeout(id: UInt64) {
        let heldPeek = stateLock.withLock { state -> HeldMouseDown? in
            guard state.sequencer.pending?.id == id else { return nil }
            return state.heldEvents[id]
        }
        guard let held = heldPeek else { return }

        let now = CFAbsoluteTimeGetCurrent()
        let hidState = hardwareButtonStateProvider()
        let hasPressure = stateLock.withLock { state in
            state.isPhysicalPressureActive || (now - state.lastPhysicalPressureTimestamp) < 0.08
        }
        let snapshot = snapshotProvider()
        let hasPhysicalSignal = hidState.hasRecentPress || hasPressure

        let decision = PhysicalClickArbiter.evaluateTimeout(
            pendingDensity: held.averageDensity,
            pendingDisplacement: held.displacement,
            currentSnapshot: snapshot,
            hasPhysicalSignal: hasPhysicalSignal
        )

        let effects = stateLock.withLock { state -> [ClickEffect] in
            state.timeoutWorkItems.removeValue(forKey: id)
            return state.sequencer.handleTimeout(id: id, decision: decision, now: now)
        }
        guard !effects.isEmpty else { return }

        _ = perform(effects, currentEvent: nil)

        let waitMs = Int((now - held.createdAt) * 1000)
        switch decision {
        case .intercept(let reason):
            if effects.contains(where: { if case .dispatch = $0 { return true }; return false }) {
                let peakDensity = max(held.averageDensity, snapshot.averageDensity)
                emitDebug(
                    "拦截 \(held.fingerCount)指物理按压(\(reason)) [wait=\(waitMs)ms dens=\(String(format: "%.2f", peakDensity)) disp=\(String(format: "%.3f", snapshot.maxFingerDisplacement))]"
                )
            }
        case .passthroughAndLockDrag:
            emitDebug(
                "放行 \(held.fingerCount)指(22ms 无震动/系统拖拽) [wait=\(waitMs)ms dens=\(String(format: "%.2f", held.averageDensity)) disp=\(String(format: "%.3f", held.displacement))]"
            )
        }
    }

    // MARK: - 统一副作用执行器（始终在 stateLock 锁外调用）

    private func perform(_ effects: [ClickEffect], currentEvent: CGEvent?) -> Bool {
        var shouldPassOriginal = false

        for effect in effects {
            switch effect {
            case .passOriginal:
                shouldPassOriginal = true

            case .swallowOriginal:
                shouldPassOriginal = false

            case .holdOriginal:
                shouldPassOriginal = false

            case .scheduleTimeout(let id, let ms):
                let workItem = DispatchWorkItem { [weak self] in
                    self?.handlePendingClickTimeout(id: id)
                }
                let box = SendableBox(value: workItem)
                stateLock.withLock { state in
                    state.timeoutWorkItems[id] = box
                }
                timerQueue.asyncAfter(deadline: .now() + .milliseconds(ms), execute: workItem)

            case .cancelTimeout(let id):
                let removed = stateLock.withLock { state in
                    state.timeoutWorkItems.removeValue(forKey: id)
                }
                removed?.value.cancel()

            case .repostHeldMouseDown(let id):
                if let held = stateLock.withLock({ $0.heldEvents[id] }) {
                    postSyntheticMouseEvent(type: .leftMouseDown, held: held)
                }

            case .repostHeldMouseUp(let id):
                if let held = stateLock.withLock({ $0.heldEvents[id] }) {
                    postSyntheticMouseEvent(type: .leftMouseUp, held: held)
                }

            case .repostCurrent:
                if let copied = currentEvent?.copy() {
                    copied.setIntegerValueField(.eventSourceUserData, value: ActionDispatcher.selfInjectedUserData)
                    copied.post(tap: .cghidEventTap)
                }

            case .lockThreeFingerDrag:
                onSystemDragPassthrough()

            case .markPhysicalClickConsumed:
                onPhysicalClickConsumed()

            case .dispatch(let gesture):
                let callback = onGestureTriggered
                actionDispatcher.dispatchIfActive(gesture: gesture) { executedAction, isSimulated in
                    callback(gesture, executedAction, isSimulated)
                }
            }
        }

        // 清理已不再被引用的暂扣鼠标按下记录
        stateLock.withLock { state in
            let activeID = state.sequencer.pending?.id
            if activeID == nil {
                state.heldEvents.removeAll(keepingCapacity: true)
            } else {
                state.heldEvents = state.heldEvents.filter { $0.key == activeID }
            }
        }

        return shouldPassOriginal
    }

    private func postSyntheticMouseEvent(type: CGEventType, held: HeldMouseDown) {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let reposted = CGEvent(
                  mouseEventSource: source,
                  mouseType: type,
                  mouseCursorPosition: held.location,
                  mouseButton: .left
              ) else {
            return
        }
        reposted.setIntegerValueField(.mouseEventClickState, value: held.clickState)
        reposted.flags = held.flags
        reposted.setIntegerValueField(.eventSourceUserData, value: ActionDispatcher.selfInjectedUserData)
        reposted.post(tap: .cghidEventTap)
    }

    private func emitDebug(_ message: String) {
        onClickDecisionDebug?(message)
    }
}
