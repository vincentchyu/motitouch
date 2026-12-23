import XCTest

final class MultiDeviceGestureEngineTests: XCTestCase {
    private let deviceA: UInt64 = 0x1001
    private let deviceB: UInt64 = 0x2002

    func testDeviceBEmptyFrameDoesNotInterruptDeviceAThreeFingerMerge() {
        let engine = MultiDeviceGestureEngine()

        // 设备 A 三指张开
        let startA = TouchFrame(
            timestamp: 1.00,
            points: [
                TouchPoint(id: 1, x: 0.20, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 2, x: 0.50, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 3, x: 0.80, y: 0.50, size: 1.0, phase: .touching)
            ]
        )
        let step1 = engine.process(deviceID: deviceA, frame: startA)
        XCTAssertNil(step1.triggeredGesture)
        XCTAssertEqual(step1.snapshot.activeCount, 3)

        // 中途设备 B 上报空帧：不得清掉设备 A 的状态或快照
        let emptyB = engine.process(deviceID: deviceB, frame: TouchFrame(timestamp: 1.03, points: []))
        XCTAssertNil(emptyB.triggeredGesture)
        XCTAssertEqual(emptyB.snapshot.activeCount, 3)

        // 设备 A 三指平行向内收拢：正常触发三指合并
        let mergeA = TouchFrame(
            timestamp: 1.06,
            points: [
                TouchPoint(id: 1, x: 0.44, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 2, x: 0.50, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 3, x: 0.56, y: 0.50, size: 1.0, phase: .touching)
            ]
        )
        let step3 = engine.process(deviceID: deviceA, frame: mergeA)
        XCTAssertEqual(step3.triggeredGesture, .threeFingerMerge)
        XCTAssertTrue(step3.snapshot.isThreeFingerMergeInteractionActive)

        // 设备 A 全部抬指：透传 didEndThreeFingerMergeCycle
        let releaseA = engine.process(deviceID: deviceA, frame: TouchFrame(timestamp: 1.12, points: []))
        XCTAssertTrue(releaseA.didEndThreeFingerMergeCycle)
        XCTAssertFalse(releaseA.snapshot.isThreeFingerMergeInteractionActive)
    }

    func testSecondaryDevicePalmDoesNotPollutePrimarySnapshotAndFallsBackOnRelease() {
        let engine = MultiDeviceGestureEngine()

        // 设备 A 三指接触成为主设备
        let stepA = engine.process(deviceID: deviceA, frame: TouchFrame(
            timestamp: 2.00,
            points: [
                TouchPoint(id: 1, x: 0.30, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 2, x: 0.50, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 3, x: 0.70, y: 0.50, size: 1.0, phase: .touching)
            ]
        ))
        XCTAssertEqual(stepA.snapshot.activeCount, 3)

        // 设备 B 误碰 1 指：对外发布的主快照仍保持设备 A 的 3 指
        let stepB = engine.process(deviceID: deviceB, frame: TouchFrame(
            timestamp: 2.02,
            points: [
                TouchPoint(id: 9, x: 0.50, y: 0.50, size: 1.0, phase: .touching)
            ]
        ))
        XCTAssertEqual(stepB.snapshot.activeCount, 3)

        // 设备 A 全部抬指后，主快照自动切换到仍有触点的设备 B（1 指）
        let releaseA = engine.process(deviceID: deviceA, frame: TouchFrame(timestamp: 2.05, points: []))
        XCTAssertEqual(releaseA.snapshot.activeCount, 1)

        // 设备 B 抬指后，主快照归零
        let releaseB = engine.process(deviceID: deviceB, frame: TouchFrame(timestamp: 2.08, points: []))
        XCTAssertEqual(releaseB.snapshot.activeCount, 0)
        XCTAssertEqual(engine.publishedSnapshot.activeCount, 0)
    }

    func testMarkPhysicalClickConsumedSuppressesPrimaryDeviceTap() {
        let engine = MultiDeviceGestureEngine()

        _ = engine.process(deviceID: deviceA, frame: TouchFrame(
            timestamp: 3.00,
            points: [
                TouchPoint(id: 1, x: 0.30, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 2, x: 0.50, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 3, x: 0.70, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 4, x: 0.85, y: 0.50, size: 1.0, phase: .touching)
            ]
        ))

        engine.markPhysicalClickConsumed()

        // 80ms 后抬指，因已被物理点按消费，不得再触发四指轻触
        let release = engine.process(deviceID: deviceA, frame: TouchFrame(timestamp: 3.08, points: []))
        XCTAssertNil(release.triggeredGesture)
    }

    func testResetClearsAllDevicesAndPublishedSnapshot() {
        let engine = MultiDeviceGestureEngine()

        // 无主设备时标记消费不应崩溃
        engine.markPhysicalClickConsumed()

        _ = engine.process(deviceID: deviceA, frame: TouchFrame(
            timestamp: 4.00,
            points: [
                TouchPoint(id: 1, x: 0.20, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 2, x: 0.50, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 3, x: 0.80, y: 0.50, size: 1.0, phase: .touching)
            ]
        ))
        XCTAssertEqual(engine.publishedSnapshot.activeCount, 3)

        engine.reset()
        XCTAssertEqual(engine.publishedSnapshot, .empty)
    }

    func testUpdateThresholdsAppliesToExistingAndFutureDevices() {
        let engine = MultiDeviceGestureEngine()

        // 先让设备 A 建立状态机
        _ = engine.process(deviceID: deviceA, frame: TouchFrame(timestamp: 5.00, points: []))

        // 收紧轻触最大耗时至 0.05s
        var custom = GestureThresholds.default
        custom.tapMaxDuration = 0.05
        engine.updateThresholds(custom)

        // 已有设备 A：0.08s 轻触应被拒绝
        _ = engine.process(deviceID: deviceA, frame: TouchFrame(
            timestamp: 5.10,
            points: [
                TouchPoint(id: 1, x: 0.30, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 2, x: 0.50, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 3, x: 0.70, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 4, x: 0.85, y: 0.50, size: 1.0, phase: .touching)
            ]
        ))
        XCTAssertNil(engine.process(deviceID: deviceA, frame: TouchFrame(timestamp: 5.18, points: [])).triggeredGesture)

        // 新设备 B：同样继承 0.05s 阈值，0.08s 被拒绝，0.03s 通过
        _ = engine.process(deviceID: deviceB, frame: TouchFrame(
            timestamp: 5.30,
            points: [
                TouchPoint(id: 1, x: 0.30, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 2, x: 0.50, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 3, x: 0.70, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 4, x: 0.85, y: 0.50, size: 1.0, phase: .touching)
            ]
        ))
        XCTAssertNil(engine.process(deviceID: deviceB, frame: TouchFrame(timestamp: 5.38, points: [])).triggeredGesture)

        _ = engine.process(deviceID: deviceB, frame: TouchFrame(
            timestamp: 5.50,
            points: [
                TouchPoint(id: 1, x: 0.30, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 2, x: 0.50, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 3, x: 0.70, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 4, x: 0.85, y: 0.50, size: 1.0, phase: .touching)
            ]
        ))
        XCTAssertEqual(engine.process(deviceID: deviceB, frame: TouchFrame(timestamp: 5.53, points: [])).triggeredGesture, .fourFingerTap)
    }

    func testMultiDevicePropagatesThreeFingerDragLockOnceWithoutCrossDevicePolluting() {
        let engine = MultiDeviceGestureEngine()

        // 设备 A 三指平放
        let start = engine.process(deviceID: deviceA, frame: TouchFrame(
            timestamp: 6.00,
            points: [
                TouchPoint(id: 1, x: 0.25, y: 0.40, size: 1.0, phase: .touching),
                TouchPoint(id: 2, x: 0.35, y: 0.46, size: 1.0, phase: .touching),
                TouchPoint(id: 3, x: 0.45, y: 0.40, size: 1.0, phase: .touching)
            ]
        ))
        XCTAssertFalse(start.didEnterThreeFingerDragLock)

        // 中间穿插设备 B 空帧：不得影响设备 A 主快照与拖拽锁定判定
        let emptyB = engine.process(deviceID: deviceB, frame: TouchFrame(timestamp: 6.02, points: []))
        XCTAssertFalse(emptyB.didEnterThreeFingerDragLock)
        XCTAssertEqual(emptyB.snapshot.activeCount, 3)

        // 设备 A 首次进入三指拖拽锁定：透传 true
        let lock = engine.process(deviceID: deviceA, frame: TouchFrame(
            timestamp: 6.06,
            points: [
                TouchPoint(id: 1, x: 0.35, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 2, x: 0.45, y: 0.56, size: 1.0, phase: .touching),
                TouchPoint(id: 3, x: 0.55, y: 0.50, size: 1.0, phase: .touching)
            ]
        ))
        XCTAssertTrue(lock.didEnterThreeFingerDragLock)
        XCTAssertFalse(lock.snapshot.isThreeFingerMergeInteractionActive)

        // 持续拖拽帧不再重复上报
        let keepDragging = engine.process(deviceID: deviceA, frame: TouchFrame(
            timestamp: 6.12,
            points: [
                TouchPoint(id: 1, x: 0.50, y: 0.60, size: 1.0, phase: .touching),
                TouchPoint(id: 2, x: 0.60, y: 0.66, size: 1.0, phase: .touching),
                TouchPoint(id: 3, x: 0.70, y: 0.60, size: 1.0, phase: .touching)
            ]
        ))
        XCTAssertFalse(keepDragging.didEnterThreeFingerDragLock)
    }
}
