import AppKit
import SwiftUI

struct SettingsView: View {
    @Bindable var appState: AppState
    @State private var monitorStore: TouchMonitorStore

    init(appState: AppState) {
        self.appState = appState
        self._monitorStore = State(initialValue: TouchMonitorStore(deviceManager: appState.deviceManager))
    }

    var body: some View {
        NavigationSplitView {
            List(SettingsTab.allCases, selection: $appState.selectedSettingsTab) { tab in
                Label(tab.rawValue, systemImage: tab.iconName)
                    .tag(tab)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 230)
            .accessibilityIdentifier(MotiAccessibilityID.settingsSidebar)
        } detail: {
            Group {
                switch appState.selectedSettingsTab {
                case .gestures:
                    GesturesTabView(appState: appState)
                case .thresholds:
                    ThresholdsTabView(appState: appState)
                case .appRules:
                    AppRulesTabView(appState: appState)
                case .radar:
                    TouchRadarTabView(monitorStore: monitorStore, appState: appState)
                case .system:
                    SystemSetupTabView(appState: appState)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear {
            appState.refreshSystemStatus()
        }
    }
}

// MARK: - 1. 手势映射

private struct GesturesTabView: View {
    @Bindable var appState: AppState

    var body: some View {
        Form {
            Section {
                Toggle("启用全局手势引擎", isOn: $appState.config.isEnabled)
                Toggle("触发手势时显示轻触视觉 HUD", isOn: $appState.config.isVisualHUDEnabled)
                    .accessibilityIdentifier(MotiAccessibilityID.visualHUDToggle)
                Toggle("多屏防误杀：手势自动聚焦鼠标所在窗口", isOn: $appState.config.focusHoveredWindowBeforeAction)
                LabeledContent("最近触发") {
                    Text(appState.lastTriggeredDescription)
                        .foregroundStyle(.secondary)
                }
            }

            Section("手势动作配置") {
                ForEach(GestureKind.allCases) { kind in
                    GestureActionRow(
                        kind: kind,
                        action: Binding(
                            get: { appState.config.actions[kind] ?? .none },
                            set: { appState.config.actions[kind] = $0 }
                        )
                    )
                }
            }

            Section {
                HStack {
                    Spacer()
                    Button("恢复默认映射") {
                        appState.resetDefaults()
                    }
                    .accessibilityIdentifier(MotiAccessibilityID.resetDefaultsButton)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private enum GestureActionPreset: String, CaseIterable, Identifiable, Hashable {
    case none = "无动作（不拦截）"
    case middleClick = "鼠标中键点击"
    case closeTab = "关闭标签页 (⌘W)"
    case reopenTab = "恢复关闭标签页 (⇧⌘T)"
    case refreshPage = "刷新页面 (⌘R)"
    case prevTab = "上一标签页 (⇧⌘[)"
    case nextTab = "下一标签页 (⇧⌘])"
    case navigateBack = "后退 / 上一层 (⌘[)"
    case navigateForward = "前进 / 下一层 (⌘])"
    case toggleFullScreen = "进入 / 退出全屏"
    case terminateApp = "直接退出应用（非 ⌘Q）"
    case quitApp = "退出应用 (⌘Q)"

    var id: String { rawValue }

    var action: GestureAction {
        switch self {
        case .none: return .none
        case .middleClick: return .middleClick
        case .closeTab: return .keyCombo(.closeTab)
        case .reopenTab: return .keyCombo(.reopenTab)
        case .refreshPage: return .keyCombo(.refreshPage)
        case .prevTab: return .keyCombo(.prevTab)
        case .nextTab: return .keyCombo(.nextTab)
        case .navigateBack: return .keyCombo(.navigateBack)
        case .navigateForward: return .keyCombo(.navigateForward)
        case .toggleFullScreen: return .toggleFullScreen
        case .terminateApp: return .terminateApp
        case .quitApp: return .keyCombo(.quitApp)
        }
    }

    static func from(_ action: GestureAction) -> GestureActionPreset {
        switch action {
        case .none: return .none
        case .middleClick: return .middleClick
        case .toggleFullScreen: return .toggleFullScreen
        case .terminateApp: return .terminateApp
        case .keyCombo(let combo):
            return GestureActionPreset.allCases.first(where: { $0.action == .keyCombo(combo) }) ?? .closeTab
        }
    }
}

private struct GestureActionRow: View {
    let kind: GestureKind
    @Binding var action: GestureAction

    var body: some View {
        LabeledContent {
            Picker("", selection: Binding(
                get: { GestureActionPreset.from(action) },
                set: { action = $0.action }
            )) {
                ForEach(GestureActionPreset.allCases) { preset in
                    Text(preset.rawValue).tag(preset)
                }
            }
            .labelsHidden()
            .frame(width: 220)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title)
                Text(kind.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - 2. 灵敏度与防误触

private struct ThresholdsTabView: View {
    @Bindable var appState: AppState

    var body: some View {
        Form {
            Section("轻触（Tap）判定") {
                ThresholdSliderRow(
                    title: "最大轻触耗时",
                    valueText: "\(Int(appState.config.thresholds.tapMaxDuration * 1000)) ms",
                    value: $appState.config.thresholds.tapMaxDuration,
                    range: 0.10...0.35,
                    step: 0.01
                )
                ThresholdSliderRow(
                    title: "最大允许指尖位移",
                    valueText: String(format: "%.3f", appState.config.thresholds.tapMaxDisplacement),
                    value: $appState.config.thresholds.tapMaxDisplacement,
                    range: 0.01...0.08,
                    step: 0.005
                )
            }

            Section("三指合并（平行合拢）") {
                ThresholdSliderRow(
                    title: "触发收缩比 (R_cur / R_start)",
                    valueText: String(format: "%.2f", appState.config.thresholds.mergeRatioThreshold),
                    value: $appState.config.thresholds.mergeRatioThreshold,
                    range: 0.35...0.75,
                    step: 0.02
                )
                ThresholdSliderRow(
                    title: "最小起始扩散半径",
                    valueText: String(format: "%.3f", appState.config.thresholds.mergeMinStartRadius),
                    value: $appState.config.thresholds.mergeMinStartRadius,
                    range: 0.02...0.10,
                    step: 0.005
                )
            }

            Section("单指锚定左右轻触（TipTap）") {
                ThresholdSliderRow(
                    title: "锚点最小停留时长",
                    valueText: "\(Int(appState.config.thresholds.tipTapAnchorMinHold * 1000)) ms",
                    value: $appState.config.thresholds.tipTapAnchorMinHold,
                    range: 0.04...0.25,
                    step: 0.01
                )
                ThresholdSliderRow(
                    title: "伴随指最大轻触耗时",
                    valueText: "\(Int(appState.config.thresholds.tipTapMaxDuration * 1000)) ms",
                    value: $appState.config.thresholds.tipTapMaxDuration,
                    range: 0.12...0.40,
                    step: 0.01
                )
            }

            Section("三指拖拽兼容保护（防三指拖拽窗口/划选误触合并）") {
                Toggle("开启三指拖拽互斥保护", isOn: $appState.config.thresholds.enableThreeFingerDragProtection)
                ThresholdSliderRow(
                    title: "拖拽锁定平移阈值",
                    valueText: String(format: "%.3f", appState.config.thresholds.dragLockCentroidThreshold),
                    value: $appState.config.thresholds.dragLockCentroidThreshold,
                    range: 0.02...0.08,
                    step: 0.005
                )
                ThresholdSliderRow(
                    title: "拖拽指距保持比下限",
                    valueText: String(format: "%.2f", appState.config.thresholds.dragLockMinRadiusRatio),
                    value: $appState.config.thresholds.dragLockMinRadiusRatio,
                    range: 0.70...0.95,
                    step: 0.02
                )
            }

            Section("边缘手掌与拇指防误触") {
                ThresholdSliderRow(
                    title: "左右边缘过滤区",
                    valueText: String(format: "%.2f", appState.config.thresholds.palmEdgeMarginX),
                    value: $appState.config.thresholds.palmEdgeMarginX,
                    range: 0.00...0.12,
                    step: 0.01
                )
                ThresholdSliderRow(
                    title: "底部边缘过滤区",
                    valueText: String(format: "%.2f", appState.config.thresholds.palmEdgeMarginY),
                    value: $appState.config.thresholds.palmEdgeMarginY,
                    range: 0.00...0.15,
                    step: 0.01
                )
                ThresholdSliderRow(
                    title: "边缘大面积阈值 (size)",
                    valueText: String(format: "%.1f", appState.config.thresholds.palmMaxEdgeSize),
                    value: $appState.config.thresholds.palmMaxEdgeSize,
                    range: 1.0...5.0,
                    step: 0.2
                )
            }
        }
        .formStyle(.grouped)
    }
}

private struct ThresholdSliderRow: View {
    let title: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double

    var body: some View {
        LabeledContent {
            HStack(spacing: 12) {
                Slider(value: $value, in: range, step: step)
                    .frame(width: 220)
                Text(valueText)
                    .monospacedDigit()
                    .frame(width: 64, alignment: .trailing)
            }
        } label: {
            Text(title)
        }
    }
}

// MARK: - 3. 按应用规则

private struct AppRulesTabView: View {
    @Bindable var appState: AppState
    @State private var newBundleID: String = ""
    @State private var newAppName: String = ""
    @State private var expandedRuleIDs: Set<UUID> = []

    private static let commonPresets: [(name: String, bundleID: String)] = [
        ("Safari", "com.apple.Safari"),
        ("访达 (Finder)", "com.apple.finder"),
        ("Google Chrome", "com.google.Chrome"),
        ("VS Code", "com.microsoft.VSCode")
    ]

    var body: some View {
        Form {
            Section("新增应用规则（优先级高于全局映射，可单独覆盖或整应用禁用）") {
                TextField("Bundle ID（例如 com.microsoft.VSCode）", text: $newBundleID)
                TextField("应用显示名（可选）", text: $newAppName)
                HStack {
                    Menu("从常用预设添加") {
                        ForEach(Self.commonPresets, id: \.bundleID) { preset in
                            Button("\(preset.name) (\(preset.bundleID))") {
                                addAndExpand(bundleID: preset.bundleID, appName: preset.name)
                            }
                            .disabled(appState.config.appRules.contains(where: { $0.bundleIdentifier == preset.bundleID }))
                        }
                    }
                    .fixedSize()

                    Spacer()

                    Button("添加规则") {
                        addAndExpand(bundleID: newBundleID, appName: newAppName)
                        newBundleID = ""
                        newAppName = ""
                    }
                    .disabled(newBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            Section("已配置应用 (\(appState.config.appRules.count))") {
                if appState.config.appRules.isEmpty {
                    Text("尚未配置任何应用专属规则，所有应用统一使用全局手势配置。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(appState.config.appRules) { rule in
                        AppRuleCardView(
                            appState: appState,
                            rule: rule,
                            isExpanded: Binding(
                                get: { expandedRuleIDs.contains(rule.id) },
                                set: { isExpanded in
                                    if isExpanded {
                                        expandedRuleIDs.insert(rule.id)
                                    } else {
                                        expandedRuleIDs.remove(rule.id)
                                    }
                                }
                            )
                        )
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if expandedRuleIDs.isEmpty, let first = appState.config.appRules.first {
                expandedRuleIDs.insert(first.id)
            }
        }
    }

    private func addAndExpand(bundleID: String, appName: String) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        appState.addAppRule(bundleIdentifier: trimmed, appName: appName)
        if let created = appState.config.appRules.first(where: { $0.bundleIdentifier == trimmed }) {
            expandedRuleIDs.insert(created.id)
        }
    }
}

private struct AppRuleCardView: View {
    @Bindable var appState: AppState
    let rule: AppGestureRule
    @Binding var isExpanded: Bool

    private var statusText: String {
        if rule.isDisabledAll {
            return "已禁用全部手势"
        }
        let overrideCount = rule.overrides.count
        return overrideCount > 0 ? "已单独覆盖 \(overrideCount) 项" : "跟随全局配置"
    }

    private var statusColor: Color {
        if rule.isDisabledAll {
            return .red
        }
        return rule.overrides.isEmpty ? .secondary : .accentColor
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            if rule.isDisabledAll {
                Text("已开启「全部禁用」，在 \(rule.appName) 处于前台时将忽略所有 MotiTouch 手势。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(GestureKind.allCases) { kind in
                        let globalAction = appState.config.actions[kind] ?? .none
                        let overrideAction = rule.overrides[kind]

                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(kind.title)
                                    .font(.callout)
                                Text(overrideAction == nil ? "当前跟随全局：\(globalAction.displayName)" : "已单独覆盖（优先于全局）")
                                    .font(.caption2)
                                    .foregroundStyle(overrideAction == nil ? Color.secondary : Color.accentColor)
                            }
                            Spacer()
                            Picker("", selection: Binding<GestureActionPreset?>(
                                get: { overrideAction.map { GestureActionPreset.from($0) } },
                                set: { newPreset in
                                    appState.setAppRuleOverride(id: rule.id, gesture: kind, action: newPreset?.action)
                                }
                            )) {
                                Text("跟随全局 (\(globalAction.displayName))")
                                    .tag(GestureActionPreset?.none)
                                Divider()
                                ForEach(GestureActionPreset.allCases) { preset in
                                    Text(preset.rawValue)
                                        .tag(Optional(preset))
                                }
                            }
                            .labelsHidden()
                            .frame(width: 220)
                        }
                    }
                }
                .padding(.top, 6)
            }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(rule.appName)
                            .fontWeight(.medium)
                        Text(statusText)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(statusColor.opacity(0.12), in: Capsule())
                            .foregroundStyle(statusColor)
                    }
                    Text(rule.bundleIdentifier)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 6) {
                    Text("全部禁用")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("", isOn: Binding(
                        get: {
                            appState.config.appRules.first(where: { $0.id == rule.id })?.isDisabledAll ?? false
                        },
                        set: { newValue in
                            appState.setAppRuleDisabledAll(id: rule.id, isDisabledAll: newValue)
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                Button(role: .destructive) {
                    appState.removeAppRule(id: rule.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
            }
        }
    }
}

// MARK: - 4. 按需限频触控雷达

private struct TouchRadarTabView: View {
    var monitorStore: TouchMonitorStore
    @Bindable var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("实时多指触控雷达（仅在当前页可见时以 ≤30fps 采样）")
                        .font(.headline)
                    Text("当前活跃触点数：\(monitorStore.snapshot.activeCount) · 最近触发：\(appState.lastTriggeredDescription)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("点击判定：\(appState.lastClickDecisionDebug)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Label("演练模式：在本窗口内测试手势已屏蔽真实快捷键与点击注入，仅打印模拟动作，不会关闭本窗口", systemImage: "shield.lefthalf.filled")
                        .font(.caption)
                        .foregroundStyle(.blue)
                        .padding(.top, 2)
                }
                Spacer()
            }

            GeometryReader { proxy in
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(.quaternary.opacity(0.4))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .strokeBorder(.separator, lineWidth: 1)
                        )

                    // 边缘防误触示意线
                    let marginX = proxy.size.width * appState.config.thresholds.palmEdgeMarginX
                    let marginY = proxy.size.height * appState.config.thresholds.palmEdgeMarginY
                    Path { path in
                        path.move(to: CGPoint(x: marginX, y: 0))
                        path.addLine(to: CGPoint(x: marginX, y: proxy.size.height))
                        path.move(to: CGPoint(x: proxy.size.width - marginX, y: 0))
                        path.addLine(to: CGPoint(x: proxy.size.width - marginX, y: proxy.size.height))
                        path.move(to: CGPoint(x: 0, y: proxy.size.height - marginY))
                        path.addLine(to: CGPoint(x: proxy.size.width, y: proxy.size.height - marginY))
                    }
                    .stroke(.orange.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

                    ForEach(monitorStore.snapshot.activePoints) { point in
                        let px = point.x * proxy.size.width
                        // MultitouchSupport 坐标系 y=0 在底部，转换为 SwiftUI 视图坐标
                        let py = (1.0 - point.y) * proxy.size.height
                        let radius = max(18.0, min(46.0, point.size * 14.0))

                        Circle()
                            .fill(.tint.opacity(0.28))
                            .overlay(Circle().stroke(.tint, lineWidth: 2))
                            .frame(width: radius, height: radius)
                            .overlay(
                                Text("#\(point.id)")
                                    .font(.caption2.monospacedDigit())
                            )
                            .position(x: px, y: py)
                    }
                }
                .accessibilityIdentifier(MotiAccessibilityID.radarCanvas)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("运行与演练排查日志（最近 100 条 · 持久化至本地）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("定位日志文件") {
                        appState.revealDiagnosticLogFile()
                    }
                    .controlSize(.small)
                    .help(appState.diagnosticLogFilePath)
                    Button("清空日志") {
                        appState.clearClickDecisionLogs()
                    }
                    .controlSize(.small)
                    Button("复制诊断日志") {
                        let text = appState.clickDecisionLogs.joined(separator: "\n")
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text.isEmpty ? appState.lastClickDecisionDebug : text, forType: .string)
                    }
                    .controlSize(.small)
                }

                GroupBox {
                    if appState.clickDecisionLogs.isEmpty {
                        Text("暂无运行或演练记录；无论在当前窗口测试，还是切到其他应用实际触发手势，均会记录到此处及 \(appState.diagnosticLogFilePath)。")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(Array(appState.clickDecisionLogs.enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(line.contains("[模拟执行]") ? Color.accentColor : Color.secondary)
                                        .textSelection(.enabled)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 130)
                    }
                }
            }
        }
        .padding(20)
        .onAppear {
            monitorStore.startMonitoring()
        }
        .onDisappear {
            monitorStore.stopMonitoring()
        }
    }
}

// MARK: - 5. 权限、自启与系统防冲突向导

private struct SystemSetupTabView: View {
    @Bindable var appState: AppState

    var body: some View {
        Form {
            if !appState.isAccessibilityTrusted {
                Section("首次授权引导（只需手动勾选一次）") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("受 macOS 系统安全机制限制，任何应用均无法在安装时静默获得全局事件拦截权限。")
                            .font(.callout)
                        Text("只需按以下步骤勾选一次即可启用；如后续版本升级后权限失效，取消勾选并重新开启即可：")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("1. 点击右侧「一键引导授权」打开系统设置 → 隐私与安全性 → 辅助功能；\n2. 打开 MotiTouch 开关，本窗口会自动感知并立即激活，无需重启。")
                            .font(.callout)
                        HStack {
                            Spacer()
                            Button("一键引导授权") {
                                appState.requestAccessibilityOnboarding()
                            }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier(MotiAccessibilityID.onboardingGrantButton)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Section("运行状态") {
                LabeledContent("代码签名身份") {
                    switch appState.codeSigningStatus {
                    case .signed(let identity):
                        Text("固定证书（\(identity)）· 升级永久保留授权")
                            .foregroundStyle(.green)
                    case .adHoc:
                        Text("开源自签名（Ad-Hoc）· 升级版本后如权限失效请重新勾选")
                            .foregroundStyle(.secondary)
                    case .unknown:
                        Text("未知")
                            .foregroundStyle(.secondary)
                    }
                }
                LabeledContent("MultitouchSupport 私有框架") {
                    Text(appState.isFrameworkAvailable ? "已加载" : "不可用")
                        .foregroundStyle(appState.isFrameworkAvailable ? .green : .red)
                }
                LabeledContent("已绑定触控板设备") {
                    Text("\(appState.connectedDeviceCount) 台")
                }
                LabeledContent("四指物理点按拦截 (CGEventTap)") {
                    Text(appState.isEventTapRunning ? "运行中" : "未启动（需辅助功能权限）")
                        .foregroundStyle(appState.isEventTapRunning ? .green : .orange)
                }
            }

            Section("系统权限检查") {
                LabeledContent("辅助功能（拦截四指点按与系统全屏）") {
                    HStack {
                        Text(appState.isAccessibilityTrusted ? "已授权" : "未授权")
                            .foregroundStyle(appState.isAccessibilityTrusted ? .green : .red)
                        Button("请求 / 打开设置") {
                            appState.requestAccessibilityOnboarding()
                        }
                    }
                }
                HStack {
                    Button("重启应用") {
                        appState.relaunchApp()
                    }
                    Spacer()
                    Button("重新检查权限与启动拦截") {
                        appState.refreshSystemStatus()
                    }
                }
            }

            Section("系统防冲突必改设置") {
                Text("打开「系统设置 → 触控板 → 更多手势」，如习惯靠近拇指的三指合并，建议关闭「启动台（拇指与三指捏合）」。")
                    .font(.callout)
                HStack {
                    Spacer()
                    Button("打开触控板系统设置") {
                        PermissionManager.openTrackpadSettings()
                    }
                }
            }

            Section("常规") {
                Toggle("登录时自动启动 MotiTouch", isOn: Binding(
                    get: { appState.isLaunchAtLoginEnabled },
                    set: { appState.setLaunchAtLogin($0) }
                ))
            }
        }
        .formStyle(.grouped)
    }
}
