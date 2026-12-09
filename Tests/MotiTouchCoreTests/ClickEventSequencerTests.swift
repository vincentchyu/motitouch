import XCTest

final class ClickEventSequencerTests: XCTestCase {
    func testConcurrentMouseUpWithin15msThenHapticConfirmedLeavesNoStaleSwallow() {
        var seq = ClickEventSequencer()

        // 1. 三指原地按下，进入 22ms 等待
        let downEffects = seq.handleMouseDown(decision: .deferForHaptic(gesture: .threeFingerClick), now: 10.000)
        XCTAssertEqual(downEffects, [.holdOriginal(id: 1), .scheduleTimeout(id: 1, ms: 22)])

        // 2. 3ms 内系统三指引擎并发抬起：必须吞掉（暂扣），绝不放行
        let upEffects = seq.handleMouseUp(now: 10.003)
        XCTAssertEqual(upEffects, [.swallowOriginal])
        XCTAssertEqual(seq.pending?.heldUp, true)

        // 3. 8ms 时震动确认到达：取消超时并派发三指点按；因抬起已暂扣，不应留存吞噬标记
        let hapticEffects = seq.handleHapticConfirmed(now: 10.008)
        XCTAssertEqual(hapticEffects, [
            .cancelTimeout(id: 1),
            .markPhysicalClickConsumed,
            .dispatch(.threeFingerClick)
        ])
        XCTAssertNil(seq.pending)
        XCTAssertNil(seq.swallowUpDeadline)
        XCTAssertFalse(seq.swallowDrags)

        // 4. 下一次普通左键点击与抬起：全部原样放行，不会被误吞
        let nextDown = seq.handleMouseDown(
            decision: .passthrough(lockThreeFingerDrag: false, reason: "普通点击"),
            now: 10.500
        )
        XCTAssertEqual(nextDown, [.passOriginal])
        XCTAssertEqual(seq.handleMouseUp(now: 10.550), [.passOriginal])
    }

    func testConcurrentMouseUpWithin15msThenTimeoutPassthroughRepostsDownThenUpWithoutDragLock() {
        var seq = ClickEventSequencer()

        _ = seq.handleMouseDown(decision: .deferForHaptic(gesture: .threeFingerClick), now: 20.000)
        XCTAssertEqual(seq.handleMouseUp(now: 20.002), [.swallowOriginal])

        // 22ms 超时无震动：按「按下 → 抬起」顺序成对补发，且不锁拖拽
        let timeoutEffects = seq.handleTimeout(id: 1, decision: .passthroughAndLockDrag, now: 20.022)
        XCTAssertEqual(timeoutEffects, [
            .repostHeldMouseDown(id: 1),
            .repostHeldMouseUp(id: 1)
        ])
        XCTAssertFalse(timeoutEffects.contains(.lockThreeFingerDrag))
        XCTAssertNil(seq.pending)
    }

    func testMouseUpAfter15msDuringPendingRepostsDownThenCurrentAndSwallowsOriginal() {
        var seq = ClickEventSequencer()

        _ = seq.handleMouseDown(decision: .deferForHaptic(gesture: .threeFingerClick), now: 30.000)

        // 18ms (>= 15ms) 抬起：先取消超时、再补发按下、再补发当前抬起、最后吞掉原始抬起
        let upEffects = seq.handleMouseUp(now: 30.018)
        XCTAssertEqual(upEffects, [
            .cancelTimeout(id: 1),
            .repostHeldMouseDown(id: 1),
            .repostCurrent,
            .swallowOriginal
        ])
        XCTAssertNil(seq.pending)
    }

    func testMouseDraggedDuringPendingLocksDragAndRepostsDownBeforeCurrent() {
        var seq = ClickEventSequencer()

        _ = seq.handleMouseDown(decision: .deferForHaptic(gesture: .threeFingerClick), now: 40.000)

        // 5ms 时开始拖拽：立即取消超时、锁拖拽、补发按下、补发当前拖动、吞掉原始拖动
        let dragEffects = seq.handleMouseDragged(now: 40.005)
        XCTAssertEqual(dragEffects, [
            .cancelTimeout(id: 1),
            .lockThreeFingerDrag,
            .repostHeldMouseDown(id: 1),
            .repostCurrent,
            .swallowOriginal
        ])
        XCTAssertNil(seq.pending)

        // 后续拖动与抬起均直接放行
        XCTAssertEqual(seq.handleMouseDragged(now: 40.015), [.passOriginal])
        XCTAssertEqual(seq.handleMouseUp(now: 40.200), [.passOriginal])
    }

    func testFourFingerImmediateInterceptSwallowsDragAndUpThenResetsForNextClick() {
        var seq = ClickEventSequencer()

        let downEffects = seq.handleMouseDown(
            decision: .interceptImmediately(gesture: .fourFingerClick, reason: "即时"),
            now: 50.000
        )
        XCTAssertEqual(downEffects, [
            .markPhysicalClickConsumed,
            .dispatch(.fourFingerClick),
            .swallowOriginal
        ])

        // 按住期间移动鼠标：拖动事件一并吞掉
        XCTAssertEqual(seq.handleMouseDragged(now: 50.020), [.swallowOriginal])
        // 抬起：成对吞掉并清除标记
        XCTAssertEqual(seq.handleMouseUp(now: 50.080), [.swallowOriginal])
        XCTAssertNil(seq.swallowUpDeadline)
        XCTAssertFalse(seq.swallowDrags)

        // 下一次普通点击和抬起正常放行
        XCTAssertEqual(
            seq.handleMouseDown(decision: .passthrough(lockThreeFingerDrag: false, reason: "普通点击"), now: 50.300),
            [.passOriginal]
        )
        XCTAssertEqual(seq.handleMouseUp(now: 50.350), [.passOriginal])
    }

    func testSwallowUpFlagExpiresAfterTwoSecondsWhenMouseUpLost() {
        var seq = ClickEventSequencer()

        _ = seq.handleMouseDown(
            decision: .interceptImmediately(gesture: .fourFingerClick, reason: "即时"),
            now: 60.000
        )
        XCTAssertNotNil(seq.swallowUpDeadline)

        // 模拟抬起丢失，2.5 秒后才收到一次正常抬起：已过期，应放行
        let lateUp = seq.handleMouseUp(now: 62.500)
        XCTAssertEqual(lateUp, [.passOriginal])
        XCTAssertNil(seq.swallowUpDeadline)
        XCTAssertFalse(seq.swallowDrags)
    }

    func testDebounceWithin120msDispatchesOnlyOnceAndStaleTimeoutReturnsEmpty() {
        var seq = ClickEventSequencer()

        // 第一次暂扣并震动确认
        _ = seq.handleMouseDown(decision: .deferForHaptic(gesture: .threeFingerClick), now: 70.000)
        let firstConfirm = seq.handleHapticConfirmed(now: 70.006)
        XCTAssertEqual(firstConfirm, [
            .cancelTimeout(id: 1),
            .markPhysicalClickConsumed,
            .dispatch(.threeFingerClick)
        ])

        // 过期的 timeout id=1 返回空
        XCTAssertEqual(seq.handleTimeout(id: 1, decision: .passthroughAndLockDrag, now: 70.022), [])
        // 无 pending 时再次震动确认返回空
        XCTAssertEqual(seq.handleHapticConfirmed(now: 70.030), [])

        // 60ms 内 (< 120ms) 再次暂扣并震动确认：只取消超时，不重复派发
        _ = seq.handleMouseDown(decision: .deferForHaptic(gesture: .threeFingerClick), now: 70.050)
        let secondConfirm = seq.handleHapticConfirmed(now: 70.056)
        XCTAssertEqual(secondConfirm, [.cancelTimeout(id: 2)])

        // 释放压力并在 >= 120ms 后可通过门禁
        seq.handlePressureReleased()
        XCTAssertTrue(seq.canClaimDispatch(now: 70.200))
        XCTAssertTrue(seq.claimDispatch(now: 70.200))
        XCTAssertFalse(seq.claimDispatch(now: 70.250))
    }

    func testTimeoutInterceptAndPassthroughWithoutHeldUpAndReentrantMouseDown() {
        var seq = ClickEventSequencer()

        // 1. 超时静态重压确认（无并发抬起）：派发并设置吞抬起标记
        _ = seq.handleMouseDown(decision: .deferForHaptic(gesture: .threeFingerClick), now: 80.000)
        let interceptTimeout = seq.handleTimeout(id: 1, decision: .intercept(reason: "静态重压确认"), now: 80.022)
        XCTAssertEqual(interceptTimeout, [
            .markPhysicalClickConsumed,
            .dispatch(.threeFingerClick)
        ])
        XCTAssertNotNil(seq.swallowUpDeadline)
        XCTAssertEqual(seq.handleMouseUp(now: 80.050), [.swallowOriginal])
        seq.handlePressureReleased()

        // 2. 超时无震动放行（无并发抬起）：锁拖拽并补发按下
        _ = seq.handleMouseDown(decision: .deferForHaptic(gesture: .threeFingerClick), now: 81.000)
        let passthroughTimeout = seq.handleTimeout(id: 2, decision: .passthroughAndLockDrag, now: 81.022)
        XCTAssertEqual(passthroughTimeout, [
            .lockThreeFingerDrag,
            .repostHeldMouseDown(id: 2)
        ])

        // 3. 异常重入（已有带并发抬起的 pending 时又来了新的 mouseDown）：先补发旧的按下+抬起
        _ = seq.handleMouseDown(decision: .deferForHaptic(gesture: .threeFingerClick), now: 82.000)
        _ = seq.handleMouseUp(now: 82.002)
        let reentrant = seq.handleMouseDown(
            decision: .passthrough(lockThreeFingerDrag: true, reason: "拖拽滑动中"),
            now: 82.010
        )
        XCTAssertEqual(reentrant, [
            .cancelTimeout(id: 3),
            .repostHeldMouseDown(id: 3),
            .repostHeldMouseUp(id: 3),
            .lockThreeFingerDrag,
            .passOriginal
        ])
    }
}
