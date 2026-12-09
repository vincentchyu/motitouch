import Foundation

/// 多触控板设备独立手势引擎（按 deviceID 隔离状态机，避免内建与蓝牙触控板帧互相污染）
///
/// 非线程安全，须由调用方加锁访问。
public final class MultiDeviceGestureEngine: @unchecked Sendable {
    private var machines: [UInt64: GestureStateMachine] = [:]
    private var latestSnapshots: [UInt64: ActiveTouchSnapshot] = [:]
    private var primaryDeviceID: UInt64?
    private var thresholds: GestureThresholds

    public init(thresholds: GestureThresholds = .default) {
        self.thresholds = thresholds
    }

    /// 当前主活跃设备的最新快照（供物理点按裁决与诊断雷达读取）
    public var publishedSnapshot: ActiveTouchSnapshot {
        if let primary = primaryDeviceID, let snapshot = latestSnapshots[primary] {
            return snapshot
        }
        return .empty
    }

    /// 更新所有已创建状态机的手势阈值（后续新接入设备同步继承）
    public func updateThresholds(_ newThresholds: GestureThresholds) {
        thresholds = newThresholds
        for machine in machines.values {
            machine.updateThresholds(newThresholds)
        }
    }

    /// 处理指定设备的单帧触控数据
    ///
    /// 返回的 `triggeredGesture` 为本设备本帧触发的手势；`snapshot` 为全局发布的主设备快照。
    public func process(deviceID: UInt64, frame: TouchFrame) -> StateMachineStepResult {
        let machine: GestureStateMachine
        if let existing = machines[deviceID] {
            machine = existing
        } else {
            let created = GestureStateMachine(thresholds: thresholds)
            machines[deviceID] = created
            machine = created
        }

        let step = machine.process(frame: frame)
        latestSnapshots[deviceID] = step.snapshot

        if primaryDeviceID == nil && step.snapshot.activeCount > 0 {
            primaryDeviceID = deviceID
        } else if primaryDeviceID == deviceID && step.snapshot.activeCount == 0 {
            // 主设备全部抬指后，若另一台设备仍有活跃触点则切换过去，否则归空
            if let fallback = latestSnapshots.first(where: { $0.key != deviceID && $0.value.activeCount > 0 }) {
                primaryDeviceID = fallback.key
            } else {
                primaryDeviceID = nil
            }
        }

        return StateMachineStepResult(
            triggeredGesture: step.triggeredGesture,
            snapshot: publishedSnapshot
        )
    }

    /// 标记主设备当前触摸周期已被物理点按消费，抬指时禁止重复触发轻触
    public func markPhysicalClickConsumed() {
        guard let primary = primaryDeviceID, let machine = machines[primary] else { return }
        machine.markPhysicalClickConsumed()
    }

    /// 标记主设备已进入系统三指拖拽态，并返回最新主设备快照
    @discardableResult
    public func markSystemThreeFingerDragDetected() -> ActiveTouchSnapshot {
        guard let primary = primaryDeviceID, let machine = machines[primary] else {
            return publishedSnapshot
        }
        machine.markSystemThreeFingerDragDetected()
        let updated = machine.latestSnapshot
        latestSnapshots[primary] = updated
        return updated
    }

    /// 重置全部设备状态（休眠唤醒或热插拔重建时调用）
    public func reset() {
        machines.removeAll(keepingCapacity: false)
        latestSnapshots.removeAll(keepingCapacity: false)
        primaryDeviceID = nil
    }
}
