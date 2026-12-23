import Foundation

/// 手势状态机单步处理输出
public struct StateMachineStepResult: Sendable, Equatable {
    public let triggeredGesture: GestureKind?
    public let snapshot: ActiveTouchSnapshot
    /// 本帧是否刚结束一个曾触发过 TipTap 的触摸周期（用于全部抬指后的尾帧伴生点击抑制）
    public let didEndTipTapCycle: Bool
    /// 本帧是否首次进入三指拖拽保护锁定（每触摸周期至多为 true 一次）
    public let didEnterThreeFingerDragLock: Bool
    /// 本帧是否刚结束一个曾触发过三指合并的触摸周期（用于全部抬指后的尾帧伴生左键抑制）
    public let didEndThreeFingerMergeCycle: Bool

    public init(
        triggeredGesture: GestureKind?,
        snapshot: ActiveTouchSnapshot,
        didEndTipTapCycle: Bool = false,
        didEnterThreeFingerDragLock: Bool = false,
        didEndThreeFingerMergeCycle: Bool = false
    ) {
        self.triggeredGesture = triggeredGesture
        self.snapshot = snapshot
        self.didEndTipTapCycle = didEndTipTapCycle
        self.didEnterThreeFingerDragLock = didEnterThreeFingerDragLock
        self.didEndThreeFingerMergeCycle = didEndThreeFingerMergeCycle
    }
}

/// 纯值确定性手势状态机（负责三指合并、单指锚定左右轻触与四指轻触判定，并与物理点按互斥）
public final class GestureStateMachine: @unchecked Sendable {
    private struct TipTapCandidate {
        let tapperID: Int32
        let startTime: Double
        let tapperStartPoint: TouchPoint
        let anchorStartPoint: TouchPoint
        var maxTapperDisplacement: Double
        var maxAnchorDisplacement: Double
        let direction: GestureKind
    }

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

    private var tipTapAnchorID: Int32?
    private var tipTapAnchorSoloStartTime: Double?
    private var tipTapAnchorSoloReference: TouchPoint?
    private var tipTapCandidate: TipTapCandidate?
    private var disqualifiedTapperID: Int32?
    private var hasTriggeredTipTapInCycle: Bool = false
    private var isTipTapChainArmed: Bool = false
    private var isTipTapLockedOutInCycle: Bool = false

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

    /// 强制重置状态机（设备休眠唤醒或断开重连时调用）
    public func reset() {
        resetCycleStateOnly()
        latestSnapshot = .empty
    }

    /// 处理单帧触控数据并返回本帧识别结果
    public func process(frame: TouchFrame) -> StateMachineStepResult {
        let activePoints = filter.filter(frame: frame, thresholds: thresholds)
        let count = activePoints.count

        // 所有手指离开触控板：结算轻触（Tap）并重置周期
        if count == 0 {
            let emptySnapshot = ActiveTouchSnapshot(
                timestamp: frame.timestamp,
                activePoints: [],
                isTipTapInteractionActive: false,
                isThreeFingerMergeInteractionActive: false
            )
            latestSnapshot = emptySnapshot
            let endedTipTapCycle = hasTriggeredTipTapInCycle
            let endedMergeCycle = hasTriggeredMerge
            let tapGesture = evaluateTapOnRelease(releaseTimestamp: frame.timestamp)
            resetCycleStateOnly()
            return StateMachineStepResult(
                triggeredGesture: tapGesture,
                snapshot: emptySnapshot,
                didEndTipTapCycle: endedTipTapCycle,
                didEnterThreeFingerDragLock: false,
                didEndThreeFingerMergeCycle: endedMergeCycle
            )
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
        var didEnterDragLock = false
        var isThreeFingerMergeConverging = false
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
                    didEnterDragLock = true
                }

                let contraction = startRadius - metrics.radius
                let isConvergenceDominant = !thresholds.enableThreeFingerDragProtection
                    || centroidShift <= 0.03
                    || (contraction / max(centroidShift, 0.0001)) >= thresholds.mergeMinConvergenceRatio
                let convergeThreshold = min(0.82, thresholds.dragLockMinRadiusRatio)

                // 明确向内收缩信号（数学上与 dragLockMinRadiusRatio 严格互斥，避免误伤正常平行拖拽）
                if !isThreeFingerDragging,
                   !wasPhysicalClickConsumed,
                   startRadius >= thresholds.mergeMinStartRadius,
                   radiusRatio <= convergeThreshold,
                   isConvergenceDominant {
                    isThreeFingerMergeConverging = true
                }

                // 防线 2：未进入拖拽锁定时，校验收缩幅度及相对平移主导比
                if !isThreeFingerDragging,
                   !hasTriggeredMerge,
                   !wasPhysicalClickConsumed,
                   startRadius >= thresholds.mergeMinStartRadius,
                   radiusRatio < thresholds.mergeRatioThreshold,
                   isConvergenceDominant {
                    hasTriggeredMerge = true
                    triggered = .threeFingerMerge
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

        // 单指锚定左右轻触（TipTap）判定
        if let tipTapTriggered = evaluateTipTap(activePoints: activePoints, timestamp: frame.timestamp) {
            triggered = tipTapTriggered
        }

        let tipTapActive = (tipTapCandidate != nil) || hasTriggeredTipTapInCycle
        let mergeInteractionActive = !isThreeFingerDragging && !wasPhysicalClickConsumed && (hasTriggeredMerge || isThreeFingerMergeConverging)
        let snapshot = ActiveTouchSnapshot(
            timestamp: frame.timestamp,
            activePoints: activePoints,
            isTipTapInteractionActive: tipTapActive,
            isThreeFingerMergeInteractionActive: mergeInteractionActive
        )
        latestSnapshot = snapshot
        return StateMachineStepResult(
            triggeredGesture: triggered,
            snapshot: snapshot,
            didEndTipTapCycle: false,
            didEnterThreeFingerDragLock: didEnterDragLock,
            didEndThreeFingerMergeCycle: false
        )
    }

    private func evaluateTipTap(activePoints: [TouchPoint], timestamp: Double) -> GestureKind? {
        let count = activePoints.count
        if count >= 3 {
            tipTapCandidate = nil
            disqualifiedTapperID = nil
            isTipTapLockedOutInCycle = true
            return nil
        }

        if count == 1, let onlyPoint = activePoints.first {
            disqualifiedTapperID = nil
            if let candidate = tipTapCandidate {
                tipTapCandidate = nil
                if onlyPoint.id == tipTapAnchorID {
                    let duration = timestamp - candidate.startTime
                    let finalAnchorShift = max(
                        candidate.maxAnchorDisplacement,
                        candidate.anchorStartPoint.distance(to: onlyPoint)
                    )
                    if !isTipTapLockedOutInCycle,
                       !wasPhysicalClickConsumed,
                       duration >= 0,
                       duration < thresholds.tipTapMaxDuration,
                       candidate.maxTapperDisplacement < thresholds.tipTapMaxTapperDisplacement,
                       finalAnchorShift < thresholds.tipTapMaxAnchorShift {
                        hasTriggeredTipTapInCycle = true
                        isTipTapChainArmed = true
                        return candidate.direction
                    }
                    return nil
                } else {
                    // 锚点抬起、留下伴随指：以剩余手指重新建立锚点
                    tipTapAnchorID = onlyPoint.id
                    tipTapAnchorSoloStartTime = timestamp
                    tipTapAnchorSoloReference = onlyPoint
                    hasTriggeredTipTapInCycle = false
                    isTipTapChainArmed = false
                    return nil
                }
            }

            if tipTapAnchorID != onlyPoint.id {
                tipTapAnchorID = onlyPoint.id
                tipTapAnchorSoloStartTime = timestamp
                tipTapAnchorSoloReference = onlyPoint
                isTipTapChainArmed = false
            } else if let ref = tipTapAnchorSoloReference,
                      ref.distance(to: onlyPoint) > thresholds.tipTapAnchorSettleDrift {
                // 单指移动超过停稳漂移阈值，视为正在滑动光标，重置停稳计时并解除连击免检
                tipTapAnchorSoloStartTime = timestamp
                tipTapAnchorSoloReference = onlyPoint
                isTipTapChainArmed = false
            }
            return nil
        }

        // count == 2
        if isTipTapLockedOutInCycle || wasPhysicalClickConsumed {
            tipTapCandidate = nil
            return nil
        }

        if var candidate = tipTapCandidate {
            guard let anchorID = tipTapAnchorID,
                  let anchorPoint = activePoints.first(where: { $0.id == anchorID }),
                  let tapperPoint = activePoints.first(where: { $0.id == candidate.tapperID }) else {
                tipTapCandidate = nil
                return nil
            }

            candidate.maxTapperDisplacement = max(
                candidate.maxTapperDisplacement,
                candidate.tapperStartPoint.distance(to: tapperPoint)
            )
            candidate.maxAnchorDisplacement = max(
                candidate.maxAnchorDisplacement,
                candidate.anchorStartPoint.distance(to: anchorPoint)
            )

            if candidate.maxAnchorDisplacement >= thresholds.tipTapMaxAnchorShift {
                tipTapCandidate = nil
                disqualifiedTapperID = tapperPoint.id
                // 仅在尚未确认进入连续 TipTap 周期时锁定周期；已连续触发后只放弃当次并解除连击免检
                if !isTipTapChainArmed {
                    isTipTapLockedOutInCycle = true
                }
                isTipTapChainArmed = false
                return nil
            }

            if candidate.maxTapperDisplacement >= thresholds.tipTapMaxTapperDisplacement
                || (timestamp - candidate.startTime) >= thresholds.tipTapMaxDuration {
                tipTapCandidate = nil
                disqualifiedTapperID = tapperPoint.id
                return nil
            }

            tipTapCandidate = candidate
            return nil
        }

        guard let anchorID = tipTapAnchorID,
              let anchorPoint = activePoints.first(where: { $0.id == anchorID }),
              let tapperPoint = activePoints.first(where: { $0.id != anchorID }) else {
            return nil
        }

        if disqualifiedTapperID == tapperPoint.id {
            return nil
        }

        let soloHold = timestamp - (tipTapAnchorSoloStartTime ?? timestamp)
        if !isTipTapChainArmed && soloHold < thresholds.tipTapAnchorMinHold {
            // 两指几乎同时或间隔过短先后落下：锁定本周期，防后续帧误把普通双指操作当作 TipTap
            isTipTapLockedOutInCycle = true
            return nil
        }

        let dx = tapperPoint.x - anchorPoint.x
        let dy = abs(tapperPoint.y - anchorPoint.y)
        guard abs(dx) >= thresholds.tipTapMinHorizontalGap,
              anchorPoint.y >= thresholds.tipTapAnchorMinY,
              dy <= thresholds.tipTapMaxVerticalOffset else {
            disqualifiedTapperID = tapperPoint.id
            return nil
        }

        tipTapCandidate = TipTapCandidate(
            tapperID: tapperPoint.id,
            startTime: timestamp,
            tapperStartPoint: tapperPoint,
            anchorStartPoint: anchorPoint,
            maxTapperDisplacement: 0,
            maxAnchorDisplacement: 0,
            direction: dx < 0 ? .tipTapLeft : .tipTapRight
        )
        return nil
    }

    private func evaluateTapOnRelease(releaseTimestamp: Double) -> GestureKind? {
        guard let startTime = cycleStartTime else { return nil }
        guard !hasTriggeredMerge, !hasTriggeredTipTapInCycle, !wasPhysicalClickConsumed, !isThreeFingerDragging else { return nil }

        let duration = releaseTimestamp - startTime
        guard duration >= 0, duration < thresholds.tapMaxDuration else {
            return nil
        }

        let maxDisplacement = maxDisplacementByID.values.max() ?? 0
        guard maxDisplacement < thresholds.tapMaxDisplacement else {
            return nil
        }

        switch maxFingersInCycle {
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
        tipTapAnchorID = nil
        tipTapAnchorSoloStartTime = nil
        tipTapAnchorSoloReference = nil
        tipTapCandidate = nil
        disqualifiedTapperID = nil
        hasTriggeredTipTapInCycle = false
        isTipTapChainArmed = false
        isTipTapLockedOutInCycle = false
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
