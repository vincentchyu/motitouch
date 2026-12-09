import Foundation

/// 首期聚焦的 5 个核心刚需手势
public enum GestureKind: String, CaseIterable, Identifiable, Sendable, Codable {
    case threeFingerMerge
    case threeFingerTap
    case fourFingerTap
    case threeFingerClick
    case fourFingerClick

    public var id: String { rawValue }

    /// 中文显示名称
    public var title: String {
        switch self {
        case .threeFingerMerge: return "三指合并（平行合拢）"
        case .threeFingerTap: return "三指轻触（Tap）"
        case .fourFingerTap: return "四指轻触（Tap）"
        case .threeFingerClick: return "三指点按（物理按压）"
        case .fourFingerClick: return "四指点按（物理按压）"
        }
    }

    /// 简短交互说明
    public var subtitle: String {
        switch self {
        case .threeFingerMerge: return "食指、中指、无名指平行向内收拢，无需拇指对捏"
        case .threeFingerTap: return "三指轻碰触控板后快速抬起（<180ms）"
        case .fourFingerTap: return "四指轻碰触控板后快速抬起（<180ms）"
        case .threeFingerClick: return "三指同时物理按下触控板并吞掉原左键点击"
        case .fourFingerClick: return "四指同时物理按下触控板并吞掉原左键点击"
        }
    }
}

/// 按键修饰符集合
public struct KeyModifiers: OptionSet, Sendable, Codable, Hashable {
    public let rawValue: UInt64

    public init(rawValue: UInt64) {
        self.rawValue = rawValue
    }

    public static let command = KeyModifiers(rawValue: 1 << 0)
    public static let shift = KeyModifiers(rawValue: 1 << 1)
    public static let option = KeyModifiers(rawValue: 1 << 2)
    public static let control = KeyModifiers(rawValue: 1 << 3)

    /// 人类可读修饰符前缀
    public var symbolString: String {
        var result = ""
        if contains(.control) { result += "⌃" }
        if contains(.option) { result += "⌥" }
        if contains(.shift) { result += "⇧" }
        if contains(.command) { result += "⌘" }
        return result
    }
}

/// 快捷键组合定义（使用 macOS Virtual KeyCode）
public struct KeyCombo: Sendable, Codable, Equatable, Hashable {
    public var keyCode: UInt16
    public var keyLabel: String
    public var modifiers: KeyModifiers

    public init(keyCode: UInt16, keyLabel: String, modifiers: KeyModifiers) {
        self.keyCode = keyCode
        self.keyLabel = keyLabel
        self.modifiers = modifiers
    }

    public var displayString: String {
        "\(modifiers.symbolString)\(keyLabel)"
    }

    /// 常用预设快捷键
    public static let closeTab = KeyCombo(keyCode: 13, keyLabel: "W", modifiers: [.command])
    public static let reopenTab = KeyCombo(keyCode: 17, keyLabel: "T", modifiers: [.command, .shift])
    public static let quitApp = KeyCombo(keyCode: 12, keyLabel: "Q", modifiers: [.command])
    public static let refreshPage = KeyCombo(keyCode: 15, keyLabel: "R", modifiers: [.command])
    public static let prevTab = KeyCombo(keyCode: 33, keyLabel: "[", modifiers: [.command, .shift])
    public static let nextTab = KeyCombo(keyCode: 30, keyLabel: "]", modifiers: [.command, .shift])
    public static let toggleFullScreen = KeyCombo(keyCode: 3, keyLabel: "F", modifiers: [.control, .command])
}

/// 手势触发后的映射动作
public enum GestureAction: Sendable, Codable, Equatable, Hashable {
    case none
    case middleClick
    case keyCombo(KeyCombo)

    public var displayName: String {
        switch self {
        case .none:
            return "无动作（不拦截）"
        case .middleClick:
            return "鼠标中键点击"
        case .keyCombo(let combo):
            return "快捷键 \(combo.displayString)"
        }
    }

    /// 是否需要拦截或派发（非空动作）
    public var isActive: Bool {
        self != .none
    }
}

/// 按前台应用定制的局部覆盖规则
public struct AppGestureRule: Identifiable, Sendable, Codable, Equatable {
    public var id: UUID
    public var bundleIdentifier: String
    public var appName: String
    public var isDisabledAll: Bool
    public var overrides: [GestureKind: GestureAction]

    public init(
        id: UUID = UUID(),
        bundleIdentifier: String,
        appName: String,
        isDisabledAll: Bool = false,
        overrides: [GestureKind: GestureAction] = [:]
    ) {
        self.id = id
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.isDisabledAll = isDisabledAll
        self.overrides = overrides
    }
}

/// 手势判定与防误触可调阈值
public struct GestureThresholds: Sendable, Codable, Equatable {
    /// 轻触最大持续时间（秒），默认 0.18s (180ms)
    public var tapMaxDuration: Double
    /// 轻触期间单指最大归一化位移，默认 0.03
    public var tapMaxDisplacement: Double
    /// 三指合并触发收缩比阈值（R_current / R_start），默认 0.55
    public var mergeRatioThreshold: Double
    /// 三指合并有效起始扩散半径下限，避免三指已紧贴时误触发
    public var mergeMinStartRadius: Double
    /// 边缘防误触水平边界（左右各 0.05）
    public var palmEdgeMarginX: Double
    /// 边缘防误触底边阈值（底部 0.05）
    public var palmEdgeMarginY: Double
    /// 边缘触点过滤面积上限（大于此面积且在边缘视为手掌/拇指根）
    public var palmMaxEdgeSize: Double
    /// 是否开启系统「三指拖拽」防冲突互斥保护
    public var enableThreeFingerDragProtection: Bool
    /// 触发早期拖拽锁定的质心平移阈值（默认 0.04）
    public var dragLockCentroidThreshold: Double
    /// 早期拖拽锁定期间要求的最小指距保持比（R_cur / R_start > 0.82 视为平行拖拽）
    public var dragLockMinRadiusRatio: Double
    /// 合并触发时收缩幅度需占质心平移的最小主导比（避免拖拽中斜向收指误触）
    public var mergeMinConvergenceRatio: Double

    public static let `default` = GestureThresholds(
        tapMaxDuration: 0.18,
        tapMaxDisplacement: 0.03,
        mergeRatioThreshold: 0.55,
        mergeMinStartRadius: 0.045,
        palmEdgeMarginX: 0.05,
        palmEdgeMarginY: 0.05,
        palmMaxEdgeSize: 2.2,
        enableThreeFingerDragProtection: true,
        dragLockCentroidThreshold: 0.04,
        dragLockMinRadiusRatio: 0.82,
        mergeMinConvergenceRatio: 0.45
    )

    public init(
        tapMaxDuration: Double,
        tapMaxDisplacement: Double,
        mergeRatioThreshold: Double,
        mergeMinStartRadius: Double,
        palmEdgeMarginX: Double,
        palmEdgeMarginY: Double,
        palmMaxEdgeSize: Double,
        enableThreeFingerDragProtection: Bool = true,
        dragLockCentroidThreshold: Double = 0.04,
        dragLockMinRadiusRatio: Double = 0.82,
        mergeMinConvergenceRatio: Double = 0.45
    ) {
        self.tapMaxDuration = tapMaxDuration
        self.tapMaxDisplacement = tapMaxDisplacement
        self.mergeRatioThreshold = mergeRatioThreshold
        self.mergeMinStartRadius = mergeMinStartRadius
        self.palmEdgeMarginX = palmEdgeMarginX
        self.palmEdgeMarginY = palmEdgeMarginY
        self.palmMaxEdgeSize = palmMaxEdgeSize
        self.enableThreeFingerDragProtection = enableThreeFingerDragProtection
        self.dragLockCentroidThreshold = dragLockCentroidThreshold
        self.dragLockMinRadiusRatio = dragLockMinRadiusRatio
        self.mergeMinConvergenceRatio = mergeMinConvergenceRatio
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self.default
        self.tapMaxDuration = try container.decodeIfPresent(Double.self, forKey: .tapMaxDuration) ?? defaults.tapMaxDuration
        self.tapMaxDisplacement = try container.decodeIfPresent(Double.self, forKey: .tapMaxDisplacement) ?? defaults.tapMaxDisplacement
        self.mergeRatioThreshold = try container.decodeIfPresent(Double.self, forKey: .mergeRatioThreshold) ?? defaults.mergeRatioThreshold
        self.mergeMinStartRadius = try container.decodeIfPresent(Double.self, forKey: .mergeMinStartRadius) ?? defaults.mergeMinStartRadius
        self.palmEdgeMarginX = try container.decodeIfPresent(Double.self, forKey: .palmEdgeMarginX) ?? defaults.palmEdgeMarginX
        self.palmEdgeMarginY = try container.decodeIfPresent(Double.self, forKey: .palmEdgeMarginY) ?? defaults.palmEdgeMarginY
        self.palmMaxEdgeSize = try container.decodeIfPresent(Double.self, forKey: .palmMaxEdgeSize) ?? defaults.palmMaxEdgeSize
        self.enableThreeFingerDragProtection = try container.decodeIfPresent(Bool.self, forKey: .enableThreeFingerDragProtection) ?? defaults.enableThreeFingerDragProtection
        self.dragLockCentroidThreshold = try container.decodeIfPresent(Double.self, forKey: .dragLockCentroidThreshold) ?? defaults.dragLockCentroidThreshold
        self.dragLockMinRadiusRatio = try container.decodeIfPresent(Double.self, forKey: .dragLockMinRadiusRatio) ?? defaults.dragLockMinRadiusRatio
        self.mergeMinConvergenceRatio = try container.decodeIfPresent(Double.self, forKey: .mergeMinConvergenceRatio) ?? defaults.mergeMinConvergenceRatio
    }
}

/// 全局用户配置（可持久化至 UserDefaults）
public struct MotiTouchConfig: Sendable, Codable, Equatable {
    public var isEnabled: Bool
    public var actions: [GestureKind: GestureAction]
    public var thresholds: GestureThresholds
    public var appRules: [AppGestureRule]

    public static let `default` = MotiTouchConfig(
        isEnabled: true,
        actions: [
            .threeFingerMerge: .keyCombo(.closeTab),
            .threeFingerTap: .middleClick,
            .fourFingerTap: .none,
            .threeFingerClick: .middleClick,
            .fourFingerClick: .none
        ],
        thresholds: .default,
        appRules: []
    )

    public init(
        isEnabled: Bool,
        actions: [GestureKind: GestureAction],
        thresholds: GestureThresholds,
        appRules: [AppGestureRule]
    ) {
        self.isEnabled = isEnabled
        self.actions = actions
        self.thresholds = thresholds
        self.appRules = appRules
    }

    /// 统一规则裁决：结合全局开关与前台应用规则计算最终动作
    public func resolvedAction(for gesture: GestureKind, frontmostBundleID: String?) -> GestureAction {
        guard isEnabled else { return .none }
        if let bundleID = frontmostBundleID,
           let rule = appRules.first(where: { $0.bundleIdentifier == bundleID }) {
            if rule.isDisabledAll {
                return .none
            }
            if let overrideAction = rule.overrides[gesture] {
                return overrideAction
            }
        }
        return actions[gesture] ?? .none
    }
}
