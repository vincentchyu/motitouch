import Foundation

/// 核心触控手势（三指轻触/双击/点按已移除，旧配置中的对应键在解码时被忽略）
public enum GestureKind: String, CaseIterable, Identifiable, Sendable, Codable {
    case threeFingerMerge
    case tipTapLeft
    case tipTapRight
    case fourFingerTap
    case fourFingerDoubleTap
    case fourFingerClick
    case fiveFingerClick

    public var id: String { rawValue }

    /// 中文显示名称
    public var title: String {
        switch self {
        case .threeFingerMerge: return "三指合并（平行合拢）"
        case .tipTapLeft: return "单指锚定 + 左侧轻触（食指）"
        case .tipTapRight: return "单指锚定 + 右侧轻触（无名指）"
        case .fourFingerTap: return "四指轻触（Tap）"
        case .fourFingerDoubleTap: return "四指快速轻触两次"
        case .fourFingerClick: return "四指点按（物理按压）"
        case .fiveFingerClick: return "五指点按（物理按压）"
        }
    }

    /// 简短交互说明
    public var subtitle: String {
        switch self {
        case .threeFingerMerge: return "食指、中指、无名指平行向内收拢，无需拇指对捏"
        case .tipTapLeft: return "中指停留触控板，左侧食指轻触后抬起；不抬中指可连续触发"
        case .tipTapRight: return "中指停留触控板，右侧无名指轻触后抬起；不抬中指可连续触发"
        case .fourFingerTap: return "四指轻碰触控板后快速抬起（<180ms）"
        case .fourFingerDoubleTap: return "两次四指轻触，间隔不超过 350ms；启用后单击会等待判定"
        case .fourFingerClick: return "四指同时物理按下触控板并吞掉原左键点击"
        case .fiveFingerClick: return "五指同时物理按下触控板并吞掉原左键点击，指向性极高"
        }
    }

    /// 对应的双击手势（仅四指轻触有）
    public var doubleTapCounterpart: GestureKind? {
        self == .fourFingerTap ? .fourFingerDoubleTap : nil
    }
}

/// 手势到动作的映射表；解码时忽略未知（已移除）手势，避免升级后整份配置作废
public typealias GestureActionMap = [GestureKind: GestureAction]

extension KeyedDecodingContainer {
    /// 字典以「键、值交替」的数组形式持久化；遇到已删除的手势键时跳过该对
    func decodeGestureActionMap(forKey key: Key) throws -> GestureActionMap {
        var array = try nestedUnkeyedContainer(forKey: key)
        var result: GestureActionMap = [:]
        while !array.isAtEnd {
            let rawKey = try array.decode(String.self)
            let decodedAction = try array.decode(GestureAction.self)
            if let kind = GestureKind(rawValue: rawKey) {
                if case .keyCombo(let combo) = decodedAction, combo == .toggleFullScreen {
                    result[kind] = .toggleFullScreen
                } else {
                    result[kind] = decodedAction
                }
            }
        }
        return result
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
    public static let navigateBack = KeyCombo(keyCode: 33, keyLabel: "[", modifiers: [.command])
    public static let navigateForward = KeyCombo(keyCode: 30, keyLabel: "]", modifiers: [.command])
    public static let toggleFullScreen = KeyCombo(keyCode: 3, keyLabel: "F", modifiers: [.control, .command])
}

/// 手势触发后的映射动作（解码时对已移除的旧动作容错回退为 `.none`，避免整份配置作废）
public enum GestureAction: Sendable, Codable, Equatable, Hashable {
    case none
    case middleClick
    case toggleFullScreen
    case terminateApp
    case keyCombo(KeyCombo)

    private enum CodingKeys: String, CodingKey {
        case none, middleClick, toggleFullScreen, terminateApp, keyCombo
    }

    private enum KeyComboPayloadKeys: String, CodingKey {
        case _0
    }

    private struct UnknownCodingKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let rawContainer = try decoder.container(keyedBy: UnknownCodingKey.self)
        guard let firstKey = rawContainer.allKeys.first else {
            self = .none
            return
        }
        switch firstKey.stringValue {
        case CodingKeys.none.rawValue:
            self = .none
        case CodingKeys.middleClick.rawValue:
            self = .middleClick
        case CodingKeys.toggleFullScreen.rawValue:
            self = .toggleFullScreen
        case CodingKeys.terminateApp.rawValue:
            self = .terminateApp
        case CodingKeys.keyCombo.rawValue:
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let nested = try container.nestedContainer(keyedBy: KeyComboPayloadKeys.self, forKey: .keyCombo)
            let combo = try nested.decode(KeyCombo.self, forKey: ._0)
            self = (combo == .toggleFullScreen) ? .toggleFullScreen : .keyCombo(combo)
        default:
            // 兼容已移除的旧动作（如 openLaunchpad）
            self = .none
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .none:
            _ = container.nestedContainer(keyedBy: UnknownCodingKey.self, forKey: .none)
        case .middleClick:
            _ = container.nestedContainer(keyedBy: UnknownCodingKey.self, forKey: .middleClick)
        case .toggleFullScreen:
            _ = container.nestedContainer(keyedBy: UnknownCodingKey.self, forKey: .toggleFullScreen)
        case .terminateApp:
            _ = container.nestedContainer(keyedBy: UnknownCodingKey.self, forKey: .terminateApp)
        case .keyCombo(let combo):
            var nested = container.nestedContainer(keyedBy: KeyComboPayloadKeys.self, forKey: .keyCombo)
            try nested.encode(combo, forKey: ._0)
        }
    }

    public var displayName: String {
        switch self {
        case .none:
            return "无动作（不拦截）"
        case .middleClick:
            return "鼠标中键点击"
        case .toggleFullScreen:
            return "进入 / 退出全屏"
        case .terminateApp:
            return "直接退出应用"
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
    public var overrides: GestureActionMap

    private enum CodingKeys: String, CodingKey {
        case id, bundleIdentifier, appName, isDisabledAll, overrides
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        bundleIdentifier = try container.decode(String.self, forKey: .bundleIdentifier)
        appName = try container.decode(String.self, forKey: .appName)
        isDisabledAll = try container.decode(Bool.self, forKey: .isDisabledAll)
        overrides = try container.decodeGestureActionMap(forKey: .overrides)
    }

    public init(
        id: UUID = UUID(),
        bundleIdentifier: String,
        appName: String,
        isDisabledAll: Bool = false,
        overrides: GestureActionMap = [:]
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
    /// TipTap 首次伴随指落下前锚点需单独停留的最小时长（默认 0.08s，防双指右键误触）
    public var tipTapAnchorMinHold: Double
    /// TipTap 伴随指落下到抬起的最大允许耗时（默认 0.25s）
    public var tipTapMaxDuration: Double
    /// TipTap 伴随指轻触期间锚点允许的最大归一化偏移（默认 0.045）
    public var tipTapMaxAnchorShift: Double
    /// TipTap 伴随指与锚点在 X 轴的最小水平距离（默认 0.03）
    public var tipTapMinHorizontalGap: Double
    /// TipTap 伴随指轻触允许的最大归一化位移（默认 0.055，比四指平触更宽容斜向敲击）
    public var tipTapMaxTapperDisplacement: Double
    /// TipTap 伴随指与锚点在 Y 轴的最大允许高度差（默认 0.18，确保两指大致同高左右并排）
    public var tipTapMaxVerticalOffset: Double
    /// TipTap 锚点最小 Y 坐标（默认 0.15，排除底边轻搭的大拇指）
    public var tipTapAnchorMinY: Double
    /// TipTap 单指停稳计时的位移阈值（默认 0.02，超过此位移视为滑动光标需重新计时）
    public var tipTapAnchorSettleDrift: Double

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
        mergeMinConvergenceRatio: 0.45,
        tipTapAnchorMinHold: 0.08,
        tipTapMaxDuration: 0.25,
        tipTapMaxAnchorShift: 0.045,
        tipTapMinHorizontalGap: 0.03,
        tipTapMaxTapperDisplacement: 0.055,
        tipTapMaxVerticalOffset: 0.18,
        tipTapAnchorMinY: 0.15,
        tipTapAnchorSettleDrift: 0.02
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
        mergeMinConvergenceRatio: Double = 0.45,
        tipTapAnchorMinHold: Double = 0.08,
        tipTapMaxDuration: Double = 0.25,
        tipTapMaxAnchorShift: Double = 0.045,
        tipTapMinHorizontalGap: Double = 0.03,
        tipTapMaxTapperDisplacement: Double = 0.055,
        tipTapMaxVerticalOffset: Double = 0.18,
        tipTapAnchorMinY: Double = 0.15,
        tipTapAnchorSettleDrift: Double = 0.02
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
        self.tipTapAnchorMinHold = tipTapAnchorMinHold
        self.tipTapMaxDuration = tipTapMaxDuration
        self.tipTapMaxAnchorShift = tipTapMaxAnchorShift
        self.tipTapMinHorizontalGap = tipTapMinHorizontalGap
        self.tipTapMaxTapperDisplacement = tipTapMaxTapperDisplacement
        self.tipTapMaxVerticalOffset = tipTapMaxVerticalOffset
        self.tipTapAnchorMinY = tipTapAnchorMinY
        self.tipTapAnchorSettleDrift = tipTapAnchorSettleDrift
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
        self.tipTapAnchorMinHold = try container.decodeIfPresent(Double.self, forKey: .tipTapAnchorMinHold) ?? defaults.tipTapAnchorMinHold
        self.tipTapMaxDuration = try container.decodeIfPresent(Double.self, forKey: .tipTapMaxDuration) ?? defaults.tipTapMaxDuration
        self.tipTapMaxAnchorShift = try container.decodeIfPresent(Double.self, forKey: .tipTapMaxAnchorShift) ?? defaults.tipTapMaxAnchorShift
        self.tipTapMinHorizontalGap = try container.decodeIfPresent(Double.self, forKey: .tipTapMinHorizontalGap) ?? defaults.tipTapMinHorizontalGap
        self.tipTapMaxTapperDisplacement = try container.decodeIfPresent(Double.self, forKey: .tipTapMaxTapperDisplacement) ?? defaults.tipTapMaxTapperDisplacement
        self.tipTapMaxVerticalOffset = try container.decodeIfPresent(Double.self, forKey: .tipTapMaxVerticalOffset) ?? defaults.tipTapMaxVerticalOffset
        self.tipTapAnchorMinY = try container.decodeIfPresent(Double.self, forKey: .tipTapAnchorMinY) ?? defaults.tipTapAnchorMinY
        self.tipTapAnchorSettleDrift = try container.decodeIfPresent(Double.self, forKey: .tipTapAnchorSettleDrift) ?? defaults.tipTapAnchorSettleDrift
    }
}

/// 全局用户配置（可持久化至 UserDefaults）
public struct MotiTouchConfig: Sendable, Codable, Equatable {
    public var isEnabled: Bool
    public var actions: GestureActionMap
    public var thresholds: GestureThresholds
    public var appRules: [AppGestureRule]
    /// 是否在触发有效手势时显示轻触视觉 HUD（默认开启）
    public var isVisualHUDEnabled: Bool
    /// 多屏防误杀：派发手势前自动聚焦鼠标指针所在窗口（默认开启）
    public var focusHoveredWindowBeforeAction: Bool

    private enum CodingKeys: String, CodingKey {
        case isEnabled, actions, thresholds, appRules, isVisualHUDEnabled, focusHoveredWindowBeforeAction
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decode(Bool.self, forKey: .isEnabled)
        actions = try container.decodeGestureActionMap(forKey: .actions)
        thresholds = try container.decode(GestureThresholds.self, forKey: .thresholds)
        appRules = try container.decode([AppGestureRule].self, forKey: .appRules)
        isVisualHUDEnabled = try container.decodeIfPresent(Bool.self, forKey: .isVisualHUDEnabled) ?? true
        focusHoveredWindowBeforeAction = try container.decodeIfPresent(Bool.self, forKey: .focusHoveredWindowBeforeAction) ?? true
    }

    public static let `default` = MotiTouchConfig(
        isEnabled: true,
        actions: [
            .threeFingerMerge: .keyCombo(.closeTab),
            .tipTapLeft: .keyCombo(.navigateBack),
            .tipTapRight: .keyCombo(.navigateForward),
            .fourFingerTap: .none,
            .fourFingerDoubleTap: .none,
            .fourFingerClick: .none,
            .fiveFingerClick: .terminateApp
        ],
        thresholds: .default,
        appRules: [],
        isVisualHUDEnabled: true,
        focusHoveredWindowBeforeAction: true
    )

    public init(
        isEnabled: Bool,
        actions: GestureActionMap,
        thresholds: GestureThresholds,
        appRules: [AppGestureRule],
        isVisualHUDEnabled: Bool = true,
        focusHoveredWindowBeforeAction: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.actions = actions
        self.thresholds = thresholds
        self.appRules = appRules
        self.isVisualHUDEnabled = isVisualHUDEnabled
        self.focusHoveredWindowBeforeAction = focusHoveredWindowBeforeAction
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
