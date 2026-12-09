import Foundation
import IOKit
import os

/// 基于 IOKit 通知的 AppleMultitouchDevice 热插拔监听器
///
/// 当外接蓝牙/USB 触控板连接、断开或休眠重连时触发 `onChange`，驱动上层延迟重建设备列表。
public final class MultitouchHotplugMonitor: @unchecked Sendable {
    private let queue: DispatchQueue
    private let onChange: @Sendable () -> Void
    private let stateLock = OSAllocatedUnfairLock(initialState: InternalState())

    private struct SendableBox<T>: @unchecked Sendable {
        let value: T
    }

    private struct InternalState: @unchecked Sendable {
        var notificationPort: IONotificationPortRef?
        var addedIterator: io_iterator_t = 0
        var removedIterator: io_iterator_t = 0
        var isRunning: Bool = false
    }

    public init(queue: DispatchQueue, onChange: @escaping @Sendable () -> Void) {
        self.queue = queue
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    @discardableResult
    public func start() -> Bool {
        stop()

        guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
            return false
        }
        IONotificationPortSetDispatchQueue(port, queue)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        var addedIter: io_iterator_t = 0
        var removedIter: io_iterator_t = 0

        let matchAdded = IOServiceMatching("AppleMultitouchDevice")
        let addStatus = IOServiceAddMatchingNotification(
            port,
            kIOFirstMatchNotification,
            matchAdded,
            { refcon, iterator in
                guard let refcon else { return }
                let monitor = Unmanaged<MultitouchHotplugMonitor>.fromOpaque(refcon).takeUnretainedValue()
                monitor.handleIterator(iterator)
            },
            refcon,
            &addedIter
        )

        let matchRemoved = IOServiceMatching("AppleMultitouchDevice")
        let removeStatus = IOServiceAddMatchingNotification(
            port,
            kIOTerminatedNotification,
            matchRemoved,
            { refcon, iterator in
                guard let refcon else { return }
                let monitor = Unmanaged<MultitouchHotplugMonitor>.fromOpaque(refcon).takeUnretainedValue()
                monitor.handleIterator(iterator)
            },
            refcon,
            &removedIter
        )

        guard addStatus == KERN_SUCCESS, removeStatus == KERN_SUCCESS else {
            if addedIter != 0 { IOObjectRelease(addedIter) }
            if removedIter != 0 { IOObjectRelease(removedIter) }
            IONotificationPortDestroy(port)
            return false
        }

        // 首次排空迭代器以布防通知（初始已有设备不触发回调）
        _ = Self.drain(addedIter)
        _ = Self.drain(removedIter)

        let portBox = SendableBox(value: port)
        let added = addedIter
        let removed = removedIter
        stateLock.withLock { state in
            state.notificationPort = portBox.value
            state.addedIterator = added
            state.removedIterator = removed
            state.isRunning = true
        }
        return true
    }

    public func stop() {
        let removed = stateLock.withLock { state -> (SendableBox<IONotificationPortRef?>, io_iterator_t, io_iterator_t) in
            let port = state.notificationPort
            let added = state.addedIterator
            let terminated = state.removedIterator
            state.notificationPort = nil
            state.addedIterator = 0
            state.removedIterator = 0
            state.isRunning = false
            return (SendableBox(value: port), added, terminated)
        }

        if removed.1 != 0 {
            IOObjectRelease(removed.1)
        }
        if removed.2 != 0 {
            IOObjectRelease(removed.2)
        }
        if let port = removed.0.value {
            IONotificationPortDestroy(port)
        }
    }

    private func handleIterator(_ iterator: io_iterator_t) {
        let count = Self.drain(iterator)
        let active = stateLock.withLock { $0.isRunning }
        if active && count > 0 {
            onChange()
        }
    }

    private static func drain(_ iterator: io_iterator_t) -> Int {
        var count = 0
        while case let service = IOIteratorNext(iterator), service != 0 {
            IOObjectRelease(service)
            count += 1
        }
        return count
    }
}
