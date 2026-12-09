import Foundation

/// 手势状态机单步处理输出
public struct StateMachineStepResult: Sendable, Equatable {
    public let triggeredGesture: GestureKind?
    public let snapshot: ActiveTouchSnapshot

    public init(triggeredGesture: GestureKind?, snapshot: ActiveTouchSnapshot) {
        self.triggeredGesture = triggeredGesture
        self.snapshot = snapshot
    }
}

/// 纯值确定性手势状态机（负责三指合并与三/四指轻触判定，并与物理点按互斥）
public final class GestureStateMachine: @unchecked Sendable {
    private var thresholds: GestureThresholds
    private let filter = PalmRejectionFilter()

    private var cycleStartTime: Double?
    private var maxFingersInCycle: Int = 0
    private var initialPoints: [Int32: TouchPoint] = [:]
    private var maxDisplacementByID: [Int32: Double] = [:]

    private var mergeStartRadius: Double?
    private var mergeStartCentroid: (x: Double, y: Double)?
    private var isThreeFingerDragging: Bool = false
    private var hasTriggeredMerge: Bool = false
    private var wasPhysicalClickConsumed: Bool = false

    public private(set) var latestSnapshot: ActiveTouchSnapshot = .empty

    public init(thresholds: GestureThresholds = .default) {
        self.thresholds = thresholds
    }

    /// 动态更新阈值（配置变更时调用）
    public func updateThresholds(_ newThresholds: GestureThresholds) {
        self.thresholds = newThresholds
    }

    /// 标记当前触摸周期已被物理点按（Click）消费，抬指时禁止重复触发轻触（Tap）
    public func markPhysicalClickConsumed() {
        wasPhysicalClickConsumed = true
    }

    /// 外部事件拦截器放行系统三指拖拽合成点击时调用，立即锁定当前周期为拖拽态
    public func markSystemThreeFingerDragDetected() {
        isThreeFingerDragging = true
        latestSnapshot = ActiveTouchSnapshot(
            timestamp: latestSnapshot.timestamp,
            activePoints: latestSnapshot.activePoints,
            isThreeFingerDragging: true,
            maxFingerDisplacement: latestSnapshot.maxFingerDisplacement
        )
    }

    /// 强制重置状态机（设备休眠唤醒或断开重连时调用）
    public func reset() {
        cycleStartTime = nil
        maxFingersInCycle = 0
        initialPoints.removeAll(keepingCapacity: true)
        maxDisplacementByID.removeAll(keepingCapacity: true)
        mergeStartRadius = nil
        mergeStartCentroid = nil
        isThreeFingerDragging = false
        hasTriggeredMerge = false
        wasPhysicalClickConsumed = false
        latestSnapshot = .empty
    }

    /// 处理单帧触控数据并返回本帧识别结果
    public func process(frame: TouchFrame) -> StateMachineStepResult {
        let activePoints = filter.filter(frame: frame, thresholds: thresholds)
        let count = activePoints.count

        // 所有手指离开触控板：结算轻触（Tap）并重置周期
        if count == 0 {
            let emptySnapshot = ActiveTouchSnapshot(timestamp: frame.timestamp, activePoints: [])
            latestSnapshot = emptySnapshot
            let tapGesture = evaluateTapOnRelease(releaseTimestamp: frame.timestamp)
            resetCycleStateOnly()
            return StateMachineStepResult(triggeredGesture: tapGesture, snapshot: emptySnapshot)
        }

        // 新触摸周期开始
        if cycleStartTime == nil {
            cycleStartTime = frame.timestamp
        }

        if count > maxFingersInCycle {
            maxFingersInCycle = count
        }

        // 记录每根手指的初始坐标与最大位移
        for point in activePoints {
            if let start = initialPoints[point.id] {
                let displacement = start.distance(to: point)
                let previousMax = maxDisplacementByID[point.id] ?? 0
                if displacement > previousMax {
                    maxDisplacementByID[point.id] = displacement
                }
            } else {
                initialPoints[point.id] = point
                maxDisplacementByID[point.id] = 0
            }
        }

        // 三指合并（Pinch / Merge）与系统三指拖拽互斥判定
        var triggered: GestureKind? = nil
        if count == 3 {
            let metrics = spreadMetrics(of: activePoints)
            if let startRadius = mergeStartRadius, let startCentroid = mergeStartCentroid {
                let centroidShift = hypot(metrics.centroid.x - startCentroid.x, metrics.centroid.y - startCentroid.y)
                let radiusRatio = startRadius > 0 ? (metrics.radius / startRadius) : 1.0

                // 防线 1：早期拖拽态锁定（三指保持相对间距整体平移超过阈值即锁定为拖拽）
                if thresholds.enableThreeFingerDragProtection,
                   !isThreeFingerDragging,
                   !hasTriggeredMerge,
                   centroidShift >= thresholds.dragLockCentroidThreshold,
                   radiusRatio > thresholds.dragLockMinRadiusRatio {
                    isThreeFingerDragging = true
                }

                // 防线 2：未进入拖拽锁定时，校验收缩幅度及相对平移主导比
                if !isThreeFingerDragging,
                   !hasTriggeredMerge,
                   !wasPhysicalClickConsumed,
                   startRadius >= thresholds.mergeMinStartRadius,
                   radiusRatio < thresholds.mergeRatioThreshold {
                    let contraction = startRadius - metrics.radius
                    let isConvergenceDominant = !thresholds.enableThreeFingerDragProtection
                        || centroidShift <= 0.03
                        || (contraction / max(centroidShift, 0.0001)) >= thresholds.mergeMinConvergenceRatio
                    if isConvergenceDominant {
                        hasTriggeredMerge = true
                        triggered = .threeFingerMerge
                    }
                }
            } else if metrics.radius >= thresholds.mergeMinStartRadius {
                mergeStartRadius = metrics.radius
                mergeStartCentroid = metrics.centroid
            }
        } else {
            // 接触点数不再是 3 时重置合并起始基准，但保留 isThreeFingerDragging 直至全部抬指
            mergeStartRadius = nil
            mergeStartCentroid = nil
        }

        let maxDisplacement = maxDisplacementByID.values.max() ?? 0
        let snapshot = ActiveTouchSnapshot(
            timestamp: frame.timestamp,
            activePoints: activePoints,
            isThreeFingerDragging: isThreeFingerDragging,
            maxFingerDisplacement: maxDisplacement
        )
        latestSnapshot = snapshot
        return StateMachineStepResult(triggeredGesture: triggered, snapshot: snapshot)
    }

    private func evaluateTapOnRelease(releaseTimestamp: Double) -> GestureKind? {
        guard let startTime = cycleStartTime else { return nil }
        guard !hasTriggeredMerge, !wasPhysicalClickConsumed, !isThreeFingerDragging else { return nil }

        let duration = releaseTimestamp - startTime
        guard duration >= 0, duration < thresholds.tapMaxDuration else {
            return nil
        }

        let maxDisplacement = maxDisplacementByID.values.max() ?? 0
        guard maxDisplacement < thresholds.tapMaxDisplacement else {
            return nil
        }

        switch maxFingersInCycle {
        case 3:
            return .threeFingerTap
        case 4:
            return .fourFingerTap
        default:
            return nil
        }
    }

    private func resetCycleStateOnly() {
        cycleStartTime = nil
        maxFingersInCycle = 0
        initialPoints.removeAll(keepingCapacity: true)
        maxDisplacementByID.removeAll(keepingCapacity: true)
        mergeStartRadius = nil
        mergeStartCentroid = nil
        isThreeFingerDragging = false
        hasTriggeredMerge = false
        wasPhysicalClickConsumed = false
    }

    /// 计算多指质心与平均扩散半径 R = (1/N) * sum ||p_i - p_bar||
    private func spreadMetrics(of points: [TouchPoint]) -> (centroid: (x: Double, y: Double), radius: Double) {
        guard !points.isEmpty else { return ((0, 0), 0) }
        let countDouble = Double(points.count)
        let centerX = points.reduce(0.0) { $0 + $1.x } / countDouble
        let centerY = points.reduce(0.0) { $0 + $1.y } / countDouble

        let totalDistance = points.reduce(0.0) { partial, point in
            let dx = point.x - centerX
            let dy = point.y - centerY
            return partial + (dx * dx + dy * dy).squareRoot()
        }
        return ((centerX, centerY), totalDistance / countDouble)
    }
}
