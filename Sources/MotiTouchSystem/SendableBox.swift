import Foundation

/// 供系统层在显式锁保护下跨并发域传递非 Sendable 核心句柄的轻量包装
internal struct SendableBox<T>: @unchecked Sendable {
    let value: T
}
