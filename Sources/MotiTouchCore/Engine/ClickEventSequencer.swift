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

/// 左键按压被吞噬的原因（供日志排查区分物理点按、TipTap 与三指合并）
public enum LeftPressSuppressionReason: Sendable, Equatable {
    case physicalClick
    case tipTap
    case threeFingerMerge
}

/// 纯值物理点按裁决与事件序列器
///
/// 1. 四指 / 五指物理点按按压即时拦截：系统没有 4/5 指拖拽，按下即可裁决并把这一次按压的「按下 → 拖动 → 抬起」整体吞掉；
/// 2. TipTap 伴生点击全周期抑制：候选期/连击期事前抑制 + 触发后 250ms + 周期全部抬指后 150ms 尾帧抑制，同时覆盖左键与右键；
/// 3. 三指合并伴生左键拖拽轻量抑制：收缩期/已触发期事前抑制 + 触发后 250ms + 周期全部抬指后 150ms 尾帧抑制，仅覆盖左键；
/// 4. 左右键吞噬状态互相隔离，每次按下都会重置对应按键的吞噬标记，即使抬起事件丢失也不影响下一次点击。
public struct ClickEventSequencer: Sendable, Equatable {
    /// 同一次物理按压防抖最小间隔（秒）
    public static let physicalClickDebounceSeconds: Double = 0.12
    /// TipTap 触发后的伴生左右键点击抑制窗口（秒）
    public static let tipTapClickSuppressionSeconds: Double = 0.25
    /// TipTap 周期结束（全部抬指）后的尾帧伴生左右键抑制窗口（秒）
    public static let tipTapCycleEndSuppressionSeconds: Double = 0.15
    /// 三指合并触发后的伴生左键拖拽抑制窗口（秒）
    public static let threeFingerMergeClickSuppressionSeconds: Double = 0.25
    /// 三指合并周期结束（全部抬指）后的尾帧伴生左键抑制窗口（秒）
    public static let threeFingerMergeCycleEndSuppressionSeconds: Double = 0.15

    /// 当前这次左键按压的按下已被吞掉，其后的拖动与抬起也必须吞掉
    public private(set) var isSwallowingLeftPress: Bool = false
    /// 最近一次左键按压被吞噬的原因（每次左键按下入口重置）
    public private(set) var lastLeftSwallowReason: LeftPressSuppressionReason? = nil
    /// 当前这次右键按压的按下已被吞掉，其后的拖动与抬起也必须吞掉
    public private(set) var isSwallowingRightPress: Bool = false
    public private(set) var lastDispatchTime: Double = -Double.greatestFiniteMagnitude
    public private(set) var lastTipTapTriggerTime: Double = -Double.greatestFiniteMagnitude
    public private(set) var lastTipTapCycleEndTime: Double = -Double.greatestFiniteMagnitude
    public private(set) var lastThreeFingerMergeTriggerTime: Double = -Double.greatestFiniteMagnitude
    public private(set) var lastThreeFingerMergeCycleEndTime: Double = -Double.greatestFiniteMagnitude

    public init() {}

    /// 记录一次有效 TipTap 手势触发时间，用于抑制系统轻点产生的伴生左右键点击
    public mutating func recordTipTapTriggered(at now: Double) {
        lastTipTapTriggerTime = now
    }

    /// 记录一个曾触发 TipTap 的触摸周期结束时间，用于抑制最后抬指瞬间产生的伴生左右键点击
    public mutating func recordTipTapCycleEnded(at now: Double) {
        lastTipTapCycleEndTime = now
    }

    /// 记录一次有效三指合并手势触发时间，用于抑制伴生左键拖拽
    public mutating func recordThreeFingerMergeTriggered(at now: Double) {
        lastThreeFingerMergeTriggerTime = now
    }

    /// 记录一个曾触发三指合并的触摸周期结束时间，用于抑制最后抬指瞬间的伴生左键事件
    public mutating func recordThreeFingerMergeCycleEnded(at now: Double) {
        lastThreeFingerMergeCycleEndTime = now
    }

    public mutating func handleMouseDown(
        activeFingerCount: Int,
        actionIsActive: Bool,
        fiveFingerClickActive: Bool = false,
        tipTapInteractionActive: Bool = false,
        tipTapActionActive: Bool = false,
        threeFingerMergeInteractionActive: Bool = false,
        threeFingerMergeActionActive: Bool = false,
        now: Double
    ) -> [ClickEffect] {
        // 新的一次按下取代旧的左键吞噬标记
        isSwallowingLeftPress = false
        lastLeftSwallowReason = nil

        if let physicalGesture = physicalClickGesture(
            activeFingerCount: activeFingerCount,
            fourFingerClickActive: actionIsActive,
            fiveFingerClickActive: fiveFingerClickActive
        ) {
            lastLeftSwallowReason = .physicalClick
            return swallowPhysicalClick(gesture: physicalGesture, now: now)
        }

        if shouldSuppressTipTapClick(
            tipTapInteractionActive: tipTapInteractionActive,
            tipTapActionActive: tipTapActionActive,
            now: now
        ) {
            isSwallowingLeftPress = true
            lastLeftSwallowReason = .tipTap
            return [.swallowOriginal]
        }

        if shouldSuppressThreeFingerMergeClick(
            threeFingerMergeInteractionActive: threeFingerMergeInteractionActive,
            threeFingerMergeActionActive: threeFingerMergeActionActive,
            now: now
        ) {
            isSwallowingLeftPress = true
            lastLeftSwallowReason = .threeFingerMerge
            return [.swallowOriginal]
        }

        return [.passOriginal]
    }

    private func physicalClickGesture(
        activeFingerCount: Int,
        fourFingerClickActive: Bool,
        fiveFingerClickActive: Bool
    ) -> GestureKind? {
        if activeFingerCount == 4, fourFingerClickActive {
            return .fourFingerClick
        }
        if activeFingerCount == 5, fiveFingerClickActive {
            return .fiveFingerClick
        }
        return nil
    }

    private mutating func swallowPhysicalClick(gesture: GestureKind, now: Double) -> [ClickEffect] {
        isSwallowingLeftPress = true
        var effects: [ClickEffect] = [.markPhysicalClickConsumed]
        if (now - lastDispatchTime) >= Self.physicalClickDebounceSeconds {
            lastDispatchTime = now
            effects.append(.dispatch(gesture))
        }
        effects.append(.swallowOriginal)
        return effects
    }

    public func handleMouseDragged() -> [ClickEffect] {
        isSwallowingLeftPress ? [.swallowOriginal] : [.passOriginal]
    }

    public mutating func handleMouseUp() -> [ClickEffect] {
        defer { isSwallowingLeftPress = false }
        return isSwallowingLeftPress ? [.swallowOriginal] : [.passOriginal]
    }

    public mutating func handleRightMouseDown(
        tipTapInteractionActive: Bool,
        tipTapActionActive: Bool,
        now: Double
    ) -> [ClickEffect] {
        // 新的一次右键按下取代旧的右键吞噬标记
        isSwallowingRightPress = false

        if shouldSuppressTipTapClick(
            tipTapInteractionActive: tipTapInteractionActive,
            tipTapActionActive: tipTapActionActive,
            now: now
        ) {
            isSwallowingRightPress = true
            return [.swallowOriginal]
        }

        return [.passOriginal]
    }

    public func handleRightMouseDragged() -> [ClickEffect] {
        isSwallowingRightPress ? [.swallowOriginal] : [.passOriginal]
    }

    public mutating func handleRightMouseUp() -> [ClickEffect] {
        defer { isSwallowingRightPress = false }
        return isSwallowingRightPress ? [.swallowOriginal] : [.passOriginal]
    }

    private func shouldSuppressTipTapClick(
        tipTapInteractionActive: Bool,
        tipTapActionActive: Bool,
        now: Double
    ) -> Bool {
        if tipTapActionActive && tipTapInteractionActive {
            return true
        }
        return isInTipTapSuppressionWindow(now: now)
    }

    private func isInTipTapSuppressionWindow(now: Double) -> Bool {
        let sinceTipTap = now - lastTipTapTriggerTime
        if sinceTipTap >= 0, sinceTipTap <= Self.tipTapClickSuppressionSeconds + 1e-9 {
            return true
        }
        let sinceCycleEnd = now - lastTipTapCycleEndTime
        if sinceCycleEnd >= 0, sinceCycleEnd <= Self.tipTapCycleEndSuppressionSeconds + 1e-9 {
            return true
        }
        return false
    }

    private func shouldSuppressThreeFingerMergeClick(
        threeFingerMergeInteractionActive: Bool,
        threeFingerMergeActionActive: Bool,
        now: Double
    ) -> Bool {
        if threeFingerMergeActionActive && threeFingerMergeInteractionActive {
            return true
        }
        return isInThreeFingerMergeSuppressionWindow(now: now)
    }

    private func isInThreeFingerMergeSuppressionWindow(now: Double) -> Bool {
        let sinceMerge = now - lastThreeFingerMergeTriggerTime
        if sinceMerge >= 0, sinceMerge <= Self.threeFingerMergeClickSuppressionSeconds + 1e-9 {
            return true
        }
        let sinceCycleEnd = now - lastThreeFingerMergeCycleEndTime
        if sinceCycleEnd >= 0, sinceCycleEnd <= Self.threeFingerMergeCycleEndSuppressionSeconds + 1e-9 {
            return true
        }
        return false
    }
}
