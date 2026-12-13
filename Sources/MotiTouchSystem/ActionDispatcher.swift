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

    private let configLock = OSAllocatedUnfairLock<MotiTouchConfig>(initialState: .default)
    private let frontmostAppLock = OSAllocatedUnfairLock<FrontmostAppSnapshot>(initialState: FrontmostAppSnapshot())
    private let dryRunLock = OSAllocatedUnfairLock<Bool>(initialState: false)
    private let selfBundleIdentifier: String? = Bundle.main.bundleIdentifier
    private let dispatchQueue = DispatchQueue(label: "com.vincentchyu.motitouch.action", qos: .userInteractive)
    private let fullScreenQueue = DispatchQueue(label: "com.vincentchyu.motitouch.fullscreen", qos: .userInteractive)

    public init(initialConfig: MotiTouchConfig = .default) {
        configLock.withLock { $0 = initialConfig }
        let currentApp = NSWorkspace.shared.frontmostApplication
        let snapshot = FrontmostAppSnapshot(
            bundleID: currentApp?.bundleIdentifier,
            pid: currentApp?.processIdentifier
        )
        frontmostAppLock.withLock { $0 = snapshot }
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
        let appSnapshot = frontmostAppLock.withLock { $0 }
        let action = config.resolvedAction(for: gesture, frontmostBundleID: appSnapshot.bundleID)
        guard action.isActive else { return false }

        let dryRunEnabled = dryRunLock.withLock { $0 }
        let shouldSimulate = dryRunEnabled && (appSnapshot.bundleID == selfBundleIdentifier)
        let targetQueue = (action == .toggleFullScreen) ? fullScreenQueue : dispatchQueue

        targetQueue.async {
            if !shouldSimulate {
                Self.execute(action: action, frontmostPID: appSnapshot.pid)
            }
            completion?(action, shouldSimulate)
        }
        return true
    }

    private func observeFrontmostAppChanges() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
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
    }

    private static func execute(action: GestureAction, frontmostPID: pid_t?) {
        switch action {
        case .none:
            break
        case .middleClick:
            postMiddleClick()
        case .toggleFullScreen:
            toggleFullScreenForFrontmostWindow(pid: frontmostPID)
        case .keyCombo(let combo):
            postKeyCombo(combo)
        }
    }

    /// 优先通过 Accessibility API 切换前台聚焦窗口全屏（无快捷键冲突、不受菜单语言影响），
    /// 仅当目标窗口不暴露标准 AX 全屏属性时回退发送 `⌃⌘F`。
    private static func toggleFullScreenForFrontmostWindow(pid: pid_t?) {
        guard let pid else { return }

        switch toggleFullScreenViaAccessibility(pid: pid) {
        case .toggled, .unsupportedByWindow:
            return
        case .fallbackToShortcut:
            logger.debug("AX 全屏未命中可用控制，回退发送 ⌃⌘F (pid=\(pid))")
            postKeyCombo(.toggleFullScreen)
        }
    }

    private static func toggleFullScreenViaAccessibility(pid: pid_t) -> FullScreenAXOutcome {
        let appElement = AXUIElementCreateApplication(pid)
        // 避免卡死的前台进程长时间阻塞派发队列
        AXUIElementSetMessagingTimeout(appElement, axTimeoutSeconds)

        let windowResult = copyFrontmostWindow(from: appElement)
        guard let window = windowResult.window else {
            return windowResult.outcome
        }
        AXUIElementSetMessagingTimeout(window, axTimeoutSeconds)

        let fullScreenAttr = "AXFullScreen" as CFString
        var isSettable = DarwinBoolean(false)
        let settableError = AXUIElementIsAttributeSettable(window, fullScreenAttr, &isSettable)
        if settableError == .cannotComplete {
            return .unsupportedByWindow
        }
        if settableError == .success, isSettable.boolValue {
            var currentValue: CFTypeRef?
            let copyError = AXUIElementCopyAttributeValue(window, fullScreenAttr, &currentValue)
            if copyError == .cannotComplete {
                return .unsupportedByWindow
            }
            if copyError == .success, let boolValue = currentValue as? Bool {
                let targetValue: CFBoolean = (!boolValue) as CFBoolean
                let writeError = AXUIElementSetAttributeValue(window, fullScreenAttr, targetValue)
                if writeError == .success {
                    return .toggled
                }
                if writeError == .cannotComplete {
                    return .unsupportedByWindow
                }
            }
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
            if pressError == .cannotComplete {
                return .unsupportedByWindow
            }
        }

        return .fallbackToShortcut
    }

    private static func copyFrontmostWindow(from appElement: AXUIElement) -> (window: AXUIElement?, outcome: FullScreenAXOutcome) {
        var sawNoValue = false
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var windowRef: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(appElement, attribute as CFString, &windowRef)
            if error == .success,
               let windowRef,
               CFGetTypeID(windowRef) == AXUIElementGetTypeID() {
                return (unsafeDowncast(windowRef, to: AXUIElement.self), .toggled)
            }
            if error == .cannotComplete || error == .apiDisabled {
                return (nil, .unsupportedByWindow)
            }
            if error == .noValue {
                sawNoValue = true
            }
        }
        return (nil, sawNoValue ? .unsupportedByWindow : .fallbackToShortcut)
    }

    private static func postMiddleClick() {
        let currentLocation = CGEvent(source: nil)?.location ?? .zero
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(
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
            return
        }

        down.setIntegerValueField(.eventSourceUserData, value: selfInjectedUserData)
        up.setIntegerValueField(.eventSourceUserData, value: selfInjectedUserData)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private static func postKeyCombo(_ combo: KeyCombo) {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: combo.keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: combo.keyCode, keyDown: false) else {
            return
        }

        var flags: CGEventFlags = []
        if combo.modifiers.contains(.command) { flags.insert(.maskCommand) }
        if combo.modifiers.contains(.shift) { flags.insert(.maskShift) }
        if combo.modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if combo.modifiers.contains(.control) { flags.insert(.maskControl) }

        keyDown.flags = flags
        keyUp.flags = flags
        keyDown.setIntegerValueField(.eventSourceUserData, value: selfInjectedUserData)
        keyUp.setIntegerValueField(.eventSourceUserData, value: selfInjectedUserData)
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }
}
