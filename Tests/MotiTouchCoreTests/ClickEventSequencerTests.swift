import XCTest

final class ClickEventSequencerTests: XCTestCase {
    func testInterceptDispatchesAndSwallowsDownDragAndUp() {
        var seq = ClickEventSequencer()

        XCTAssertEqual(
            seq.handleMouseDown(activeFingerCount: 4, actionIsActive: true, now: 10.0),
            [.markPhysicalClickConsumed, .dispatch(.fourFingerClick), .swallowOriginal]
        )
        XCTAssertEqual(seq.handleMouseDragged(), [.swallowOriginal])
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])

        // 吞噬标记只对这一次按压有效
        XCTAssertEqual(seq.handleMouseDragged(), [.passOriginal])
        XCTAssertEqual(seq.handleMouseUp(), [.passOriginal])
    }

    func testInactiveActionOrOtherFingerCountsPassThrough() {
        var seq = ClickEventSequencer()

        XCTAssertEqual(
            seq.handleMouseDown(activeFingerCount: 4, actionIsActive: false, now: 20.0),
            [.passOriginal]
        )
        for fingers in [0, 1, 2, 3, 5] {
            XCTAssertEqual(
                seq.handleMouseDown(activeFingerCount: fingers, actionIsActive: true, now: 21.0),
                [.passOriginal]
            )
            XCTAssertEqual(seq.handleMouseDragged(), [.passOriginal])
            XCTAssertEqual(seq.handleMouseUp(), [.passOriginal])
        }
    }

    func testDebounceSuppressesDuplicateDispatchButMarksConsumedAndSwallows() {
        var seq = ClickEventSequencer()

        _ = seq.handleMouseDown(activeFingerCount: 4, actionIsActive: true, now: 30.0)
        _ = seq.handleMouseUp()

        // 120ms 防抖窗口内（30.05 与 30.119）仅抑制派发，仍标记周期已消费并吞噬
        XCTAssertEqual(
            seq.handleMouseDown(activeFingerCount: 4, actionIsActive: true, now: 30.05),
            [.markPhysicalClickConsumed, .swallowOriginal]
        )
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])

        XCTAssertEqual(
            seq.handleMouseDown(activeFingerCount: 4, actionIsActive: true, now: 30.119),
            [.markPhysicalClickConsumed, .swallowOriginal]
        )
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])

        // 达到/超过 120ms 防抖间隔后再次允许派发
        XCTAssertEqual(
            seq.handleMouseDown(activeFingerCount: 4, actionIsActive: true, now: 30.12),
            [.markPhysicalClickConsumed, .dispatch(.fourFingerClick), .swallowOriginal]
        )
    }

    func testLongPressStillSwallowsMatchingMouseUp() {
        var seq = ClickEventSequencer()

        _ = seq.handleMouseDown(activeFingerCount: 4, actionIsActive: true, now: 40.0)
        // 长按很久后松开，被吞掉的按下必须与抬起配对，不能漏出孤立抬起
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])
    }

    func testLostMouseUpDoesNotAffectNextClick() {
        var seq = ClickEventSequencer()

        _ = seq.handleMouseDown(activeFingerCount: 4, actionIsActive: true, now: 45.0)
        // 抬起丢失；下一次普通点击的按下会重置吞噬状态
        XCTAssertEqual(seq.handleMouseDown(activeFingerCount: 1, actionIsActive: true, now: 47.0), [.passOriginal])
        XCTAssertEqual(seq.handleMouseUp(), [.passOriginal])
    }

    func testNewMouseDownReplacesStaleSwallowFlags() {
        var seq = ClickEventSequencer()

        _ = seq.handleMouseDown(activeFingerCount: 4, actionIsActive: true, now: 50.0)
        XCTAssertEqual(seq.handleMouseDown(activeFingerCount: 2, actionIsActive: true, now: 50.5), [.passOriginal])
        XCTAssertEqual(seq.handleMouseDragged(), [.passOriginal])
        XCTAssertEqual(seq.handleMouseUp(), [.passOriginal])
    }

    func testTipTapSuppressionSwallowsAccompanyingClickWithoutMarkingPhysicalClickConsumed() {
        var seq = ClickEventSequencer()
        seq.recordTipTapTriggered(at: 60.0)

        // 200ms 窗口内（60.05 与 60.20）仅吞噬伴生点击，不能标记 .markPhysicalClickConsumed
        XCTAssertEqual(
            seq.handleMouseDown(activeFingerCount: 1, actionIsActive: true, now: 60.05),
            [.swallowOriginal]
        )
        XCTAssertEqual(seq.handleMouseDragged(), [.swallowOriginal])
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])

        XCTAssertEqual(
            seq.handleMouseDown(activeFingerCount: 2, actionIsActive: false, now: 60.20),
            [.swallowOriginal]
        )
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])

        // 超过 200ms 后恢复放行普通左键点击
        XCTAssertEqual(
            seq.handleMouseDown(activeFingerCount: 1, actionIsActive: true, now: 60.201),
            [.passOriginal]
        )
        XCTAssertEqual(seq.handleMouseUp(), [.passOriginal])
    }

    func testFourFingerClickStillTakesPrecedenceDuringTipTapSuppressionWindow() {
        var seq = ClickEventSequencer()
        seq.recordTipTapTriggered(at: 70.0)

        XCTAssertEqual(
            seq.handleMouseDown(activeFingerCount: 4, actionIsActive: true, now: 70.05),
            [.markPhysicalClickConsumed, .dispatch(.fourFingerClick), .swallowOriginal]
        )
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])
    }
}
