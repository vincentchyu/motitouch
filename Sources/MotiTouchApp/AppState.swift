import AppKit
import Foundation
import Observation

/// 设置窗口左侧分栏标签页
public enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case gestures = "手势映射"
    case thresholds = "灵敏度与防误触"
    case appRules = "应用规则"
    case radar = "触控雷达"
    case system = "权限与防冲突"

    public var id: String { rawValue }

    public var iconName: String {
        switch self {
        case .gestures: return "hand.tap"
        case .thresholds: return "slider.horizontal.3"
        case .appRules: return "app.badge"
        case .radar: return "dot.radiowaves.left.and.right"
        case .system: return "shield.checkered"
        }
    }
}

/// 全局低频应用状态（配置、权限、自启与设备连接状态）
@MainActor
@Observable
public final class AppState {
    public var config: MotiTouchConfig {
        didSet {
            configStore.save(config)
            deviceManager.applyConfig(config)
            if !config.isVisualHUDEnabled {
                hudController.hideImmediately()
            }
        }
    }

    public var selectedSettingsTab: SettingsTab = .gestures
    public var isAccessibilityTrusted: Bool = false
    public var isLaunchAtLoginEnabled: Bool = false
    public var isFrameworkAvailable: Bool = false
    public var connectedDeviceCount: Int = 0
    public var isEventTapRunning: Bool = false
    public var codeSigningStatus: CodeSigningStatus = .unknown
    public var needsOnboardingPrompt: Bool = false
    public var lastTriggeredDescription: String = "暂无触发记录"
    public var lastClickDecisionDebug: String = "暂无点击判定记录"
    public var clickDecisionLogs: [String] = []
    public var diagnosticLogFilePath: String {
        DiagnosticLogStore.shared.logFileURL.path
    }

    private let configStore: ConfigStore
    private let actionDispatcher: ActionDispatcher
    public let deviceManager: MultitouchDeviceManager
    private let hudController = GestureHUDController()
    private var permissionPollingTask: Task<Void, Never>?

    public init() {
        let store = ConfigStore()
        let loaded = store.load()
        let dispatcher = ActionDispatcher(initialConfig: loaded)
        let manager = MultitouchDeviceManager(actionDispatcher: dispatcher)

        self.configStore = store
        self.config = loaded
        self.actionDispatcher = dispatcher
        self.deviceManager = manager

        manager.applyConfig(loaded)
        self.clickDecisionLogs = DiagnosticLogStore.shared.recentLines()
        DiagnosticLogStore.shared.setLineHandler { [weak self] line in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.appendClickDecisionLog(line)
            }
        }
        DiagnosticLogStore.shared.info(
            "App",
            "启动 path=\(Bundle.main.bundlePath) version=\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")"
        )
        manager.setGestureEventHandler { [weak self] gesture, action, isSimulated in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if isSimulated {
                    self.lastTriggeredDescription = "[模拟演练] \(gesture.title) → \(action.displayName)"
                } else {
                    self.lastTriggeredDescription = "\(gesture.title) → \(action.displayName)"
                }
                if self.config.isVisualHUDEnabled, action.isActive {
                    self.hudController.show(gesture: gesture, action: action, isSimulated: isSimulated)
                }
            }
        }
        manager.setClickDecisionDebugHandler { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let timeText = Self.logTimeFormatter.string(from: Date())
                self.lastClickDecisionDebug = "[\(timeText)] \(message)"
            }
        }
        manager.setDevicesChangedHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshSystemStatus()
            }
        }

        _ = manager.start()
        refreshSystemStatus()

        if !isAccessibilityTrusted {
            selectedSettingsTab = .system
            needsOnboardingPrompt = true
            startPermissionPollingIfNeeded()
        }
    }

    /// 刷新权限、签名持久性、自启状态与硬件连接态
    public func refreshSystemStatus() {
        isAccessibilityTrusted = PermissionManager.isAccessibilityTrusted(prompt: false)
        isLaunchAtLoginEnabled = LaunchAtLoginService.isEnabled
        isFrameworkAvailable = deviceManager.isMultitouchFrameworkAvailable
        connectedDeviceCount = deviceManager.connectedDeviceCount
        codeSigningStatus = PermissionManager.currentCodeSigningStatus()
        isEventTapRunning = deviceManager.isEventTapRunning

        if isAccessibilityTrusted {
            if !isEventTapRunning {
                _ = deviceManager.refreshEventTap()
                isEventTapRunning = deviceManager.isEventTapRunning
            }
            needsOnboardingPrompt = false
            permissionPollingTask?.cancel()
            permissionPollingTask = nil
        }
    }

    private static let logTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    /// 触发辅助功能权限引导
    public func requestAccessibilityOnboarding() {
        _ = PermissionManager.isAccessibilityTrusted(prompt: true)
        PermissionManager.openAccessibilitySettings()
        startPermissionPollingIfNeeded()
    }

    /// 重启 MotiTouch
    public func relaunchApp() {
        let bundleURL = Bundle.main.bundleURL
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: configuration) { _, _ in
            Task { @MainActor in
                NSApp.terminate(nil)
            }
        }
    }

    private func startPermissionPollingIfNeeded() {
        guard permissionPollingTask == nil else { return }
        permissionPollingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { break }
                if PermissionManager.isAccessibilityTrusted(prompt: false) != self.isAccessibilityTrusted {
                    self.refreshSystemStatus()
                }
                if self.isAccessibilityTrusted {
                    break
                }
            }
        }
    }

    /// 切换全局开关
    public func toggleEnabled() {
        config.isEnabled.toggle()
    }

    /// 切换登录自启
    public func setLaunchAtLogin(_ enabled: Bool) {
        if LaunchAtLoginService.setEnabled(enabled) {
            isLaunchAtLoginEnabled = LaunchAtLoginService.isEnabled
        }
    }

    public func clearClickDecisionLogs() {
        DiagnosticLogStore.shared.clearMemoryLogs()
        clickDecisionLogs.removeAll()
        lastClickDecisionDebug = "暂无点击判定记录"
    }

    /// 在 Finder 中定位持久化诊断日志文件
    public func revealDiagnosticLogFile() {
        let url = DiagnosticLogStore.shared.logFileURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(DiagnosticLogStore.shared.logDirectoryURL)
        }
    }

    private func appendClickDecisionLog(_ line: String) {
        clickDecisionLogs.insert(line, at: 0)
        if clickDecisionLogs.count > 100 {
            clickDecisionLogs.removeLast(clickDecisionLogs.count - 100)
        }
    }

    /// 恢复默认配置
    public func resetDefaults() {
        config = .default
    }

    /// 添加一条按应用覆盖规则
    public func addAppRule(bundleIdentifier: String, appName: String) {
        let trimmed = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !config.appRules.contains(where: { $0.bundleIdentifier == trimmed }) else { return }
        config.appRules.append(
            AppGestureRule(bundleIdentifier: trimmed, appName: appName.isEmpty ? trimmed : appName)
        )
    }

    /// 按规则 ID 安全更新禁用开关（避免 SwiftUI 列表删除动画期间下标绑定越界）
    public func setAppRuleDisabledAll(id: UUID, isDisabledAll: Bool) {
        guard let index = config.appRules.firstIndex(where: { $0.id == id }) else { return }
        config.appRules[index].isDisabledAll = isDisabledAll
    }

    /// 按规则 ID 安全更新单个手势的应用专属覆盖动作（传 nil 表示清除覆盖、跟随全局）
    public func setAppRuleOverride(id: UUID, gesture: GestureKind, action: GestureAction?) {
        guard let index = config.appRules.firstIndex(where: { $0.id == id }) else { return }
        if let action {
            config.appRules[index].overrides[gesture] = action
        } else {
            config.appRules[index].overrides.removeValue(forKey: gesture)
        }
    }

    /// 按规则 ID 安全删除应用规则
    public func removeAppRule(id: UUID) {
        config.appRules.removeAll { $0.id == id }
    }
}
