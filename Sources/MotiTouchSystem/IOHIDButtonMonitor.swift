import Foundation
import IOKit.hid
import os

/// 基于 IOKit HID 的 Apple 触控板硬件物理按键监测器
/// 采用逐设备独立打开模式，自动跳过被第三方驱动（如 Karabiner）独占的键盘设备，
/// 同时完整兼容内建触控板（vid=0x05AC）与外接蓝牙 Magic Trackpad（vid=0x004C）
public final class IOHIDButtonMonitor: @unchecked Sendable {
    private struct SendableBox<T>: @unchecked Sendable {
        let value: T
    }

    private struct InternalState: @unchecked Sendable {
        var manager: IOHIDManager?
        var openedDevices: [ObjectIdentifier: IOHIDDevice] = [:]
        var openedDeviceNames: [ObjectIdentifier: String] = [:]
        var isHardwareButtonPressed: Bool = false
        var lastPressTimestamp: CFAbsoluteTime = 0
        var lastOpenStatus: IOReturn = kIOReturnSuccess
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: InternalState())

    public init() {}

    deinit {
        stop()
    }

    /// 只要成功打开至少 1 台 Apple 触控板即视为运行中
    public var isRunning: Bool {
        stateLock.withLock { !$0.openedDevices.isEmpty }
    }

    /// 当前已成功挂载监听的触控板设备名称列表
    public var openedDeviceNames: [String] {
        stateLock.withLock { Array($0.openedDeviceNames.values).sorted() }
    }

    public var lastOpenStatusHex: String {
        let status = stateLock.withLock { $0.lastOpenStatus }
        return String(format: "0x%08x", UInt32(bitPattern: status))
    }

    /// 启动逐设备独立打开与热插拔监测
    @discardableResult
    public func start() -> Bool {
        stop()

        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [String: Any] = [
            kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
            kIOHIDDeviceUsageKey: kHIDUsage_GD_Mouse
        ]
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(
            manager,
            { context, _, _, device in
                guard let context else { return }
                let monitor = Unmanaged<IOHIDButtonMonitor>.fromOpaque(context).takeUnretainedValue()
                monitor.tryOpenTrackpadDevice(device)
            },
            context
        )
        IOHIDManagerRegisterDeviceRemovalCallback(
            manager,
            { context, _, _, device in
                guard let context else { return }
                let monitor = Unmanaged<IOHIDButtonMonitor>.fromOpaque(context).takeUnretainedValue()
                monitor.handleDeviceRemoved(device)
            },
            context
        )

        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)

        let managerBox = SendableBox(value: manager)
        stateLock.withLock { state in
            state.manager = managerBox.value
            state.lastOpenStatus = kIOReturnSuccess
        }

        if let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> {
            for device in devices {
                tryOpenTrackpadDevice(device)
            }
        }

        return isRunning
    }

    /// 停止全部设备监听并释放管理器
    public func stop() {
        let removed = stateLock.withLock { state -> (SendableBox<IOHIDManager?>, [SendableBox<IOHIDDevice>]) in
            let manager = state.manager
            let devices = Array(state.openedDevices.values).map { SendableBox(value: $0) }
            state.manager = nil
            state.openedDevices.removeAll()
            state.openedDeviceNames.removeAll()
            state.isHardwareButtonPressed = false
            state.lastPressTimestamp = 0
            return (SendableBox(value: manager), devices)
        }

        for deviceBox in removed.1 {
            let device = deviceBox.value
            IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        }

        if let manager = removed.0.value {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
    }

    /// 供事件拦截器查询的完整硬件按键快照
    public func currentSnapshot(within windowSeconds: Double = 0.12) -> (isRunning: Bool, isPressed: Bool, hasRecentPress: Bool, openStatus: Int32) {
        let now = CFAbsoluteTimeGetCurrent()
        return stateLock.withLock { state in
            let running = !state.openedDevices.isEmpty
            let recent = state.isHardwareButtonPressed || (now - state.lastPressTimestamp) < windowSeconds
            return (running, state.isHardwareButtonPressed, recent, state.lastOpenStatus)
        }
    }

    private func tryOpenTrackpadDevice(_ device: IOHIDDevice) {
        let vid = IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? Int ?? 0
        let product = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? ""

        // 精准过滤 Apple 内建与外接蓝牙触控板，自动排除 Keychron K3 等第三方或键盘设备
        let isAppleVendor = (vid == 0x05AC || vid == 0x004C)
        let isTrackpad = product.localizedCaseInsensitiveContains("trackpad")
        guard isAppleVendor && isTrackpad else {
            return
        }

        let key = ObjectIdentifier(device)
        let alreadyOpened = stateLock.withLock { $0.openedDevices[key] != nil }
        guard !alreadyOpened else { return }

        let result = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard result == kIOReturnSuccess else {
            stateLock.withLock { state in
                if state.openedDevices.isEmpty {
                    state.lastOpenStatus = result
                }
            }
            return
        }

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDDeviceRegisterInputValueCallback(
            device,
            { context, _, _, value in
                guard let context else { return }
                let monitor = Unmanaged<IOHIDButtonMonitor>.fromOpaque(context).takeUnretainedValue()
                monitor.handleInputValue(value)
            },
            context
        )

        let deviceBox = SendableBox(value: device)
        let name = product.isEmpty ? "Apple Trackpad" : product
        stateLock.withLock { state in
            state.openedDevices[key] = deviceBox.value
            state.openedDeviceNames[key] = name
            state.lastOpenStatus = kIOReturnSuccess
        }
    }

    private func handleDeviceRemoved(_ device: IOHIDDevice) {
        let key = ObjectIdentifier(device)
        let removed = stateLock.withLock { state -> SendableBox<IOHIDDevice?> in
            let dev = state.openedDevices.removeValue(forKey: key)
            state.openedDeviceNames.removeValue(forKey: key)
            if state.openedDevices.isEmpty {
                state.isHardwareButtonPressed = false
            }
            return SendableBox(value: dev)
        }

        if let dev = removed.value {
            IOHIDDeviceUnscheduleFromRunLoop(dev, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDDeviceClose(dev, IOOptionBits(kIOHIDOptionsTypeNone))
        }
    }

    private func handleInputValue(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        let usagePage = IOHIDElementGetUsagePage(element)
        let usage = IOHIDElementGetUsage(element)

        // 识别按钮页主键 (0x09 / 0x01) 或 Apple Force Touch 私有按压开关 (0xFF00 / 0x0C)
        let isStandardButton = (usagePage == UInt32(kHIDPage_Button) && usage == 1)
        let isApplePrivateButton = (usagePage == 0xFF00 && usage == 0x0C)
        guard isStandardButton || isApplePrivateButton else {
            return
        }

        let pressed = IOHIDValueGetIntegerValue(value) != 0
        let now = CFAbsoluteTimeGetCurrent()
        stateLock.withLock { state in
            state.isHardwareButtonPressed = pressed
            if pressed {
                state.lastPressTimestamp = now
            }
        }
    }
}
