import Foundation

/// 触控帧防误触滤波器：过滤非接触态点与边缘手掌大面积噪点
public struct PalmRejectionFilter: Sendable {
    public init() {}

    /// 过滤原始帧并返回有效接触点列表
    public func filter(frame: TouchFrame, thresholds: GestureThresholds) -> [TouchPoint] {
        frame.points.filter { point in
            guard point.phase.isActiveContact else {
                return false
            }
            let inEdgeZone = point.x < thresholds.palmEdgeMarginX
                || point.x > (1.0 - thresholds.palmEdgeMarginX)
                || point.y < thresholds.palmEdgeMarginY
            if inEdgeZone && point.size > thresholds.palmMaxEdgeSize {
                return false
            }
            return true
        }
    }
}
