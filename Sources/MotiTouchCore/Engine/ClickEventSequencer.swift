import Foundation

/// 序列器输出的副作用指令（执行顺序即数组顺序，由系统层统一在锁外执行）
public enum ClickEffect: Sendable, Equatable {
    /// 原样放行当前事件
    case passOriginal
    /// 吞掉当前事件
    case swallowOriginal
    /// 吞掉当前 leftMouseDown 并保存其参数以备补发
    case holdOriginal(id: UInt64)
    /// 在 `ms` 毫秒后触发震动裁决超时
    case scheduleTimeout(id: UInt64, ms: Int)
    /// 取消指定暂扣点击的超时任务
    case cancelTimeout(id: UInt64)
    /// 按保存的参数补发 leftMouseDown
    case repostHeldMouseDown(id: UInt64)
    /// 按保存的参数补发 leftMouseUp
    case repostHeldMouseUp(id: UInt64)
    /// 在补发的按下之后，再补发当前事件的带标记副本（保证「按下 → 当前事件」顺序）
    case repostCurrent
    /// 锁定系统三指拖拽态
    case lockThreeFingerDrag
    /// 标记当前触摸周期已被物理点按消费
    case markPhysicalClickConsumed
    /// 派发对应手势动作
    case dispatch(GestureKind)
}

/// 纯值物理点按事件时序序列器
///
/// 收口 leftMouseDown / leftMouseDragged / leftMouseUp 与压力（震动）事件之间的时序，
/// 保证补发的鼠标事件始终保持「按下 → 拖动/抬起」顺序，杜绝左键卡在按下态或误吞下一次抬起。
public struct ClickEventSequencer: Sendable, Equatable {
    /// 正在等待震动回馈裁决的暂扣点击
    public struct Pending: Sendable, Equatable {
        public let id: UInt64
        public let gesture: GestureKind
        public let createdAt: Double
        /// 等待期内已收到（并被暂扣的）并发 leftMouseUp
        public var heldUp: Bool

        public init(id: UInt64, gesture: GestureKind, createdAt: Double, heldUp: Bool) {
            self.id = id
            self.gesture = gesture
            self.createdAt = createdAt
            self.heldUp = heldUp
        }
    }

    /// 「需吞掉一次 leftMouseUp」标记的过期时间（秒）
    public static let swallowUpExpirySeconds: Double = 2.0

    public private(set) var pending: Pending?
    public private(set) var swallowUpDeadline: Double?
    public private(set) var swallowDrags: Bool = false
    public private(set) var lastDispatchTime: Double = -Double.greatestFiniteMagnitude
    public private(set) var consumedInCurrentPress: Bool = false
    private var nextID: UInt64 = 1

    public init() {}

    // MARK: - 派发门禁

    /// 当前是否允许派发物理点按（120ms 防抖 + 单次按压未消费）
    public func canClaimDispatch(now: Double) -> Bool {
        PhysicalClickArbiter.canDispatchClick(
            now: now,
            lastDispatchTime: lastDispatchTime,
            alreadyConsumed: consumedInCurrentPress
        )
    }

    /// 认领一次派发资格，成功时记录时间并标记本次按压已消费
    public mutating func claimDispatch(now: Double) -> Bool {
        guard canClaimDispatch(now: now) else { return false }
        consumedInCurrentPress = true
        lastDispatchTime = now
        return true
    }

    /// 压力回到 stage 0（物理按压释放）时调用
    public mutating func handlePressureReleased() {
        consumedInCurrentPress = false
    }

    // MARK: - 鼠标事件

    public mutating func handleMouseDown(decision: MouseDownDecision, now: Double) -> [ClickEffect] {
        var effects: [ClickEffect] = []

        // 新的一次按下取代旧的吞噬标记
        swallowUpDeadline = nil
        swallowDrags = false

        // 异常重入：先把旧的暂扣点击按原顺序补发出去
        if let old = pending {
            pending = nil
            effects.append(.cancelTimeout(id: old.id))
            effects.append(.repostHeldMouseDown(id: old.id))
            if old.heldUp {
                effects.append(.repostHeldMouseUp(id: old.id))
            }
        }

        switch decision {
        case .passthrough(let lockThreeFingerDrag, _):
            if lockThreeFingerDrag {
                effects.append(.lockThreeFingerDrag)
            }
            effects.append(.passOriginal)

        case .interceptImmediately(let gesture, _):
            swallowUpDeadline = now + Self.swallowUpExpirySeconds
            swallowDrags = true
            if claimDispatch(now: now) {
                effects.append(.markPhysicalClickConsumed)
                effects.append(.dispatch(gesture))
            }
            effects.append(.swallowOriginal)

        case .deferForHaptic(let gesture):
            let id = nextID
            nextID &+= 1
            pending = Pending(id: id, gesture: gesture, createdAt: now, heldUp: false)
            effects.append(.holdOriginal(id: id))
            effects.append(.scheduleTimeout(id: id, ms: PhysicalClickArbiter.hapticArbitrationTimeoutMs))
        }

        return effects
    }

    public mutating func handleMouseDragged(now: Double) -> [ClickEffect] {
        _ = now
        if let current = pending {
            pending = nil
            var effects: [ClickEffect] = [.cancelTimeout(id: current.id)]
            if current.gesture == .threeFingerClick {
                effects.append(.lockThreeFingerDrag)
            }
            effects.append(.repostHeldMouseDown(id: current.id))
            effects.append(.repostCurrent)
            effects.append(.swallowOriginal)
            return effects
        }
        return swallowDrags ? [.swallowOriginal] : [.passOriginal]
    }

    public mutating func handleMouseUp(now: Double) -> [ClickEffect] {
        if var current = pending {
            let elapsedMs = (now - current.createdAt) * 1000.0
            switch PhysicalClickArbiter.evaluateMouseUpWhilePending(elapsedMs: elapsedMs) {
            case .ignoreConcurrentUp:
                // 系统三指引擎常在按下瞬间并发 0ms 的抬起：暂扣（不放行），继续等待震动回馈
                current.heldUp = true
                pending = current
                return [.swallowOriginal]

            case .passthroughWithoutDragLock:
                pending = nil
                return [
                    .cancelTimeout(id: current.id),
                    .repostHeldMouseDown(id: current.id),
                    .repostCurrent,
                    .swallowOriginal
                ]
            }
        }

        if let deadline = swallowUpDeadline, now <= deadline {
            swallowUpDeadline = nil
            swallowDrags = false
            return [.swallowOriginal]
        }

        swallowUpDeadline = nil
        swallowDrags = false
        return [.passOriginal]
    }

    // MARK: - 震动裁决

    /// stage >= 1 的震动回馈到达且存在暂扣点击时调用
    public mutating func handleHapticConfirmed(now: Double) -> [ClickEffect] {
        guard let current = pending else { return [] }
        pending = nil
        return settleIntercept(current, now: now, alreadyConsumed: false, leadingEffects: [.cancelTimeout(id: current.id)])
    }

    /// 22ms 裁决窗口超时
    public mutating func handleTimeout(id: UInt64, decision: TimeoutDecision, now: Double) -> [ClickEffect] {
        guard let current = pending, current.id == id else { return [] }
        pending = nil

        switch decision {
        case .intercept:
            return settleIntercept(current, now: now, alreadyConsumed: consumedInCurrentPress, leadingEffects: [])

        case .passthroughAndLockDrag:
            if current.heldUp {
                // 按下与抬起都已被暂扣：按顺序补发，不锁拖拽
                return [
                    .repostHeldMouseDown(id: current.id),
                    .repostHeldMouseUp(id: current.id)
                ]
            }
            var effects: [ClickEffect] = []
            if current.gesture == .threeFingerClick {
                effects.append(.lockThreeFingerDrag)
            }
            effects.append(.repostHeldMouseDown(id: current.id))
            return effects
        }
    }

    // MARK: - 内部

    private mutating func settleIntercept(
        _ current: Pending,
        now: Double,
        alreadyConsumed: Bool,
        leadingEffects: [ClickEffect]
    ) -> [ClickEffect] {
        let canDispatch = PhysicalClickArbiter.canDispatchClick(
            now: now,
            lastDispatchTime: lastDispatchTime,
            alreadyConsumed: alreadyConsumed
        )
        consumedInCurrentPress = true

        if current.heldUp {
            // 抬起已被暂扣，无需再吞下一次抬起
            swallowUpDeadline = nil
            swallowDrags = false
        } else {
            swallowUpDeadline = now + Self.swallowUpExpirySeconds
            swallowDrags = true
        }

        var effects = leadingEffects
        if canDispatch {
            lastDispatchTime = now
            effects.append(.markPhysicalClickConsumed)
            effects.append(.dispatch(current.gesture))
        }
        return effects
    }
}
