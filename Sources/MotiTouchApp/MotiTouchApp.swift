import AppKit
import SwiftUI

/// 稳定交互无障碍标识符收口
enum MotiAccessibilityID {
    static let menuToggleEnabled = "motitouch.menu.toggleEnabled"
    static let menuOnboardingPrompt = "motitouch.menu.onboardingPrompt"
    static let menuOpenSettings = "motitouch.menu.openSettings"
    static let menuQuit = "motitouch.menu.quit"
    static let settingsSidebar = "motitouch.settings.sidebar"
    static let radarCanvas = "motitouch.radar.canvas"
    static let resetDefaultsButton = "motitouch.settings.resetDefaults"
    static let visualHUDToggle = "motitouch.settings.visualHUDToggle"
    static let onboardingGrantButton = "motitouch.onboarding.grantButton"
}

@main
struct MotiTouchApp: App {
    @State private var appState = AppState()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(appState: appState) {
                openSettingsWindow()
            }
            .task {
                // 启动时若未获得辅助功能权限，自动弹出权限向导页引导用户一次性授权
                if appState.needsOnboardingPrompt {
                    try? await Task.sleep(for: .milliseconds(350))
                    if appState.needsOnboardingPrompt {
                        appState.selectedSettingsTab = .system
                        openSettingsWindow()
                    }
                }
            }
        } label: {
            Image(systemName: menuBarIconName)
                .help("MotiTouch 触控板手势增强")
        }

        Window("MotiTouch 设置", id: "settings") {
            SettingsView(appState: appState)
                .frame(minWidth: 760, minHeight: 520)
        }
        .defaultSize(width: 840, height: 580)
        .windowResizability(.contentMinSize)
    }

    private var menuBarIconName: String {
        if !appState.config.isEnabled {
            return "hand.raised.slash"
        }
        return appState.isAccessibilityTrusted ? "hand.point.up.left.fill" : "exclamationmark.triangle"
    }

    private func openSettingsWindow() {
        openWindow(id: "settings")
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct MenuBarContentView: View {
    @Bindable var appState: AppState
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !appState.isAccessibilityTrusted {
                Button("⚠️ 未授权辅助功能，点击完成首次引导…") {
                    appState.selectedSettingsTab = .system
                    onOpenSettings()
                    appState.requestAccessibilityOnboarding()
                }
                .accessibilityIdentifier(MotiAccessibilityID.menuOnboardingPrompt)

                Divider()
            }

            Toggle("启用 MotiTouch 手势引擎", isOn: $appState.config.isEnabled)
                .accessibilityIdentifier(MotiAccessibilityID.menuToggleEnabled)

            Divider()

            Text("设备：\(appState.connectedDeviceCount) 台触控板 · 辅助功能：\(appState.isAccessibilityTrusted ? "已授权" : "待授权")")
                .font(.caption)
                .foregroundStyle(.secondary)

            Text("最近：\(appState.lastTriggeredDescription)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Divider()

            Button("打开设置与触控雷达…") {
                appState.refreshSystemStatus()
                onOpenSettings()
            }
            .keyboardShortcut(",", modifiers: .command)
            .accessibilityIdentifier(MotiAccessibilityID.menuOpenSettings)

            Button("重新连接触控设备") {
                _ = appState.deviceManager.start()
                appState.refreshSystemStatus()
            }

            Divider()

            Button("退出 MotiTouch") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
            .accessibilityIdentifier(MotiAccessibilityID.menuQuit)
        }
        .padding(.vertical, 4)
    }
}
