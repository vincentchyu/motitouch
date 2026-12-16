import Foundation

/// 序列器输出的副作用指令（顺序即数组顺序，由系统层统一在锁外执行）
public enum ClickEffect: Sendable, Equatable {
    /// 原样放行当前事件
    case passOriginal
    /// 吞掉当前事件
    case swallowOriginal
    /// 标记当前触摸周期已被物理点按消费
    case markPhysicalClickConsumed
    /// 派发对应手势动作
    case dispatch(GestureKind)
}

/// 纯值物理点按裁决与事件序列器
///
/// 1. 仅四指点按参与拦截：系统没有四指拖拽，因此按下即可即时裁决，无需暂扣或等待震动回馈；
/// 2. 拦截一次四指点按时，需把这一次按压的「按下 → 拖动 → 抬起」整体吞掉，否则系统只收到孤立的抬起事件；
/// 3. TipTap 触发后开启 200ms 伴生左键点击抑制窗口，吞掉系统「轻点来点按」产生的误点击，不阻塞后续连续轻触；
/// 4. 每次按下都会重置吞噬状态，即使抬起事件丢失也不影响下一次点击，无需超时兜底。
public struct ClickEventSequencer: Sendable, Equatable {
    /// 同一次物理按压防抖最小间隔（秒）
    public static let physicalClickDebounceSeconds: Double = 0.12
    /// TipTap 触发后的伴生左键点击抑制窗口（秒）
    public static let tipTapClickSuppressionSeconds: Double = 0.20

    /// 当前这次按压的按下已被吞掉，其后的拖动与抬起也必须吞掉
    public private(set) var isSwallowingPress: Bool = false
    public private(set) var lastDispatchTime: Double = -Double.greatestFiniteMagnitude
    public private(set) var lastTipTapTriggerTime: Double = -Double.greatestFiniteMagnitude

    public init() {}

    /// 记录一次有效 TipTap 手势触发时间，用于抑制系统轻点产生的伴生左键点击
    public mutating func recordTipTapTriggered(at now: Double) {
        lastTipTapTriggerTime = now
    }

    public mutating func handleMouseDown(
        activeFingerCount: Int,
        actionIsActive: Bool,
        now: Double
    ) -> [ClickEffect] {
        // 新的一次按下取代旧的吞噬标记
        isSwallowingPress = false

        if activeFingerCount == 4, actionIsActive {
            isSwallowingPress = true

            var effects: [ClickEffect] = [.markPhysicalClickConsumed]
            if (now - lastDispatchTime) >= Self.physicalClickDebounceSeconds {
                lastDispatchTime = now
                effects.append(.dispatch(.fourFingerClick))
            }
            effects.append(.swallowOriginal)
            return effects
        }

        let sinceTipTap = now - lastTipTapTriggerTime
        if sinceTipTap >= 0, sinceTipTap <= Self.tipTapClickSuppressionSeconds + 1e-9 {
            isSwallowingPress = true
            return [.swallowOriginal]
        }

        return [.passOriginal]
    }

    public func handleMouseDragged() -> [ClickEffect] {
        isSwallowingPress ? [.swallowOriginal] : [.passOriginal]
    }

    public mutating func handleMouseUp() -> [ClickEffect] {
        defer { isSwallowingPress = false }
        return isSwallowingPress ? [.swallowOriginal] : [.passOriginal]
    }
}
