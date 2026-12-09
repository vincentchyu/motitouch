import XCTest

final class PhysicalClickArbiterTests: XCTestCase {
    private func makeSnapshot(
        fingers: Int,
        density: Double = 1.40,
        displacement: Double = 0.003,
        isDragging: Bool = false
    ) -> ActiveTouchSnapshot {
        let points = (0..<fingers).map { idx in
            TouchPoint(
                id: Int32(idx + 1),
                x: 0.25 + Double(idx) * 0.18,
                y: 0.50,
                size: 1.0,
                density: density,
                phase: .touching
            )
        }
        return ActiveTouchSnapshot(
            timestamp: 10.0,
            activePoints: points,
            isThreeFingerDragging: isDragging,
            maxFingerDisplacement: displacement
        )
    }

    func testMouseDownPassthroughWhenFingerCountNotThreeOrFourOrActionInactive() {
        let twoFingers = makeSnapshot(fingers: 2)
        XCTAssertEqual(
            PhysicalClickArbiter.evaluateMouseDown(snapshot: twoFingers, actionIsActive: true, hasPhysicalSignal: true),
            .passthrough(lockThreeFingerDrag: false, reason: "非目标手势或未启用")
        )

        let threeFingers = makeSnapshot(fingers: 3)
        XCTAssertEqual(
            PhysicalClickArbiter.evaluateMouseDown(snapshot: threeFingers, actionIsActive: false, hasPhysicalSignal: true),
            .passthrough(lockThreeFingerDrag: false, reason: "非目标手势或未启用")
        )
    }

    func testFourFingerMouseDownAlwaysInterceptsImmediately() {
        // 即使后台无 stage=1 / hidBtn，因系统无四指拖拽，4 指也应 0ms 即时拦截
        let fourFingers = makeSnapshot(fingers: 4, density: 1.55, displacement: 0.004)
        XCTAssertEqual(
            PhysicalClickArbiter.evaluateMouseDown(snapshot: fourFingers, actionIsActive: true, hasPhysicalSignal: false),
            .interceptImmediately(gesture: .fourFingerClick, reason: "即时")
        )
    }

    func testThreeFingerMouseDownBranchesForDragImmediateAndDeferred() {
        // 1. 已处于拖拽锁定 -> 立即放行并锁拖拽
        let lockedDrag = makeSnapshot(fingers: 3, displacement: 0.005, isDragging: true)
        XCTAssertEqual(
            PhysicalClickArbiter.evaluateMouseDown(snapshot: lockedDrag, actionIsActive: true, hasPhysicalSignal: true),
            .passthrough(lockThreeFingerDrag: true, reason: "拖拽滑动中")
        )

        // 2. 位移超限 (> 0.022) -> 立即放行并锁拖拽
        let movingDrag = makeSnapshot(fingers: 3, displacement: 0.025, isDragging: false)
        XCTAssertEqual(
            PhysicalClickArbiter.evaluateMouseDown(snapshot: movingDrag, actionIsActive: true, hasPhysicalSignal: false),
            .passthrough(lockThreeFingerDrag: true, reason: "拖拽滑动中")
        )

        // 3. 原地且已有硬件信号 -> 即时拦截
        let stationaryPressed = makeSnapshot(fingers: 3, displacement: 0.003, isDragging: false)
        XCTAssertEqual(
            PhysicalClickArbiter.evaluateMouseDown(snapshot: stationaryPressed, actionIsActive: true, hasPhysicalSignal: true),
            .interceptImmediately(gesture: .threeFingerClick, reason: "即时")
        )

        // 4. 原地但尚无硬件信号 -> 进入 22ms 等待裁决
        XCTAssertEqual(
            PhysicalClickArbiter.evaluateMouseDown(snapshot: stationaryPressed, actionIsActive: true, hasPhysicalSignal: false),
            .deferForHaptic(gesture: .threeFingerClick)
        )
    }

    func testConcurrentMouseUpWithin15msIsIgnoredToProtectPendingClick() {
        // 实机日志 0ms 并发 leftMouseUp -> 忽略，保留 pendingClick 等 1~10ms 震动
        XCTAssertEqual(PhysicalClickArbiter.evaluateMouseUpWhilePending(elapsedMs: 0.0), .ignoreConcurrentUp)
        XCTAssertEqual(PhysicalClickArbiter.evaluateMouseUpWhilePending(elapsedMs: 14.9), .ignoreConcurrentUp)

        // >= 15ms 抬指 -> 放行但不锁拖拽
        XCTAssertEqual(PhysicalClickArbiter.evaluateMouseUpWhilePending(elapsedMs: 15.0), .passthroughWithoutDragLock)
        XCTAssertEqual(PhysicalClickArbiter.evaluateMouseUpWhilePending(elapsedMs: 19.0), .passthroughWithoutDragLock)
    }

    func testTimeoutArbitrationForHardwareHeavyPressAndLightTouch() {
        let stationary = makeSnapshot(fingers: 3, density: 1.55, displacement: 0.003, isDragging: false)

        // 1. 硬件按键/震动补到 -> 硬件确认
        XCTAssertEqual(
            PhysicalClickArbiter.evaluateTimeout(
                pendingDensity: 1.40,
                pendingDisplacement: 0.003,
                currentSnapshot: stationary,
                hasPhysicalSignal: true
            ),
            .intercept(reason: "22ms 硬件确认")
        )

        // 2. 外部软件收不到 stage=1，但静止且压力密度 >= 1.58 (实测 1.71~1.78) -> 静态重压兜底
        let heavyStatic = makeSnapshot(fingers: 3, density: 1.72, displacement: 0.003, isDragging: false)
        XCTAssertEqual(
            PhysicalClickArbiter.evaluateTimeout(
                pendingDensity: 1.71,
                pendingDisplacement: 0.002,
                currentSnapshot: heavyStatic,
                hasPhysicalSignal: false
            ),
            .intercept(reason: "静态重压确认")
        )

        // 3. 轻放或三指拖拽 (实测 1.11~1.49) -> 放行并锁拖拽
        let lightTouch = makeSnapshot(fingers: 3, density: 1.47, displacement: 0.005, isDragging: false)
        XCTAssertEqual(
            PhysicalClickArbiter.evaluateTimeout(
                pendingDensity: 1.45,
                pendingDisplacement: 0.005,
                currentSnapshot: lightTouch,
                hasPhysicalSignal: false
            ),
            .passthroughAndLockDrag
        )

        // 4. 虽密度高但已产生明显位移 (> 0.012) 或已进入拖拽锁 -> 不误拦截，放行拖拽
        let heavyMoving = makeSnapshot(fingers: 3, density: 1.72, displacement: 0.015, isDragging: false)
        XCTAssertEqual(
            PhysicalClickArbiter.evaluateTimeout(
                pendingDensity: 1.72,
                pendingDisplacement: 0.003,
                currentSnapshot: heavyMoving,
                hasPhysicalSignal: false
            ),
            .passthroughAndLockDrag
        )
    }

    func testPhysicalClickDebounceAndSingleCycleGuard() {
        XCTAssertFalse(PhysicalClickArbiter.canDispatchClick(now: 10.05, lastDispatchTime: 10.00, alreadyConsumed: false))
        XCTAssertFalse(PhysicalClickArbiter.canDispatchClick(now: 10.20, lastDispatchTime: 10.00, alreadyConsumed: true))
        XCTAssertTrue(PhysicalClickArbiter.canDispatchClick(now: 10.121, lastDispatchTime: 10.00, alreadyConsumed: false))
    }
}
