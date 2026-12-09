import AppKit
import CoreGraphics
import Foundation
import os

/// 唯一动作调度中枢：负责按前台应用裁决生效动作并通过 CGEventPost 注入事件
public final class ActionDispatcher: Sendable {
    /// 自注入事件 userData 标记 ("MTCH")，防止 EventTapInterceptor 拦截自身注入事件造成死循环
    public static let selfInjectedUserData: Int64 = 0x4D544348

    private let configLock = OSAllocatedUnfairLock<MotiTouchConfig>(initialState: .default)
    private let frontmostBundleLock = OSAllocatedUnfairLock<String?>(initialState: nil)
    private let dryRunLock = OSAllocatedUnfairLock<Bool>(initialState: false)
    private let selfBundleIdentifier: String? = Bundle.main.bundleIdentifier
    private let dispatchQueue = DispatchQueue(label: "com.vincentchyu.motitouch.action", qos: .userInteractive)

    public init(initialConfig: MotiTouchConfig = .default) {
        configLock.withLock { $0 = initialConfig }
        let currentBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        frontmostBundleLock.withLock { $0 = currentBundle }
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
        let bundleID = frontmostBundleLock.withLock { $0 }
        return config.resolvedAction(for: gesture, frontmostBundleID: bundleID)
    }

    /// 异步派发指定手势对应的动作；completion 参数二为 `isSimulated`（是否因演练模式屏蔽了真实发送）
    @discardableResult
    public func dispatchIfActive(gesture: GestureKind, completion: (@Sendable (GestureAction, Bool) -> Void)? = nil) -> Bool {
        let action = resolvedAction(for: gesture)
        guard action.isActive else { return false }

        let dryRunEnabled = dryRunLock.withLock { $0 }
        let frontmostID = frontmostBundleLock.withLock { $0 }
        let shouldSimulate = dryRunEnabled && (frontmostID == selfBundleIdentifier)

        dispatchQueue.async {
            if !shouldSimulate {
                Self.execute(action: action)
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
            let bundleID = app?.bundleIdentifier
            self?.frontmostBundleLock.withLock { $0 = bundleID }
        }
    }

    private static func execute(action: GestureAction) {
        switch action {
        case .none:
            break
        case .middleClick:
            postMiddleClick()
        case .keyCombo(let combo):
            postKeyCombo(combo)
        }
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
