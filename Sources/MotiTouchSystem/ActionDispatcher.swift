import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import os

/// 唯一动作调度中枢：负责按前台应用裁决生效动作并通过 CGEventPost 注入事件
public final class ActionDispatcher: Sendable {
    /// 自注入事件 userData 标记 ("MTCH")，防止 EventTapInterceptor 拦截自身注入事件造成死循环
    public static let selfInjectedUserData: Int64 = 0x4D544348

    private struct FrontmostAppSnapshot: Sendable {
        var bundleID: String?
        var pid: pid_t?
    }

    private enum FullScreenAXOutcome {
        case toggled
        case unsupportedByWindow
        case fallbackToShortcut
    }

    private static let logger = Logger(subsystem: "com.vincentchyu.motitouch", category: "ActionDispatcher")
    private static let axTimeoutSeconds: Float = 0.2
    private static let fullScreenCooldownSeconds: TimeInterval = 0.9

    private let configLock = OSAllocatedUnfairLock<MotiTouchConfig>(initialState: .default)
    private let frontmostAppLock = OSAllocatedUnfairLock<FrontmostAppSnapshot>(initialState: FrontmostAppSnapshot())
    private let dryRunLock = OSAllocatedUnfairLock<Bool>(initialState: false)
    private let fullScreenCooldownLock = OSAllocatedUnfairLock<TimeInterval>(initialState: 0)
    private let selfBundleIdentifier: String? = Bundle.main.bundleIdentifier
    private let dispatchQueue = DispatchQueue(label: "com.vincentchyu.motitouch.action", qos: .userInteractive)
    private let fullScreenQueue = DispatchQueue(label: "com.vincentchyu.motitouch.fullscreen", qos: .userInteractive)
    private let diagnosticLog: DiagnosticLogStore

    public init(
        initialConfig: MotiTouchConfig = .default,
        diagnosticLog: DiagnosticLogStore = .shared
    ) {
        self.diagnosticLog = diagnosticLog
        configLock.withLock { $0 = initialConfig }
        let currentApp = NSWorkspace.shared.frontmostApplication
        let snapshot = FrontmostAppSnapshot(
            bundleID: currentApp?.bundleIdentifier,
            pid: currentApp?.processIdentifier
        )
        frontmostAppLock.withLock { $0 = snapshot }
        diagnosticLog.info(
            "ActionDispatcher",
            "初始化完成 selfBundle=\(selfBundleIdentifier ?? "nil") frontmost=\(snapshot.bundleID ?? "nil") pid=\(snapshot.pid.map(String.init) ?? "nil") axTrusted=\(AXIsProcessTrusted() ? 1 : 0)"
        )
        observeFrontmostAppChanges()
    }

    public func updateConfig(_ config: MotiTouchConfig) {
        configLock.withLock { $0 = config }
    }

    /// 设置演练沙盒开关：开启且本应用位于前台时，屏蔽真实 CGEventPost 注入，改为模拟通知
    public func setDryRunInSelfApp(_ enabled: Bool) {
        dryRunLock.withLock { $0 = enabled }
    }

    /// 供拦截器在事件发生瞬间同步查询当前前台应用下该手势是否配置了有效动作
    public func resolvedAction(for gesture: GestureKind) -> GestureAction {
        let config = configLock.withLock { $0 }
        let bundleID = frontmostAppLock.withLock { $0.bundleID }
        return config.resolvedAction(for: gesture, frontmostBundleID: bundleID)
    }

    /// 异步派发指定手势对应的动作；completion 参数二为 `isSimulated`（是否因演练模式屏蔽了真实发送）
    @discardableResult
    public func dispatchIfActive(gesture: GestureKind, completion: (@Sendable (GestureAction, Bool) -> Void)? = nil) -> Bool {
        let config = configLock.withLock { $0 }
        let cachedSnapshot = frontmostAppLock.withLock { $0 }
        let dryRunEnabled = dryRunLock.withLock { $0 }

        // 若缓存停留在自身应用或缺失，从 NSWorkspace 兜底校验一次真实前台应用，防止切出雷达页后通知延迟导致误屏蔽
        let appSnapshot: FrontmostAppSnapshot
        if dryRunEnabled && (cachedSnapshot.bundleID == selfBundleIdentifier || cachedSnapshot.bundleID == nil),
           let liveApp = NSWorkspace.shared.frontmostApplication,
           liveApp.bundleIdentifier != cachedSnapshot.bundleID || liveApp.processIdentifier != cachedSnapshot.pid {
            let refreshed = FrontmostAppSnapshot(
                bundleID: liveApp.bundleIdentifier,
                pid: liveApp.processIdentifier
            )
            frontmostAppLock.withLock { $0 = refreshed }
            appSnapshot = refreshed
            diagnosticLog.info(
                "ActionDispatcher",
                "兜底修正前台应用: \(cachedSnapshot.bundleID ?? "nil") -> \(refreshed.bundleID ?? "nil") (pid=\(refreshed.pid.map(String.init) ?? "nil"))"
            )
        } else {
            appSnapshot = cachedSnapshot
        }

        let action = config.resolvedAction(for: gesture, frontmostBundleID: appSnapshot.bundleID)
        guard action.isActive else {
            diagnosticLog.info(
                "ActionDispatcher",
                "跳过手势 \(gesture.title): enabled=\(config.isEnabled ? 1 : 0) app=\(appSnapshot.bundleID ?? "nil") resolved=\(action.displayName)"
            )
            return false
        }

        let shouldSimulate = dryRunEnabled && (appSnapshot.bundleID == selfBundleIdentifier)
        if !shouldSimulate && action == .toggleFullScreen {
            let now = ProcessInfo.processInfo.systemUptime
            let allowed = fullScreenCooldownLock.withLock { lastUptime -> Bool in
                if now - lastUptime < Self.fullScreenCooldownSeconds {
                    return false
                }
                lastUptime = now
                return true
            }
            if !allowed {
                diagnosticLog.info(
                    "ActionDispatcher",
                    "全屏过渡动画冷却中（<0.9s），忽略重复切换 app=\(appSnapshot.bundleID ?? "nil")"
                )
                return false
            }
        }
        let targetQueue = (action == .toggleFullScreen) ? fullScreenQueue : dispatchQueue
        let logStore = diagnosticLog

        // 优先回调视觉 HUD 等即时 UI 反馈，再异步投递事件，避免 HUD 滞后于动作生效
        completion?(action, shouldSimulate)

        targetQueue.async {
            if shouldSimulate {
                logStore.info(
                    "ActionDispatcher",
                    "[模拟执行] \(gesture.title) → \(action.displayName) app=\(appSnapshot.bundleID ?? "nil")"
                )
            } else {
                let axTrusted = AXIsProcessTrusted()
                logStore.info(
                    "ActionDispatcher",
                    "开始执行 \(gesture.title) → \(action.displayName) app=\(appSnapshot.bundleID ?? "nil") pid=\(appSnapshot.pid.map(String.init) ?? "nil") dryRun=\(dryRunEnabled ? 1 : 0) axTrusted=\(axTrusted ? 1 : 0)"
                )
                if !axTrusted {
                    logStore.error(
                        "ActionDispatcher",
                        "辅助功能权限未就绪 (AXIsProcessTrusted=false)，系统可能会丢弃注入事件或拒绝 AX 全屏控制"
                    )
                }
                Self.execute(action: action, frontmostPID: appSnapshot.pid, diagnosticLog: logStore)
            }
        }
        return true
    }

    private func observeFrontmostAppChanges() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let snapshot = FrontmostAppSnapshot(
                bundleID: app?.bundleIdentifier,
                pid: app?.processIdentifier
            )
            self?.frontmostAppLock.withLock { $0 = snapshot }
        }

        // MotiTouch 失去激活态时立即刷新一次真实前台应用，确保演练屏蔽开关准确退场
        NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self, let liveApp = NSWorkspace.shared.frontmostApplication else { return }
            let snapshot = FrontmostAppSnapshot(
                bundleID: liveApp.bundleIdentifier,
                pid: liveApp.processIdentifier
            )
            self.frontmostAppLock.withLock { $0 = snapshot }
        }
    }

    private static func execute(action: GestureAction, frontmostPID: pid_t?, diagnosticLog: DiagnosticLogStore) {
        switch action {
        case .none:
            break
        case .middleClick:
            postMiddleClick(diagnosticLog: diagnosticLog)
        case .toggleFullScreen:
            toggleFullScreenForFrontmostWindow(pid: frontmostPID, diagnosticLog: diagnosticLog)
        case .keyCombo(let combo):
            postKeyCombo(combo, diagnosticLog: diagnosticLog)
        }
    }

    /// 优先通过 Accessibility API 切换前台聚焦窗口全屏（无快捷键冲突、不受菜单语言影响），
    /// 仅当目标窗口不暴露标准 AX 全屏属性时回退发送 `⌃⌘F`。
    private static func toggleFullScreenForFrontmostWindow(pid: pid_t?, diagnosticLog: DiagnosticLogStore) {
        guard let pid else {
            diagnosticLog.warning("ActionDispatcher", "全屏切换中止: frontmostPID 为空")
            return
        }

        let outcome = toggleFullScreenViaAccessibility(pid: pid, diagnosticLog: diagnosticLog)
        switch outcome {
        case .toggled:
            diagnosticLog.info("ActionDispatcher", "AX 全屏切换成功 (pid=\(pid))")
        case .unsupportedByWindow:
            diagnosticLog.warning("ActionDispatcher", "当前窗口不支持全屏或未暴露可用全屏控件，跳过 (pid=\(pid))")
        case .fallbackToShortcut:
            logger.debug("AX 全屏未命中可用控制，回退发送 ⌃⌘F (pid=\(pid))")
            diagnosticLog.info("ActionDispatcher", "AX 全屏未命中可用控制，回退发送 ⌃⌘F (pid=\(pid))")
            postKeyCombo(.toggleFullScreen, diagnosticLog: diagnosticLog)
        }
    }

    private static func toggleFullScreenViaAccessibility(pid: pid_t, diagnosticLog: DiagnosticLogStore) -> FullScreenAXOutcome {
        let appElement = AXUIElementCreateApplication(pid)
        // 避免卡死的前台进程长时间阻塞派发队列
        AXUIElementSetMessagingTimeout(appElement, axTimeoutSeconds)

        let windowResult = copyFrontmostWindow(from: appElement, diagnosticLog: diagnosticLog)
        guard let window = windowResult.window else {
            return windowResult.outcome
        }
        AXUIElementSetMessagingTimeout(window, axTimeoutSeconds)

        let fullScreenAttr = "AXFullScreen" as CFString
        var isSettable = DarwinBoolean(false)
        let settableError = AXUIElementIsAttributeSettable(window, fullScreenAttr, &isSettable)
        if settableError == .cannotComplete {
            diagnosticLog.info("ActionDispatcher", "AXFullScreen isSettable 返回 cannotComplete")
            return .unsupportedByWindow
        }
        if settableError == .success, isSettable.boolValue {
            var currentValue: CFTypeRef?
            let copyError = AXUIElementCopyAttributeValue(window, fullScreenAttr, &currentValue)
            if copyError == .cannotComplete {
                diagnosticLog.info("ActionDispatcher", "AXFullScreen copyValue 返回 cannotComplete")
                return .unsupportedByWindow
            }
            if copyError == .success, let boolValue = currentValue as? Bool {
                let targetValue: CFBoolean = (!boolValue) as CFBoolean
                let writeError = AXUIElementSetAttributeValue(window, fullScreenAttr, targetValue)
                if writeError == .success {
                    return .toggled
                }
                diagnosticLog.warning("ActionDispatcher", "AXFullScreen 写入失败: error=\(writeError.rawValue)")
                if writeError == .cannotComplete {
                    return .unsupportedByWindow
                }
            } else {
                diagnosticLog.info("ActionDispatcher", "AXFullScreen 读取当前值失败: error=\(copyError.rawValue)")
            }
        } else {
            diagnosticLog.info("ActionDispatcher", "AXFullScreen 不可写: error=\(settableError.rawValue) settable=\(isSettable.boolValue ? 1 : 0)")
        }

        // 部分应用（如 Electron/跨平台窗口）AXFullScreen 不可写但暴露了绿灯按钮
        var buttonRef: CFTypeRef?
        let buttonError = AXUIElementCopyAttributeValue(window, kAXFullScreenButtonAttribute as CFString, &buttonRef)
        if buttonError == .cannotComplete {
            return .unsupportedByWindow
        }
        if buttonError == .success,
           let buttonRef,
           CFGetTypeID(buttonRef) == AXUIElementGetTypeID() {
            let button = unsafeDowncast(buttonRef, to: AXUIElement.self)
            AXUIElementSetMessagingTimeout(button, axTimeoutSeconds)

            var subroleValue: CFTypeRef?
            let subroleError = AXUIElementCopyAttributeValue(button, kAXSubroleAttribute as CFString, &subroleValue)
            if subroleError == .cannotComplete {
                return .unsupportedByWindow
            }
            if subroleError == .success,
               let subrole = subroleValue as? String,
               subrole != (kAXFullScreenButtonSubrole as String) {
                return .fallbackToShortcut
            }

            var enabledValue: CFTypeRef?
            let enabledError = AXUIElementCopyAttributeValue(button, kAXEnabledAttribute as CFString, &enabledValue)
            if enabledError == .cannotComplete {
                return .unsupportedByWindow
            }
            if enabledError == .success,
               let isEnabled = enabledValue as? Bool,
               !isEnabled {
                return .unsupportedByWindow
            }

            let pressError = AXUIElementPerformAction(button, kAXPressAction as CFString)
            if pressError == .success {
                return .toggled
            }
            diagnosticLog.info("ActionDispatcher", "AX 全屏按钮点击返回 error=\(pressError.rawValue)")
            if pressError == .cannotComplete {
                return .unsupportedByWindow
            }
        } else {
            diagnosticLog.info("ActionDispatcher", "读取全屏按钮失败: error=\(buttonError.rawValue)")
        }

        return .fallbackToShortcut
    }

    private static func copyFrontmostWindow(
        from appElement: AXUIElement,
        diagnosticLog: DiagnosticLogStore
    ) -> (window: AXUIElement?, outcome: FullScreenAXOutcome) {
        var sawNoValue = false
        var lastError: AXError = .success
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var windowRef: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(appElement, attribute as CFString, &windowRef)
            lastError = error
            if error == .success,
               let windowRef,
               CFGetTypeID(windowRef) == AXUIElementGetTypeID() {
                return (unsafeDowncast(windowRef, to: AXUIElement.self), .toggled)
            }
            if error == .cannotComplete || error == .apiDisabled {
                diagnosticLog.warning("ActionDispatcher", "获取前台窗口失败 attr=\(attribute) error=\(error.rawValue)")
                return (nil, .unsupportedByWindow)
            }
            if error == .noValue {
                sawNoValue = true
            }
        }
        diagnosticLog.info("ActionDispatcher", "未找到前台窗口 sawNoValue=\(sawNoValue ? 1 : 0) lastError=\(lastError.rawValue)")
        return (nil, sawNoValue ? .unsupportedByWindow : .fallbackToShortcut)
    }

    private static func postMiddleClick(diagnosticLog: DiagnosticLogStore) {
        let currentLocation = CGEvent(source: nil)?.location ?? .zero
        // 使用 .privateState 隔离合成事件源，避免污染全局会话的按键/修饰键状态
        let source = CGEventSource(stateID: .privateState)
        if source == nil {
            diagnosticLog.warning("ActionDispatcher", "CGEventSource(.privateState) 创建失败，尝试使用 nil source 派发中键")
        }
        guard let down = CGEvent(
                  mouseEventSource: source,
                  mouseType: .otherMouseDown,
                  mouseCursorPosition: currentLocation,
                  mouseButton: .center
              ),
              let up = CGEvent(
                  mouseEventSource: source,
                  mouseType: .otherMouseUp,
                  mouseCursorPosition: currentLocation,
                  mouseButton: .center
              ) else {
            diagnosticLog.error("ActionDispatcher", "中键 CGEvent 创建失败")
            return
        }

        down.setIntegerValueField(.eventSourceUserData, value: selfInjectedUserData)
        up.setIntegerValueField(.eventSourceUserData, value: selfInjectedUserData)
        down.post(tap: .cgSessionEventTap)
        usleep(2_000)
        up.post(tap: .cgSessionEventTap)
        diagnosticLog.info("ActionDispatcher", "已投递鼠标中键点击 pos=(\(Int(currentLocation.x)), \(Int(currentLocation.y)))")
    }

    private static func postKeyCombo(_ combo: KeyCombo, diagnosticLog: DiagnosticLogStore) {
        // 使用 .privateState 隔离合成键盘状态，防止 ⇧/⌘ 等修饰键残留到系统会话导致后续轻点变为 Shift+Click 全选文字
        let source = CGEventSource(stateID: .privateState)
        if source == nil {
            diagnosticLog.warning("ActionDispatcher", "CGEventSource(.privateState) 创建失败，尝试使用 nil source 派发快捷键 \(combo.displayString)")
        }
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: combo.keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: combo.keyCode, keyDown: false) else {
            diagnosticLog.error("ActionDispatcher", "快捷键 CGEvent 创建失败: \(combo.displayString) keyCode=\(combo.keyCode)")
            return
        }

        var flags: CGEventFlags = []
        if combo.modifiers.contains(.command) { flags.insert(.maskCommand) }
        if combo.modifiers.contains(.shift) { flags.insert(.maskShift) }
        if combo.modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if combo.modifiers.contains(.control) { flags.insert(.maskControl) }

        keyDown.flags = flags
        keyUp.flags = []
        keyDown.setIntegerValueField(.eventSourceUserData, value: selfInjectedUserData)
        keyUp.setIntegerValueField(.eventSourceUserData, value: selfInjectedUserData)
        keyDown.post(tap: .cgSessionEventTap)
        usleep(2_000)
        keyUp.post(tap: .cgSessionEventTap)
        diagnosticLog.info("ActionDispatcher", "已投递快捷键 \(combo.displayString) keyCode=\(combo.keyCode) flags=0x\(String(flags.rawValue, radix: 16))")
    }
}
