import Foundation
import Observation

/// 高频触控雷达专用状态仓：仅在诊断视图可见时按需订阅限频帧（30fps）
@MainActor
@Observable
public final class TouchMonitorStore {
    public private(set) var snapshot: ActiveTouchSnapshot = .empty
    public private(set) var isSubscribed: Bool = false

    private weak var deviceManager: MultitouchDeviceManager?

    public init(deviceManager: MultitouchDeviceManager) {
        self.deviceManager = deviceManager
    }

    public func startMonitoring() {
        guard !isSubscribed else { return }
        isSubscribed = true
        deviceManager?.setDryRunInSelfApp(true)
        deviceManager?.setDiagnosticHandler { [weak self] newSnapshot in
            Task { @MainActor [weak self] in
                self?.snapshot = newSnapshot
            }
        }
    }

    public func stopMonitoring() {
        guard isSubscribed else { return }
        isSubscribed = false
        deviceManager?.setDryRunInSelfApp(false)
        deviceManager?.setDiagnosticHandler(nil)
        snapshot = .empty
    }
}
