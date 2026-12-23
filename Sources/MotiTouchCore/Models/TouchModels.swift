import Foundation

/// 触控点在 MultitouchSupport 中的生命周期状态
public enum TouchPhase: Int32, Sendable, Equatable, Codable {
    case notTracking = 0
    case starting = 1
    case hovering = 2
    case making = 3
    case touching = 4
    case breaking = 5
    case lingering = 6
    case outOfRange = 7

    /// 是否属于物理接触触控板表面的活跃阶段
    public var isActiveContact: Bool {
        switch self {
        case .making, .touching:
            return true
        case .notTracking, .starting, .hovering, .breaking, .lingering, .outOfRange:
            return false
        }
    }
}

/// 单个归一化触控点数据（坐标系 `[0, 1]`）
public struct TouchPoint: Sendable, Equatable, Identifiable {
    public let id: Int32
    public let x: Double
    public let y: Double
    public let size: Double
    public let density: Double
    public let phase: TouchPhase

    public init(id: Int32, x: Double, y: Double, size: Double, density: Double = 0, phase: TouchPhase) {
        self.id = id
        self.x = x
        self.y = y
        self.size = size
        self.density = density
        self.phase = phase
    }

    /// 计算与另一触控点的欧氏距离
    public func distance(to other: TouchPoint) -> Double {
        let dx = x - other.x
        let dy = y - other.y
        return (dx * dx + dy * dy).squareRoot()
    }
}

/// 单帧触控回调快照
public struct TouchFrame: Sendable, Equatable {
    public let timestamp: Double
    public let points: [TouchPoint]

    public init(timestamp: Double, points: [TouchPoint]) {
        self.timestamp = timestamp
        self.points = points
    }
}

/// 供事件拦截器与 UI 雷达消费的当前活跃触点快照
public struct ActiveTouchSnapshot: Sendable, Equatable {
    public let timestamp: Double
    public let activePoints: [TouchPoint]
    /// 当前是否正处于 TipTap 候选期或连击未离板周期内（供事件拦截器事前抑制伴生左右键点击）
    public let isTipTapInteractionActive: Bool
    /// 当前是否处于三指合拢收缩期或已触发三指合并的周期内（供事件拦截器事前抑制伴生左键拖拽）
    public let isThreeFingerMergeInteractionActive: Bool

    public var activeCount: Int { activePoints.count }

    public static let empty = ActiveTouchSnapshot(
        timestamp: 0,
        activePoints: [],
        isTipTapInteractionActive: false,
        isThreeFingerMergeInteractionActive: false
    )

    public init(
        timestamp: Double,
        activePoints: [TouchPoint],
        isTipTapInteractionActive: Bool = false,
        isThreeFingerMergeInteractionActive: Bool = false
    ) {
        self.timestamp = timestamp
        self.activePoints = activePoints
        self.isTipTapInteractionActive = isTipTapInteractionActive
        self.isThreeFingerMergeInteractionActive = isThreeFingerMergeInteractionActive
    }
}
