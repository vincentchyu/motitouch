import XCTest

final class GestureModelsTests: XCTestCase {
    func testGestureKindMetadataCoverage() {
        let ids = Set(GestureKind.allCases.map(\.id))
        XCTAssertEqual(ids.count, 7)
        for kind in GestureKind.allCases {
            XCTAssertFalse(kind.title.isEmpty)
            XCTAssertFalse(kind.subtitle.isEmpty)
        }
        XCTAssertEqual(GestureKind.fourFingerTap.doubleTapCounterpart, .fourFingerDoubleTap)
        XCTAssertNil(GestureKind.tipTapLeft.doubleTapCounterpart)
        XCTAssertNil(GestureKind.tipTapRight.doubleTapCounterpart)
        XCTAssertNil(GestureKind.fiveFingerClick.doubleTapCounterpart)

        let defaults = MotiTouchConfig.default
        XCTAssertTrue(defaults.isVisualHUDEnabled)
        XCTAssertTrue(defaults.focusHoveredWindowBeforeAction)
        XCTAssertEqual(defaults.actions[.tipTapLeft], .keyCombo(.navigateBack))
        XCTAssertEqual(defaults.actions[.tipTapRight], .keyCombo(.navigateForward))
        XCTAssertEqual(defaults.actions[.fiveFingerClick], .terminateApp)
    }

    func testDoubleTapGesturesAreDisabledByDefaultAndCanBeMapped() {
        var config = MotiTouchConfig.default
        XCTAssertEqual(config.actions[.fourFingerDoubleTap], GestureAction.none)

        config.actions[.fourFingerDoubleTap] = .middleClick
        XCTAssertEqual(config.resolvedAction(for: .fourFingerDoubleTap, frontmostBundleID: nil), .middleClick)
    }

    func testLegacyConfigWithRemovedThreeFingerGesturesStillDecodes() throws {
        // 旧版本持久化的配置含已删除的三指轻触/双击/点按键，升级后必须忽略这些键而非整份配置作废
        var legacy = MotiTouchConfig.default
        legacy.actions[.fourFingerClick] = .keyCombo(.refreshPage)
        var json = try XCTUnwrap(String(data: JSONEncoder().encode(legacy), encoding: .utf8))
        let legacyEntries = """
        "threeFingerTap",{"middleClick":{}},"threeFingerDoubleTap",{"none":{}},"threeFingerClick",{"middleClick":{}},
        """
        let actionsMarker = "\"actions\":["
        let range = try XCTUnwrap(json.range(of: actionsMarker))
        json.insert(contentsOf: legacyEntries, at: range.upperBound)

        let decoded = try JSONDecoder().decode(MotiTouchConfig.self, from: Data(json.utf8))
        XCTAssertEqual(decoded, legacy)
        XCTAssertEqual(decoded.resolvedAction(for: .fourFingerClick, frontmostBundleID: nil), .keyCombo(.refreshPage))

        // 验证缺少 isVisualHUDEnabled / focusHoveredWindowBeforeAction 字段的旧版配置 JSON 解码后默认开启
        let strippedJSON = json
            .replacingOccurrences(of: ",\"isVisualHUDEnabled\":true", with: "")
            .replacingOccurrences(of: "\"isVisualHUDEnabled\":true,", with: "")
            .replacingOccurrences(of: ",\"focusHoveredWindowBeforeAction\":true", with: "")
            .replacingOccurrences(of: "\"focusHoveredWindowBeforeAction\":true,", with: "")
        let legacyWithoutNewFlags = try JSONDecoder().decode(MotiTouchConfig.self, from: Data(strippedJSON.utf8))
        XCTAssertTrue(legacyWithoutNewFlags.isVisualHUDEnabled)
        XCTAssertTrue(legacyWithoutNewFlags.focusHoveredWindowBeforeAction)
    }

    func testLegacyFullScreenKeyComboNormalizedAndAppRuleIgnoresRemovedGestures() throws {
        var base = MotiTouchConfig.default
        base.actions[.threeFingerMerge] = .keyCombo(.toggleFullScreen)
        base.appRules = [
            AppGestureRule(
                bundleIdentifier: "com.example.app",
                appName: "Example",
                isDisabledAll: false,
                overrides: [.fourFingerClick: .keyCombo(.toggleFullScreen)]
            )
        ]

        var json = try XCTUnwrap(String(data: JSONEncoder().encode(base), encoding: .utf8))
        let legacyRuleEntries = """
        "threeFingerTap",{"middleClick":{}},"threeFingerClick",{"none":{}},
        """
        let overridesMarker = "\"overrides\":["
        let range = try XCTUnwrap(json.range(of: overridesMarker))
        json.insert(contentsOf: legacyRuleEntries, at: range.upperBound)

        let decoded = try JSONDecoder().decode(MotiTouchConfig.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.actions[.threeFingerMerge], .toggleFullScreen)
        XCTAssertEqual(decoded.resolvedAction(for: .fourFingerClick, frontmostBundleID: "com.example.app"), .toggleFullScreen)
        XCTAssertEqual(decoded.appRules.first?.overrides.count, 1)
    }

    func testKeyModifiersAndAllKeyComboPresets() {
        XCTAssertEqual(KeyModifiers().symbolString, "")
        XCTAssertEqual(KeyModifiers.control.symbolString, "⌃")
        XCTAssertEqual(KeyModifiers.option.symbolString, "⌥")
        XCTAssertEqual(KeyModifiers.shift.symbolString, "⇧")
        XCTAssertEqual(KeyModifiers.command.symbolString, "⌘")
        XCTAssertEqual(KeyModifiers([.control, .option, .shift, .command]).symbolString, "⌃⌥⇧⌘")

        XCTAssertEqual(KeyCombo.closeTab.displayString, "⌘W")
        XCTAssertEqual(KeyCombo.reopenTab.displayString, "⇧⌘T")
        XCTAssertEqual(KeyCombo.quitApp.displayString, "⌘Q")
        XCTAssertEqual(KeyCombo.refreshPage.displayString, "⌘R")
        XCTAssertEqual(KeyCombo.prevTab.displayString, "⇧⌘[")
        XCTAssertEqual(KeyCombo.nextTab.displayString, "⇧⌘]")
        XCTAssertEqual(KeyCombo.navigateBack.displayString, "⌘[")
        XCTAssertEqual(KeyCombo.navigateForward.displayString, "⌘]")
        XCTAssertEqual(KeyCombo.toggleFullScreen.displayString, "⌃⌘F")
    }

    func testGestureActionDisplayAndActiveState() {
        XCTAssertFalse(GestureAction.none.isActive)
        XCTAssertEqual(GestureAction.none.displayName, "无动作（不拦截）")

        XCTAssertTrue(GestureAction.middleClick.isActive)
        XCTAssertEqual(GestureAction.middleClick.displayName, "鼠标中键点击")

        let systemFullScreen = GestureAction.toggleFullScreen
        XCTAssertTrue(systemFullScreen.isActive)
        XCTAssertEqual(systemFullScreen.displayName, "进入 / 退出全屏")

        let terminateApp = GestureAction.terminateApp
        XCTAssertTrue(terminateApp.isActive)
        XCTAssertEqual(terminateApp.displayName, "直接退出应用")

        let fullScreen = GestureAction.keyCombo(.toggleFullScreen)
        XCTAssertTrue(fullScreen.isActive)
        XCTAssertEqual(fullScreen.displayName, "快捷键 ⌃⌘F")
    }

    func testTerminateAppRoundTripAndUnknownActionFallback() throws {
        let encoded = try JSONEncoder().encode(GestureAction.terminateApp)
        let decoded = try JSONDecoder().decode(GestureAction.self, from: encoded)
        XCTAssertEqual(decoded, .terminateApp)

        // 模拟已移除旧动作（例如 openLaunchpad）的 JSON，解码时必须安全回退为 .none
        let unknownJSON = Data("{\"openLaunchpad\":{}}".utf8)
        let fallback = try JSONDecoder().decode(GestureAction.self, from: unknownJSON)
        XCTAssertEqual(fallback, .none)
    }

    func testLegacyThresholdsJSONDecodesWithDefaults() throws {
        // 模拟早期版本仅包含 7 个基础字段的 UserDefaults JSON
        let legacyJSON = """
        {
          "tapMaxDuration": 0.22,
          "tapMaxDisplacement": 0.04,
          "mergeRatioThreshold": 0.60,
          "mergeMinStartRadius": 0.05,
          "palmEdgeMarginX": 0.06,
          "palmEdgeMarginY": 0.07,
          "palmMaxEdgeSize": 2.5
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(GestureThresholds.self, from: legacyJSON)
        XCTAssertEqual(decoded.tapMaxDuration, 0.22, accuracy: 0.0001)
        XCTAssertEqual(decoded.tapMaxDisplacement, 0.04, accuracy: 0.0001)
        XCTAssertEqual(decoded.mergeRatioThreshold, 0.60, accuracy: 0.0001)
        XCTAssertEqual(decoded.mergeMinStartRadius, 0.05, accuracy: 0.0001)
        XCTAssertEqual(decoded.palmEdgeMarginX, 0.06, accuracy: 0.0001)
        XCTAssertEqual(decoded.palmEdgeMarginY, 0.07, accuracy: 0.0001)
        XCTAssertEqual(decoded.palmMaxEdgeSize, 2.5, accuracy: 0.0001)

        // 新字段安全回落默认值
        XCTAssertTrue(decoded.enableThreeFingerDragProtection)
        XCTAssertEqual(decoded.dragLockCentroidThreshold, 0.04, accuracy: 0.0001)
        XCTAssertEqual(decoded.dragLockMinRadiusRatio, 0.82, accuracy: 0.0001)
        XCTAssertEqual(decoded.mergeMinConvergenceRatio, 0.45, accuracy: 0.0001)
        XCTAssertEqual(decoded.tipTapAnchorMinHold, 0.08, accuracy: 0.0001)
        XCTAssertEqual(decoded.tipTapMaxDuration, 0.25, accuracy: 0.0001)
        XCTAssertEqual(decoded.tipTapMaxAnchorShift, 0.045, accuracy: 0.0001)
        XCTAssertEqual(decoded.tipTapMinHorizontalGap, 0.03, accuracy: 0.0001)
        XCTAssertEqual(decoded.tipTapMaxTapperDisplacement, 0.055, accuracy: 0.0001)
        XCTAssertEqual(decoded.tipTapMaxVerticalOffset, 0.18, accuracy: 0.0001)
        XCTAssertEqual(decoded.tipTapAnchorMinY, 0.15, accuracy: 0.0001)
        XCTAssertEqual(decoded.tipTapAnchorSettleDrift, 0.02, accuracy: 0.0001)
    }

    func testConfigRoundTripAndResolvedActionBranches() throws {
        var config = MotiTouchConfig.default
        config.appRules = [
            AppGestureRule(bundleIdentifier: "com.blocked.app", appName: "Blocked", isDisabledAll: true),
            AppGestureRule(
                bundleIdentifier: "com.override.app",
                appName: "Override",
                isDisabledAll: false,
                overrides: [.fourFingerClick: .toggleFullScreen]
            )
        ]

        let encoded = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(MotiTouchConfig.self, from: encoded)
        XCTAssertEqual(decoded, config)

        // frontmostBundleID 为 nil 时回退全局默认
        XCTAssertEqual(decoded.resolvedAction(for: .threeFingerMerge, frontmostBundleID: nil), .keyCombo(.closeTab))
        // 未在 overrides 中指定的四指轻触回落 .none
        XCTAssertEqual(decoded.resolvedAction(for: .fourFingerTap, frontmostBundleID: "com.override.app"), .none)
        // 指定覆盖项生效
        XCTAssertEqual(decoded.resolvedAction(for: .fourFingerClick, frontmostBundleID: "com.override.app"), .toggleFullScreen)
        // 全局关闭时所有手势均返回 .none
        var disabledConfig = decoded
        disabledConfig.isEnabled = false
        XCTAssertEqual(disabledConfig.resolvedAction(for: .threeFingerMerge, frontmostBundleID: "com.override.app"), .none)
    }

    func testTouchModelsActiveSnapshotAndPhases() {
        let inactivePhases: [TouchPhase] = [.notTracking, .starting, .hovering, .breaking, .lingering, .outOfRange]
        for phase in inactivePhases {
            XCTAssertFalse(phase.isActiveContact)
        }
        XCTAssertTrue(TouchPhase.making.isActiveContact)
        XCTAssertTrue(TouchPhase.touching.isActiveContact)

        XCTAssertEqual(ActiveTouchSnapshot.empty.activeCount, 0)

        let points = [
            TouchPoint(id: 1, x: 0.2, y: 0.5, size: 1.0, density: 1.50, phase: .touching),
            TouchPoint(id: 2, x: 0.5, y: 0.5, size: 1.0, density: 1.70, phase: .touching),
            TouchPoint(id: 3, x: 0.8, y: 0.5, size: 1.0, density: 1.60, phase: .making)
        ]
        let snapshot = ActiveTouchSnapshot(timestamp: 1.0, activePoints: points)
        XCTAssertEqual(snapshot.activeCount, 3)
    }

    func testGestureActionEmptyObjectDecodesAsNoneAndAllCasesRoundTrip() throws {
        // 空 JSON 对象解码为 .none，避免异常持久化数据导致整体失败
        let emptyObject = Data("{}".utf8)
        let decodedEmpty = try JSONDecoder().decode(GestureAction.self, from: emptyObject)
        XCTAssertEqual(decodedEmpty, .none)

        // 全量枚举往返编解码一致性
        let allActions: [GestureAction] = [
            .none,
            .middleClick,
            .toggleFullScreen,
            .terminateApp,
            .keyCombo(.closeTab)
        ]
        for action in allActions {
            let encoded = try JSONEncoder().encode(action)
            let decoded = try JSONDecoder().decode(GestureAction.self, from: encoded)
            XCTAssertEqual(decoded, action)
        }

        // fiveFingerClick 在全局、应用覆盖、全禁用规则下的裁决分支
        var config = MotiTouchConfig.default
        config.appRules = [
            AppGestureRule(bundleIdentifier: "com.disabled.five", appName: "DisabledFive", isDisabledAll: true),
            AppGestureRule(
                bundleIdentifier: "com.override.five",
                appName: "OverrideFive",
                isDisabledAll: false,
                overrides: [.fiveFingerClick: .keyCombo(.refreshPage)]
            )
        ]
        XCTAssertEqual(config.resolvedAction(for: .fiveFingerClick, frontmostBundleID: nil), .terminateApp)
        XCTAssertEqual(config.resolvedAction(for: .fiveFingerClick, frontmostBundleID: "com.disabled.five"), .none)
        XCTAssertEqual(config.resolvedAction(for: .fiveFingerClick, frontmostBundleID: "com.override.five"), .keyCombo(.refreshPage))
    }
}
