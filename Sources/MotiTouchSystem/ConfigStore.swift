import Foundation

/// 配置持久化仓库（UserDefaults JSON 序列化）
public final class ConfigStore: Sendable {
    private static let storageKey = "com.vincentchyu.motitouch.config.v1"

    public init() {}

    public func load() -> MotiTouchConfig {
        guard let data = UserDefaults.standard.data(forKey: Self.storageKey) else {
            return .default
        }
        do {
            return try JSONDecoder().decode(MotiTouchConfig.self, from: data)
        } catch {
            return .default
        }
    }

    public func save(_ config: MotiTouchConfig) {
        guard let data = try? JSONEncoder().encode(config) else {
            return
        }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
}
