import AppKit
import Observation
import SwiftUI

/// 视觉 HUD 展示模型（仅携带动作语义、精简图标与连续计数）
struct GestureHUDPayload: Equatable, Sendable {
    let symbolName: String
    let title: String
    let shortcutBadge: String?
    let isSimulated: Bool
    var repeatCount: Int
    let actionKey: String

    static func make(gesture: GestureKind, action: GestureAction, isSimulated: Bool) -> GestureHUDPayload? {
        _ = gesture
        let simFlag = isSimulated ? "sim" : "live"
        switch action {
        case .none:
            return nil
        case .middleClick:
            return GestureHUDPayload(
                symbolName: "computermouse",
                title: "鼠标中键",
                shortcutBadge: nil,
                isSimulated: isSimulated,
                repeatCount: 1,
                actionKey: "middleClick.\(simFlag)"
            )
        case .toggleFullScreen:
            return GestureHUDPayload(
                symbolName: "arrow.down.left.and.arrow.up.right",
                title: "切换全屏",
                shortcutBadge: nil,
                isSimulated: isSimulated,
                repeatCount: 1,
                actionKey: "toggleFullScreen.\(simFlag)"
            )
        case .terminateApp:
            return GestureHUDPayload(
                symbolName: "power",
                title: "退出应用",
                shortcutBadge: nil,
                isSimulated: isSimulated,
                repeatCount: 1,
                actionKey: "terminateApp.\(simFlag)"
            )
        case .keyCombo(let combo):
            let (symbol, title) = presentation(for: combo)
            return GestureHUDPayload(
                symbolName: symbol,
                title: title,
                shortcutBadge: combo.displayString,
                isSimulated: isSimulated,
                repeatCount: 1,
                actionKey: "key.\(combo.keyCode).\(combo.modifiers.rawValue).\(simFlag)"
            )
        }
    }

    private static func presentation(for combo: KeyCombo) -> (symbol: String, title: String) {
        switch combo {
        case .navigateBack:
            return ("chevron.backward", "后退")
        case .navigateForward:
            return ("chevron.forward", "前进")
        case .prevTab:
            return ("chevron.left.2", "上一标签页")
        case .nextTab:
            return ("chevron.right.2", "下一标签页")
        case .closeTab:
            return ("xmark.circle", "关闭标签页")
        case .reopenTab:
            return ("arrow.uturn.backward", "恢复标签页")
        case .refreshPage:
            return ("arrow.clockwise", "刷新页面")
        case .quitApp:
            return ("power", "退出应用")
        default:
            return ("command", "快捷键")
        }
    }
}

@MainActor
@Observable
private final class GestureHUDModel {
    var payload: GestureHUDPayload?
    var isVisible: Bool = false
    var pulseToken: Int = 0
}

/// 原生 macOS 浮动材质（behindWindow 实时采样后方窗口内容，.popover 通透自然）
private struct HUDVisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .popover
        nsView.blendingMode = .behindWindow
        nsView.state = .active
    }
}

/// 遵循 Apple HIG 的极简胶囊 HUD 视图（克制色彩、清晰层级、自适应无障碍）
private struct GestureHUDView: View {
    let model: GestureHUDModel

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if let payload = model.payload {
                capsuleContent(for: payload)
                    .opacity(model.isVisible ? 1 : 0)
                    .scaleEffect(scaleFactor)
                    .animation(activeAnimation, value: model.isVisible)
                    .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: payload.repeatCount)
            }
        }
        // 为外层胶囊投影预留充足透明边距（尤其底部 y 偏移扩散），防止 NSPanel 矩形边界硬切阴影
        .padding(.horizontal, 28)
        .padding(.top, 24)
        .padding(.bottom, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var scaleFactor: CGFloat {
        if reduceMotion || model.isVisible {
            return 1.0
        }
        return 0.95
    }

    private var activeAnimation: Animation {
        if reduceMotion {
            return model.isVisible ? .easeOut(duration: 0.08) : .easeIn(duration: 0.14)
        }
        return model.isVisible ? .easeOut(duration: 0.09) : .easeOut(duration: 0.35)
    }

    @ViewBuilder
    private func symbolIcon(name: String) -> some View {
        let base = Image(systemName: name)
            .font(.system(size: 15.5, weight: .medium))
            .foregroundStyle(.primary)
            .frame(minWidth: 18, alignment: .center)

        if reduceMotion {
            base
        } else {
            base.symbolEffect(.bounce.up.byLayer, options: .speed(1.5), value: model.pulseToken)
        }
    }

    @ViewBuilder
    private func capsuleContent(for payload: GestureHUDPayload) -> some View {
        let borderOpacity = (colorSchemeContrast == .increased) ? 0.50 : 0.14
        let borderWidth: CGFloat = (colorSchemeContrast == .increased) ? 1.0 : 0.5
        let tintOverlay = (colorScheme == .dark)
            ? Color.black.opacity(0.14)
            : Color.white.opacity(0.10)
        let innerHighlightOpacity = (colorScheme == .dark) ? 0.12 : 0.45

        HStack(spacing: 8) {
            symbolIcon(name: payload.symbolName)

            Text(payload.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            if let badge = payload.shortcutBadge {
                Text(badge)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.82))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(.primary.opacity(0.10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(.primary.opacity(0.14), lineWidth: 0.5)
                            )
                    )
            }

            if payload.repeatCount > 1 {
                Text("×\(payload.repeatCount)")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary.opacity(0.75))
                    .contentTransition(.numericText())
            }

            if payload.isSimulated {
                Text("演练")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(.primary.opacity(0.08))
                    )
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 18)
        .padding(.vertical, 11)
        .background {
            if reduceTransparency {
                Capsule().fill(Color(nsColor: .windowBackgroundColor))
            } else {
                ZStack {
                    HUDVisualEffectBackground()
                    tintOverlay
                }
                .clipShape(Capsule())
            }
        }
        .overlay(
            Capsule()
                .inset(by: 0.5)
                .strokeBorder(.white.opacity(innerHighlightOpacity), lineWidth: 0.5)
        )
        .overlay(
            Capsule()
                .strokeBorder(.primary.opacity(borderOpacity), lineWidth: borderWidth)
        )
        .shadow(color: .black.opacity(0.16), radius: 12, x: 0, y: 4)
        .fixedSize()
    }
}

/// 永不抢占焦点的浮动 HUD 面板
private final class NonActivatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 轻触视觉 HUD 控制器（管理非激活面板生命周期与连续触发合并）
@MainActor
public final class GestureHUDController {
    private let model = GestureHUDModel()
    private lazy var hostingView: NSHostingView<GestureHUDView> = {
        let view = NSHostingView(rootView: GestureHUDView(model: model))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        return view
    }()

    private static let hudPanelWidth: CGFloat = 560
    private static let hudPanelHeight: CGFloat = 112

    private lazy var panel: NonActivatingHUDPanel = {
        let panel = NonActivatingHUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.hudPanelWidth, height: Self.hudPanelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.contentView = hostingView
        return panel
    }()

    private var hideTask: Task<Void, Never>?
    private var orderOutTask: Task<Void, Never>?

    public init() {}

    /// 展示手势反馈 HUD（同一动作连续触发时原地累加计数）
    public func show(gesture: GestureKind, action: GestureAction, isSimulated: Bool) {
        guard var newPayload = GestureHUDPayload.make(gesture: gesture, action: action, isSimulated: isSimulated) else {
            return
        }

        hideTask?.cancel()
        orderOutTask?.cancel()

        if model.isVisible,
           let current = model.payload,
           current.actionKey == newPayload.actionKey {
            newPayload.repeatCount = min(current.repeatCount + 1, 99)
            model.payload = newPayload
            model.pulseToken &+= 1
            positionPanelOnActiveScreen()
        } else {
            model.payload = newPayload
            model.pulseToken &+= 1
            model.isVisible = false
            positionPanelOnActiveScreen()
            panel.orderFrontRegardless()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.model.payload != nil else { return }
                self.model.isVisible = true
            }
        }

        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1100))
            guard let self, !Task.isCancelled else { return }
            self.model.isVisible = false

            self.orderOutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(380))
                guard let self, !Task.isCancelled, !self.model.isVisible else { return }
                self.panel.orderOut(nil)
                self.model.payload = nil
            }
        }
    }

    /// 立即隐藏 HUD（关闭开关或退出前调用）
    public func hideImmediately() {
        hideTask?.cancel()
        orderOutTask?.cancel()
        model.isVisible = false
        model.payload = nil
        panel.orderOut(nil)
    }

    private func positionPanelOnActiveScreen() {
        let mouseLocation = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        guard let screen = targetScreen else { return }
        let visibleFrame = screen.visibleFrame
        let panelWidth = min(Self.hudPanelWidth, visibleFrame.width)
        let panelHeight = Self.hudPanelHeight
        let originX = visibleFrame.midX - panelWidth / 2.0
        // 位于 Dock/底部安全区上方黄金余光区（13% 高度，限制在 96–148pt），再减去 32pt 底部阴影边距
        let bottomOffset = max(96.0, min(148.0, visibleFrame.height * 0.13))
        let originY = visibleFrame.minY + bottomOffset - 32.0
        panel.setFrame(NSRect(x: originX, y: originY, width: panelWidth, height: panelHeight), display: true)
    }
}
