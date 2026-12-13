import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import Security

/// 当前二进制的签名持久性状态（决定系统「辅助功能」权限在重新编译/升级后是否保留）
public enum CodeSigningStatus: Sendable, Equatable {
    case signed(identity: String)
    case adHoc
    case unknown

    public var isPersistentForTCC: Bool {
        if case .signed = self { return true }
        return false
    }
}

/// 系统辅助功能权限管理器
public enum PermissionManager {
    /// 检测当前运行进程的代码签名状态
    public static func currentCodeSigningStatus() -> CodeSigningStatus {
        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let code = selfCode else {
            return .unknown
        }

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let sCode = staticCode else {
            return .unknown
        }

        var infoDict: CFDictionary?
        let status = SecCodeCopySigningInformation(
            sCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &infoDict
        )
        guard status == errSecSuccess, let info = infoDict as? [String: Any] else {
            return .unknown
        }

        if let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
           let leaf = certs.first {
            var summary: CFString?
            if SecCertificateCopyCommonName(leaf, &summary) == errSecSuccess, let name = summary as String? {
                return .signed(identity: name)
            }
            return .signed(identity: "固定证书")
        }

        if let flags = info[kSecCodeInfoFlags as String] as? UInt32,
           (flags & 0x0002) != 0 {
            return .adHoc
        }

        return .adHoc
    }

    /// 是否已授予「辅助功能」权限（CGEventTap 拦截物理点按必需）
    public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    /// 打开系统设置 → 隐私与安全性 → 辅助功能面板
    @MainActor
    public static func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    /// 打开系统设置 → 触控板面板（方便调整可能冲突的系统触控板手势）
    @MainActor
    public static func openTrackpadSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Trackpad-Settings.extension") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}
