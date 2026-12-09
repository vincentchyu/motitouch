import Foundation

/// 物理点按与系统三指拖拽裁决结果（纯值无依赖，供 EventTapInterceptor 与单元测试共同验证）
public enum MouseDownDecision: Sendable, Equatable {
    case passthrough(lockThreeFingerDrag: Bool, reason: String)
    case interceptImmediately(gesture: GestureKind, reason: String)
    case deferForHaptic(gesture: GestureKind)
}

/// 22ms 等待期内收到 leftMouseUp 的处理裁决
public enum MouseUpWhilePendingDecision: Sendable, Equatable {
    case ignoreConcurrentUp
    case passthroughWithoutDragLock
}

/// 22ms 震动裁决窗口超时时的最终裁决
public enum TimeoutDecision: Sendable, Equatable {
    case intercept(reason: String)
    case passthroughAndLockDrag
}

/// 纯值物理点按裁决引擎（收口 22ms 震动裁决、0ms 并发抬指忽略、4 指即时拦截与静态重压兜底策略）
public enum PhysicalClickArbiter {
    /// 等待 Force Touch 震动回馈的最长裁决窗口（毫秒）
    public static let hapticArbitrationTimeoutMs: Int = 22
    /// 忽略系统三指拖拽引擎并发瞬时 leftMouseUp 的阈值（毫秒）
    public static let concurrentMouseUpIgnoreThresholdMs: Double = 15.0
    /// 超过该指尖位移的 3 指按下直接放行拖拽
    public static let dragImmediatePassthroughDisplacement: Double = 0.022
    /// 三指静态重压兜底电容密度阈值（实测三指拖拽/轻放 1.11~1.49，物理震动按压 1.61~1.78）
    public static let staticHeavyPressDensityThreshold: Double = 1.58
    /// 静态重压兜底初始帧最大允许指尖位移
    public static let staticHeavyPressInitialMaxDisplacement: Double = 0.010
    /// 静态重压兜底超时帧最大允许指尖位移
    public static let staticHeavyPressCurrentMaxDisplacement: Double = 0.012
    /// 同一记物理按压防抖最小间隔（秒）
    public static let physicalClickDebounceSeconds: Double = 0.12

    /// 评估 `leftMouseDown` 到达瞬间的策略分支
    public static func evaluateMouseDown(
        snapshot: ActiveTouchSnapshot,
        actionIsActive: Bool,
        hasPhysicalSignal: Bool
    ) -> MouseDownDecision {
        let gesture: GestureKind
        switch snapshot.activeCount {
        case 3: gesture = .threeFingerClick
        case 4: gesture = .fourFingerClick
        default:
            return .passthrough(lockThreeFingerDrag: false, reason: "非目标手势或未启用")
        }

        guard actionIsActive else {
            return .passthrough(lockThreeFingerDrag: false, reason: "非目标手势或未启用")
        }

        // 4 指不存在系统拖拽冲突：唯一来源即物理按压
        if gesture == .fourFingerClick {
            return .interceptImmediately(gesture: .fourFingerClick, reason: "即时")
        }

        // 若三指已锁定拖拽或已滑动较大位移，直接原样放行
        if snapshot.isThreeFingerDragging || snapshot.maxFingerDisplacement > dragImmediatePassthroughDisplacement {
            return .passthrough(lockThreeFingerDrag: true, reason: "拖拽滑动中")
        }

        if hasPhysicalSignal {
            return .interceptImmediately(gesture: .threeFingerClick, reason: "即时")
        }

        return .deferForHaptic(gesture: .threeFingerClick)
    }

    /// 评估 22ms 等待期内收到 `leftMouseUp` 时的处理动作
    public static func evaluateMouseUpWhilePending(elapsedMs: Double) -> MouseUpWhilePendingDecision {
        if elapsedMs < concurrentMouseUpIgnoreThresholdMs {
            return .ignoreConcurrentUp
        }
        return .passthroughWithoutDragLock
    }

    /// 评估 22ms 裁决超时后的最终动作
    public static func evaluateTimeout(
        pendingDensity: Double,
        pendingDisplacement: Double,
        currentSnapshot: ActiveTouchSnapshot,
        hasPhysicalSignal: Bool
    ) -> TimeoutDecision {
        if hasPhysicalSignal {
            return .intercept(reason: "22ms 硬件确认")
        }

        let peakDensity = max(pendingDensity, currentSnapshot.averageDensity)
        let isStationary = !currentSnapshot.isThreeFingerDragging
            && pendingDisplacement <= staticHeavyPressInitialMaxDisplacement
            && currentSnapshot.maxFingerDisplacement <= staticHeavyPressCurrentMaxDisplacement

        if isStationary && peakDensity >= staticHeavyPressDensityThreshold {
            return .intercept(reason: "静态重压确认")
        }

        return .passthroughAndLockDrag
    }

    /// 判断当前物理点按是否通过 120ms 防抖与单周期未消费门禁
    public static func canDispatchClick(
        now: Double,
        lastDispatchTime: Double,
        alreadyConsumed: Bool
    ) -> Bool {
        !alreadyConsumed && (now - lastDispatchTime) >= physicalClickDebounceSeconds
    }
}
