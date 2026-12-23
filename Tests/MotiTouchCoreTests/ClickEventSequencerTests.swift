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

    func testTipTapSuppressionSwallowsAccompanyingLeftAndRightClicksWithoutConsumingPhysicalClick() {
        var seq = ClickEventSequencer()
        seq.recordTipTapTriggered(at: 60.0)

        // 250ms 窗口内（60.05 与 60.25）同时吞噬左键与右键伴生点击，且不能标记 .markPhysicalClickConsumed
        XCTAssertEqual(
            seq.handleMouseDown(activeFingerCount: 1, actionIsActive: true, now: 60.05),
            [.swallowOriginal]
        )
        XCTAssertEqual(seq.handleMouseDragged(), [.swallowOriginal])
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])

        XCTAssertEqual(
            seq.handleRightMouseDown(tipTapInteractionActive: false, tipTapActionActive: true, now: 60.12),
            [.swallowOriginal]
        )
        XCTAssertEqual(seq.handleRightMouseDragged(), [.swallowOriginal])
        XCTAssertEqual(seq.handleRightMouseUp(), [.swallowOriginal])

        XCTAssertEqual(
            seq.handleMouseDown(activeFingerCount: 2, actionIsActive: false, now: 60.25),
            [.swallowOriginal]
        )
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])

        // 超过 250ms 后恢复放行普通左键与右键点击
        XCTAssertEqual(
            seq.handleMouseDown(activeFingerCount: 1, actionIsActive: true, now: 60.251),
            [.passOriginal]
        )
        XCTAssertEqual(seq.handleMouseUp(), [.passOriginal])

        XCTAssertEqual(
            seq.handleRightMouseDown(tipTapInteractionActive: false, tipTapActionActive: true, now: 60.26),
            [.passOriginal]
        )
        XCTAssertEqual(seq.handleRightMouseUp(), [.passOriginal])
    }

    func testTipTapPreemptiveSuppressionDuringActiveInteractionAndDisabledGuard() {
        var seq = ClickEventSequencer()

        // 候选期/连击期且 TipTap 启用时，事前拦截左键与右键（含拖动与抬起）
        XCTAssertEqual(
            seq.handleMouseDown(
                activeFingerCount: 2,
                actionIsActive: true,
                tipTapInteractionActive: true,
                tipTapActionActive: true,
                now: 62.0
            ),
            [.swallowOriginal]
        )
        XCTAssertEqual(seq.handleMouseDragged(), [.swallowOriginal])
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])

        XCTAssertEqual(
            seq.handleRightMouseDown(tipTapInteractionActive: true, tipTapActionActive: true, now: 62.05),
            [.swallowOriginal]
        )
        XCTAssertEqual(seq.handleRightMouseDragged(), [.swallowOriginal])
        XCTAssertEqual(seq.handleRightMouseUp(), [.swallowOriginal])

        // 当前上下文未启用 TipTap 时，即使交互状态为 true 也必须原样放行
        XCTAssertEqual(
            seq.handleMouseDown(
                activeFingerCount: 2,
                actionIsActive: true,
                tipTapInteractionActive: true,
                tipTapActionActive: false,
                now: 62.10
            ),
            [.passOriginal]
        )
        XCTAssertEqual(seq.handleMouseUp(), [.passOriginal])

        XCTAssertEqual(
            seq.handleRightMouseDown(tipTapInteractionActive: true, tipTapActionActive: false, now: 62.15),
            [.passOriginal]
        )
        XCTAssertEqual(seq.handleRightMouseUp(), [.passOriginal])
    }

    func testTipTapCycleEndSuppressionWindowAndLeftRightIsolation() {
        var seq = ClickEventSequencer()
        seq.recordTipTapCycleEnded(at: 65.0)

        // 周期结束后 150ms 内抑制尾帧左键与右键
        XCTAssertEqual(
            seq.handleMouseDown(activeFingerCount: 0, actionIsActive: true, now: 65.05),
            [.swallowOriginal]
        )
        // 左键正在被吞噬时，普通右键（不在窗口且非交互态）仍互不串扰
        seq.recordTipTapCycleEnded(at: 64.0)
        XCTAssertEqual(
            seq.handleRightMouseDown(tipTapInteractionActive: false, tipTapActionActive: true, now: 65.06),
            [.passOriginal]
        )
        XCTAssertEqual(seq.handleRightMouseDragged(), [.passOriginal])
        XCTAssertEqual(seq.handleRightMouseUp(), [.passOriginal])
        // 左键自己仍配对吞掉拖动和抬起
        XCTAssertEqual(seq.handleMouseDragged(), [.swallowOriginal])
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])

        // 新的 150ms 周期结束窗口边界（66.0 -> 66.15 吞噬，66.151 放行）
        seq.recordTipTapCycleEnded(at: 66.0)
        XCTAssertEqual(
            seq.handleRightMouseDown(tipTapInteractionActive: false, tipTapActionActive: true, now: 66.15),
            [.swallowOriginal]
        )
        XCTAssertEqual(seq.handleRightMouseUp(), [.swallowOriginal])

        XCTAssertEqual(
            seq.handleRightMouseDown(tipTapInteractionActive: false, tipTapActionActive: true, now: 66.151),
            [.passOriginal]
        )
        XCTAssertEqual(seq.handleRightMouseUp(), [.passOriginal])
    }

    func testFourFingerClickStillTakesPrecedenceDuringTipTapSuppressionWindow() {
        var seq = ClickEventSequencer()
        seq.recordTipTapTriggered(at: 70.0)

        XCTAssertEqual(
            seq.handleMouseDown(
                activeFingerCount: 4,
                actionIsActive: true,
                tipTapInteractionActive: true,
                tipTapActionActive: true,
                now: 70.05
            ),
            [.markPhysicalClickConsumed, .dispatch(.fourFingerClick), .swallowOriginal]
        )
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])
    }

    func testFiveFingerClickDispatchesSwallowsAndSharesDebounceWithFourFingerClick() {
        var seq = ClickEventSequencer()

        // 仅开启五指点按（四指关闭）时，五指按下立即拦截、吞噬并派发 .fiveFingerClick
        XCTAssertEqual(
            seq.handleMouseDown(
                activeFingerCount: 5,
                actionIsActive: false,
                fiveFingerClickActive: true,
                now: 80.0
            ),
            [.markPhysicalClickConsumed, .dispatch(.fiveFingerClick), .swallowOriginal]
        )
        XCTAssertEqual(seq.handleMouseDragged(), [.swallowOriginal])
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])

        // 120ms 内四指与五指共用物理点按防抖：抑制重复派发，但仍标记消费并吞噬原事件
        XCTAssertEqual(
            seq.handleMouseDown(
                activeFingerCount: 4,
                actionIsActive: true,
                fiveFingerClickActive: true,
                now: 80.05
            ),
            [.markPhysicalClickConsumed, .swallowOriginal]
        )
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])

        // 超过 120ms 后，即使处于 TipTap 抑制窗口内，五指物理点按仍优先于 TipTap
        seq.recordTipTapTriggered(at: 80.10)
        XCTAssertEqual(
            seq.handleMouseDown(
                activeFingerCount: 5,
                actionIsActive: false,
                fiveFingerClickActive: true,
                tipTapInteractionActive: true,
                tipTapActionActive: true,
                now: 80.15
            ),
            [.markPhysicalClickConsumed, .dispatch(.fiveFingerClick), .swallowOriginal]
        )
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])
    }

    func testThreeFingerMergeSuppressionCoversPreemptiveTriggerAndCycleEndWithoutAffectingRightClick() {
        var seq = ClickEventSequencer()

        // 1) 未启用三指合并时，即使处于收缩期也原样放行
        XCTAssertEqual(
            seq.handleMouseDown(
                activeFingerCount: 3,
                actionIsActive: false,
                threeFingerMergeInteractionActive: true,
                threeFingerMergeActionActive: false,
                now: 90.0
            ),
            [.passOriginal]
        )
        XCTAssertNil(seq.lastLeftSwallowReason)

        // 2) 启用三指合并且处于收缩期时，事前抑制左键按下/拖动/抬起，且不标记物理点按消费、不误伤右键
        XCTAssertEqual(
            seq.handleMouseDown(
                activeFingerCount: 3,
                actionIsActive: false,
                threeFingerMergeInteractionActive: true,
                threeFingerMergeActionActive: true,
                now: 90.1
            ),
            [.swallowOriginal]
        )
        XCTAssertEqual(seq.lastLeftSwallowReason, .threeFingerMerge)
        XCTAssertEqual(seq.handleMouseDragged(), [.swallowOriginal])
        XCTAssertEqual(
            seq.handleRightMouseDown(tipTapInteractionActive: false, tipTapActionActive: false, now: 90.12),
            [.passOriginal]
        )
        XCTAssertEqual(seq.handleRightMouseUp(), [.passOriginal])
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])

        // 3) 触发后 250ms 窗口内抑制左键（91.0 -> 91.25 吞噬，91.251 放行）
        seq.recordThreeFingerMergeTriggered(at: 91.0)
        XCTAssertEqual(
            seq.handleMouseDown(activeFingerCount: 3, actionIsActive: false, now: 91.25),
            [.swallowOriginal]
        )
        XCTAssertEqual(seq.lastLeftSwallowReason, .threeFingerMerge)
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])

        XCTAssertEqual(
            seq.handleMouseDown(activeFingerCount: 3, actionIsActive: false, now: 91.251),
            [.passOriginal]
        )
        XCTAssertNil(seq.lastLeftSwallowReason)

        // 4) 周期结束后 150ms 尾帧窗口内抑制左键（92.0 -> 92.15 吞噬，92.151 放行）
        seq.recordThreeFingerMergeCycleEnded(at: 92.0)
        XCTAssertEqual(
            seq.handleMouseDown(activeFingerCount: 0, actionIsActive: false, now: 92.15),
            [.swallowOriginal]
        )
        XCTAssertEqual(seq.lastLeftSwallowReason, .threeFingerMerge)
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])

        XCTAssertEqual(
            seq.handleMouseDown(activeFingerCount: 0, actionIsActive: false, now: 92.151),
            [.passOriginal]
        )
        XCTAssertNil(seq.lastLeftSwallowReason)
    }

    func testPhysicalClickTakesPrecedenceOverThreeFingerMergeSuppression() {
        var seq = ClickEventSequencer()
        seq.recordThreeFingerMergeTriggered(at: 95.0)

        XCTAssertEqual(
            seq.handleMouseDown(
                activeFingerCount: 4,
                actionIsActive: true,
                threeFingerMergeInteractionActive: true,
                threeFingerMergeActionActive: true,
                now: 95.05
            ),
            [.markPhysicalClickConsumed, .dispatch(.fourFingerClick), .swallowOriginal]
        )
        XCTAssertEqual(seq.lastLeftSwallowReason, .physicalClick)
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])
    }

    func testThreeFingerMergeSuppressionPriorityLostMouseUpRecoveryAndFiveFingerGuards() {
        var seq = ClickEventSequencer()

        // 1) 优先级严格为 physicalClick > tipTap > threeFingerMerge
        XCTAssertEqual(
            seq.handleMouseDown(
                activeFingerCount: 3,
                actionIsActive: false,
                fiveFingerClickActive: false,
                tipTapInteractionActive: true,
                tipTapActionActive: true,
                threeFingerMergeInteractionActive: true,
                threeFingerMergeActionActive: true,
                now: 100.0
            ),
            [.swallowOriginal]
        )
        XCTAssertEqual(seq.lastLeftSwallowReason, .tipTap)
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])

        XCTAssertEqual(
            seq.handleMouseDown(
                activeFingerCount: 5,
                actionIsActive: false,
                fiveFingerClickActive: true,
                tipTapInteractionActive: true,
                tipTapActionActive: true,
                threeFingerMergeInteractionActive: true,
                threeFingerMergeActionActive: true,
                now: 100.2
            ),
            [.markPhysicalClickConsumed, .dispatch(.fiveFingerClick), .swallowOriginal]
        )
        XCTAssertEqual(seq.lastLeftSwallowReason, .physicalClick)
        XCTAssertEqual(seq.handleMouseUp(), [.swallowOriginal])

        // 2) 三指合并抑制吞掉 mouseDown 后若 mouseUp 丢失，下一次普通单指点击自动恢复放行
        XCTAssertEqual(
            seq.handleMouseDown(
                activeFingerCount: 3,
                actionIsActive: false,
                threeFingerMergeInteractionActive: true,
                threeFingerMergeActionActive: true,
                now: 101.0
            ),
            [.swallowOriginal]
        )
        XCTAssertEqual(seq.lastLeftSwallowReason, .threeFingerMerge)
        // 不调用 handleMouseUp() 模拟抬起丢失
        XCTAssertEqual(
            seq.handleMouseDown(activeFingerCount: 1, actionIsActive: true, now: 102.0),
            [.passOriginal]
        )
        XCTAssertNil(seq.lastLeftSwallowReason)
        XCTAssertEqual(seq.handleMouseUp(), [.passOriginal])

        // 3) fiveFingerClickActive 为 false 时即使 5 指按下也放行（四指与五指开关互不串扰）
        XCTAssertEqual(
            seq.handleMouseDown(
                activeFingerCount: 5,
                actionIsActive: true,
                fiveFingerClickActive: false,
                now: 103.0
            ),
            [.passOriginal]
        )
        XCTAssertNil(seq.lastLeftSwallowReason)
    }
}
