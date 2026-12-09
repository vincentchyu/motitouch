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
        }
    }

    public var selectedSettingsTab: SettingsTab = .gestures
    public var isAccessibilityTrusted: Bool = false
    public var isInputMonitoringGranted: Bool = false
    public var isLaunchAtLoginEnabled: Bool = false
    public var isFrameworkAvailable: Bool = false
    public var connectedDeviceCount: Int = 0
    public var isEventTapRunning: Bool = false
    public var isHIDButtonMonitorRunning: Bool = false
    public var hidOpenStatusHex: String = "0x00000000"
    public var hidDeviceNames: [String] = []
    public var codeSigningStatus: CodeSigningStatus = .unknown
    public var isSystemThreeFingerDragEnabled: Bool = false
    public var needsOnboardingPrompt: Bool = false
    public var lastTriggeredDescription: String = "暂无触发记录"
    public var lastClickDecisionDebug: String = "暂无点击判定记录"
    public var clickDecisionLogs: [String] = []

    private let configStore: ConfigStore
    private let actionDispatcher: ActionDispatcher
    public let deviceManager: MultitouchDeviceManager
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
        manager.setGestureEventHandler { [weak self] gesture, action, isSimulated in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if isSimulated {
                    self.lastTriggeredDescription = "[模拟演练] \(gesture.title) → \(action.displayName)"
                    let timeText = Self.logTimeFormatter.string(from: Date())
                    let line = "[\(timeText)] [模拟执行] \(gesture.title) → \(action.displayName)（已屏蔽发送，防关闭当前窗口）"
                    self.appendClickDecisionLog(line)
                } else {
                    self.lastTriggeredDescription = "\(gesture.title) → \(action.displayName)"
                }
            }
        }
        manager.setClickDecisionDebugHandler { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let timeText = Self.logTimeFormatter.string(from: Date())
                let line = "[\(timeText)] \(message)"
                self.lastClickDecisionDebug = line
                self.appendClickDecisionLog(line)
            }
        }
        manager.setDevicesChangedHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshSystemStatus()
            }
        }

        _ = manager.start()
        refreshSystemStatus()

        if !isAccessibilityTrusted || (isSystemThreeFingerDragEnabled && !isHIDButtonMonitorRunning) {
            selectedSettingsTab = .system
            needsOnboardingPrompt = true
            startPermissionPollingIfNeeded()
        }
    }

    /// 刷新权限、签名持久性、自启状态与硬件连接态
    public func refreshSystemStatus() {
        isAccessibilityTrusted = PermissionManager.isAccessibilityTrusted(prompt: false)
        isInputMonitoringGranted = PermissionManager.isInputMonitoringGranted()
        isLaunchAtLoginEnabled = LaunchAtLoginService.isEnabled
        isFrameworkAvailable = deviceManager.isMultitouchFrameworkAvailable
        connectedDeviceCount = deviceManager.connectedDeviceCount
        codeSigningStatus = PermissionManager.currentCodeSigningStatus()
        isSystemThreeFingerDragEnabled = PermissionManager.isSystemThreeFingerDragEnabled()
        isEventTapRunning = deviceManager.isEventTapRunning
        isHIDButtonMonitorRunning = deviceManager.isHIDButtonMonitorRunning
        hidOpenStatusHex = deviceManager.hidOpenStatusHex
        hidDeviceNames = deviceManager.hidDeviceNames

        if isAccessibilityTrusted {
            if !isEventTapRunning || (isInputMonitoringGranted && !isHIDButtonMonitorRunning) {
                _ = deviceManager.refreshEventTap()
                isEventTapRunning = deviceManager.isEventTapRunning
                isHIDButtonMonitorRunning = deviceManager.isHIDButtonMonitorRunning
                hidOpenStatusHex = deviceManager.hidOpenStatusHex
                hidDeviceNames = deviceManager.hidDeviceNames
            }
            if !isSystemThreeFingerDragEnabled || isHIDButtonMonitorRunning {
                needsOnboardingPrompt = false
                permissionPollingTask?.cancel()
                permissionPollingTask = nil
            }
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

    /// 触发输入监控权限引导（启用 IOHID 硬件物理按键检测）
    public func requestInputMonitoringOnboarding() {
        PermissionManager.requestInputMonitoring()
        PermissionManager.openInputMonitoringSettings()
        startPermissionPollingIfNeeded()
    }

    /// 重启 MotiTouch（用于授予「输入监控」权限后使 macOS TCC 立即放行 IOHIDManagerOpen）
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
                let ax = PermissionManager.isAccessibilityTrusted(prompt: false)
                let im = PermissionManager.isInputMonitoringGranted()
                if ax != self.isAccessibilityTrusted || im != self.isInputMonitoringGranted {
                    self.refreshSystemStatus()
                }
                if self.isAccessibilityTrusted && (!self.isSystemThreeFingerDragEnabled || self.isHIDButtonMonitorRunning) {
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
        clickDecisionLogs.removeAll()
        lastClickDecisionDebug = "暂无点击判定记录"
    }

    private func appendClickDecisionLog(_ line: String) {
        clickDecisionLogs.insert(line, at: 0)
        if clickDecisionLogs.count > 10 {
            clickDecisionLogs.removeLast(clickDecisionLogs.count - 10)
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
}
