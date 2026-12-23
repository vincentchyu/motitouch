import XCTest

final class GestureStateMachineTests: XCTestCase {
    func testFourFingerTapSuccess() {
        let machine = GestureStateMachine()

        let down = TouchFrame(
            timestamp: 20.0,
            points: [
                TouchPoint(id: 1, x: 0.25, y: 0.5, size: 1.0, phase: .touching),
                TouchPoint(id: 2, x: 0.42, y: 0.55, size: 1.0, phase: .touching),
                TouchPoint(id: 3, x: 0.58, y: 0.55, size: 1.0, phase: .touching),
                TouchPoint(id: 4, x: 0.75, y: 0.5, size: 1.0, phase: .touching)
            ]
        )
        XCTAssertNil(machine.process(frame: down).triggeredGesture)

        let up = TouchFrame(timestamp: 20.08, points: [])
        XCTAssertEqual(machine.process(frame: up).triggeredGesture, .fourFingerTap)
    }

    func testThreeFingerQuickTapDoesNotTrigger() {
        let machine = GestureStateMachine()

        _ = machine.process(frame: TouchFrame(timestamp: 10.0, points: [
            TouchPoint(id: 1, x: 0.3, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.5, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.7, y: 0.5, size: 1.0, phase: .touching)
        ]))
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 10.06, points: [])).triggeredGesture)
    }

    func testTapRejectedWhenDurationOrDisplacementExceedsLimit() {
        let machine = GestureStateMachine()

        // 耗时过长 (>= 180ms)
        _ = machine.process(frame: TouchFrame(timestamp: 1.0, points: [
            TouchPoint(id: 1, x: 0.25, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.42, y: 0.55, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.58, y: 0.55, size: 1.0, phase: .touching),
            TouchPoint(id: 4, x: 0.75, y: 0.5, size: 1.0, phase: .touching)
        ]))
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 1.25, points: [])).triggeredGesture)

        // 位移过大 (>= 0.03)
        _ = machine.process(frame: TouchFrame(timestamp: 2.0, points: [
            TouchPoint(id: 1, x: 0.25, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.42, y: 0.55, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.58, y: 0.55, size: 1.0, phase: .touching),
            TouchPoint(id: 4, x: 0.75, y: 0.5, size: 1.0, phase: .touching)
        ]))
        _ = machine.process(frame: TouchFrame(timestamp: 2.05, points: [
            TouchPoint(id: 1, x: 0.30, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.47, y: 0.55, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.63, y: 0.55, size: 1.0, phase: .touching),
            TouchPoint(id: 4, x: 0.80, y: 0.5, size: 1.0, phase: .touching)
        ]))
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 2.09, points: [])).triggeredGesture)
    }

    func testThreeFingerMergeTriggersOncePerCycleAndSuppressesTap() {
        let machine = GestureStateMachine()

        // 起始三指平放，扩散半径较大
        let start = TouchFrame(
            timestamp: 30.0,
            points: [
                TouchPoint(id: 1, x: 0.25, y: 0.5, size: 1.0, phase: .touching),
                TouchPoint(id: 2, x: 0.50, y: 0.6, size: 1.0, phase: .touching),
                TouchPoint(id: 3, x: 0.75, y: 0.5, size: 1.0, phase: .touching)
            ]
        )
        XCTAssertNil(machine.process(frame: start).triggeredGesture)

        // 平行向内合拢（收缩比显著低于 0.55）
        let merged = TouchFrame(
            timestamp: 30.08,
            points: [
                TouchPoint(id: 1, x: 0.45, y: 0.52, size: 1.0, phase: .touching),
                TouchPoint(id: 2, x: 0.50, y: 0.54, size: 1.0, phase: .touching),
                TouchPoint(id: 3, x: 0.55, y: 0.52, size: 1.0, phase: .touching)
            ]
        )
        XCTAssertEqual(machine.process(frame: merged).triggeredGesture, .threeFingerMerge)

        // 继续保持收拢不应重复触发
        let stillMerged = TouchFrame(
            timestamp: 30.11,
            points: [
                TouchPoint(id: 1, x: 0.47, y: 0.52, size: 1.0, phase: .touching),
                TouchPoint(id: 2, x: 0.50, y: 0.53, size: 1.0, phase: .touching),
                TouchPoint(id: 3, x: 0.53, y: 0.52, size: 1.0, phase: .touching)
            ]
        )
        XCTAssertNil(machine.process(frame: stillMerged).triggeredGesture)

        // 抬手时不得误触发 Tap
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 30.14, points: [])).triggeredGesture)
    }

    func testPhysicalClickConsumedSuppressesTapOnRelease() {
        let machine = GestureStateMachine()

        _ = machine.process(frame: TouchFrame(timestamp: 40.0, points: [
            TouchPoint(id: 1, x: 0.3, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.5, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.7, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 4, x: 0.85, y: 0.5, size: 1.0, phase: .touching)
        ]))
        machine.markPhysicalClickConsumed()

        // 即使在 180ms 内快速抬起，也因已消费为物理点按而不应触发 Tap
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 40.10, points: [])).triggeredGesture)
    }

    func testAppGestureRuleResolution() {
        var config = MotiTouchConfig.default
        config.appRules = [
            AppGestureRule(bundleIdentifier: "com.disabled.app", appName: "Disabled", isDisabledAll: true),
            AppGestureRule(
                bundleIdentifier: "com.custom.app",
                appName: "Custom",
                isDisabledAll: false,
                overrides: [.fourFingerTap: .keyCombo(.refreshPage)]
            )
        ]

        XCTAssertEqual(config.resolvedAction(for: .fourFingerTap, frontmostBundleID: "com.apple.Safari"), .none)
        XCTAssertEqual(config.resolvedAction(for: .fourFingerTap, frontmostBundleID: "com.disabled.app"), .none)
        XCTAssertEqual(config.resolvedAction(for: .fourFingerTap, frontmostBundleID: "com.custom.app"), .keyCombo(.refreshPage))
        XCTAssertEqual(config.resolvedAction(for: .threeFingerMerge, frontmostBundleID: "com.custom.app"), .keyCombo(.closeTab))
        XCTAssertEqual(KeyCombo.toggleFullScreen.keyCode, 3)
        XCTAssertEqual(KeyCombo.toggleFullScreen.displayString, "⌃⌘F")
    }

    func testThreeFingerDragDoesNotTriggerMergeOrTap() {
        let machine = GestureStateMachine()

        // 起始三指平放
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 50.0, points: [
            TouchPoint(id: 1, x: 0.25, y: 0.40, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.35, y: 0.46, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.45, y: 0.40, size: 1.0, phase: .touching)
        ])).triggeredGesture)

        // 三指同向拖拽平移（质心位移 > 0.04，指距基本不变）
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 50.06, points: [
            TouchPoint(id: 1, x: 0.35, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.45, y: 0.56, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.55, y: 0.50, size: 1.0, phase: .touching)
        ])).triggeredGesture)

        // 持续拖拽一段距离
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 50.12, points: [
            TouchPoint(id: 1, x: 0.55, y: 0.65, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.65, y: 0.71, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.75, y: 0.65, size: 1.0, phase: .touching)
        ])).triggeredGesture)

        // 抬手不得触发 Tap
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 50.15, points: [])).triggeredGesture)
    }

    func testThreeFingerDragFollowedByPinchAtEndDoesNotTriggerMerge() {
        let machine = GestureStateMachine()

        _ = machine.process(frame: TouchFrame(timestamp: 60.0, points: [
            TouchPoint(id: 1, x: 0.20, y: 0.40, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.32, y: 0.46, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.44, y: 0.40, size: 1.0, phase: .touching)
        ]))

        // 拖拽平移进入早期拖拽锁
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 60.08, points: [
            TouchPoint(id: 1, x: 0.40, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.52, y: 0.56, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.64, y: 0.50, size: 1.0, phase: .touching)
        ])).triggeredGesture)

        // 拖拽终点准备抬手时顺势将手指并拢，仍不得触发三指合并
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 60.16, points: [
            TouchPoint(id: 1, x: 0.50, y: 0.52, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.52, y: 0.53, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.54, y: 0.52, size: 1.0, phase: .touching)
        ])).triggeredGesture)

        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 60.20, points: [])).triggeredGesture)
    }

    func testThreeFingerMergeWithOneAnchorFingerStillTriggers() {
        let machine = GestureStateMachine()

        // 模拟拇指/食指略作锚点，另外两指向内靠拢（质心有轻微偏移，但收缩幅度远大于平移）
        _ = machine.process(frame: TouchFrame(timestamp: 70.0, points: [
            TouchPoint(id: 1, x: 0.30, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.50, y: 0.62, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.70, y: 0.50, size: 1.0, phase: .touching)
        ]))

        let result = machine.process(frame: TouchFrame(timestamp: 70.09, points: [
            TouchPoint(id: 1, x: 0.34, y: 0.51, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.40, y: 0.54, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.46, y: 0.51, size: 1.0, phase: .touching)
        ]))
        XCTAssertEqual(result.triggeredGesture, .threeFingerMerge)
    }

    func testUpdateThresholdsAndResetClearsActiveCycle() {
        let machine = GestureStateMachine()
        var custom = GestureThresholds.default
        custom.tapMaxDuration = 0.05
        machine.updateThresholds(custom)

        _ = machine.process(frame: TouchFrame(timestamp: 90.0, points: [
            TouchPoint(id: 1, x: 0.25, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.42, y: 0.55, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.58, y: 0.55, size: 1.0, phase: .touching),
            TouchPoint(id: 4, x: 0.75, y: 0.5, size: 1.0, phase: .touching)
        ]))
        // 因动态收紧为 50ms，80ms 后抬指不再触发 Tap
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 90.08, points: [])).triggeredGesture)

        // 模拟周期中途休眠唤醒 reset()
        _ = machine.process(frame: TouchFrame(timestamp: 91.0, points: [
            TouchPoint(id: 1, x: 0.3, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.5, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.7, y: 0.5, size: 1.0, phase: .touching)
        ]))
        XCTAssertEqual(machine.latestSnapshot.activeCount, 3)
        machine.reset()
        XCTAssertEqual(machine.latestSnapshot, .empty)
        // reset 后发送空帧不得触发任何残留手势
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 91.01, points: [])).triggeredGesture)
    }

    func testSingleTwoAndFiveFingerTapsDoNotTrigger() {
        let machine = GestureStateMachine()

        // 2 指轻触不触发
        _ = machine.process(frame: TouchFrame(timestamp: 100.0, points: [
            TouchPoint(id: 1, x: 0.4, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.6, y: 0.5, size: 1.0, phase: .touching)
        ]))
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 100.05, points: [])).triggeredGesture)

        // 5 指轻触不触发
        _ = machine.process(frame: TouchFrame(timestamp: 101.0, points: [
            TouchPoint(id: 1, x: 0.2, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.35, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.5, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 4, x: 0.65, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 5, x: 0.8, y: 0.5, size: 1.0, phase: .touching)
        ]))
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 101.05, points: [])).triggeredGesture)
    }

    func testThreeFingerMergeRejectedWhenInitialSpreadTooNarrow() {
        let machine = GestureStateMachine()

        // 起始三指间距过窄 (radius < 0.045)，不应锁定为合并基准
        _ = machine.process(frame: TouchFrame(timestamp: 110.0, points: [
            TouchPoint(id: 1, x: 0.49, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.50, y: 0.51, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.51, y: 0.50, size: 1.0, phase: .touching)
        ]))
        let next = machine.process(frame: TouchFrame(timestamp: 110.05, points: [
            TouchPoint(id: 1, x: 0.495, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.50, y: 0.505, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.505, y: 0.50, size: 1.0, phase: .touching)
        ]))
        XCTAssertNil(next.triggeredGesture)
    }

    func testThreeFingerDragSurvivesBriefDropToTwoFingers() {
        let machine = GestureStateMachine()

        _ = machine.process(frame: TouchFrame(timestamp: 120.0, points: [
            TouchPoint(id: 1, x: 0.25, y: 0.40, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.35, y: 0.46, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.45, y: 0.40, size: 1.0, phase: .touching)
        ]))

        // 拖拽平移进入早期拖拽锁
        _ = machine.process(frame: TouchFrame(timestamp: 120.05, points: [
            TouchPoint(id: 1, x: 0.40, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.50, y: 0.56, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.60, y: 0.50, size: 1.0, phase: .touching)
        ]))

        // 中途短暂掉成 2 指再回到 3 指并拢，周期拖拽锁必须持续保留
        _ = machine.process(frame: TouchFrame(timestamp: 120.08, points: [
            TouchPoint(id: 1, x: 0.42, y: 0.52, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.52, y: 0.58, size: 1.0, phase: .touching)
        ]))
        let backToThree = machine.process(frame: TouchFrame(timestamp: 120.11, points: [
            TouchPoint(id: 1, x: 0.48, y: 0.53, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.50, y: 0.54, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.52, y: 0.53, size: 1.0, phase: .touching)
        ]))
        XCTAssertNil(backToThree.triggeredGesture)
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 120.14, points: [])).triggeredGesture)
    }

    func testTwoConsecutiveMergeCyclesWorkIndependently() {
        let machine = GestureStateMachine()

        for offset in [0.0, 2.0] {
            _ = machine.process(frame: TouchFrame(timestamp: 130.0 + offset, points: [
                TouchPoint(id: 1, x: 0.25, y: 0.50, size: 1.0, phase: .touching),
                TouchPoint(id: 2, x: 0.50, y: 0.60, size: 1.0, phase: .touching),
                TouchPoint(id: 3, x: 0.75, y: 0.50, size: 1.0, phase: .touching)
            ]))
            let merged = machine.process(frame: TouchFrame(timestamp: 130.08 + offset, points: [
                TouchPoint(id: 1, x: 0.45, y: 0.52, size: 1.0, phase: .touching),
                TouchPoint(id: 2, x: 0.50, y: 0.54, size: 1.0, phase: .touching),
                TouchPoint(id: 3, x: 0.55, y: 0.52, size: 1.0, phase: .touching)
            ]))
            XCTAssertEqual(merged.triggeredGesture, .threeFingerMerge)
            XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 130.15 + offset, points: [])).triggeredGesture)
        }
    }

    // MARK: - TipTap 单指锚定左右轻触

    func testTipTapLeftThenRightWithoutLiftingAnchor() {
        let machine = GestureStateMachine()
        let anchorDown = TouchPoint(id: 1, x: 0.50, y: 0.55, size: 1.0, phase: .touching)

        // 中指先落并停留 >= 120ms
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 200.00, points: [anchorDown])).triggeredGesture)
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 200.14, points: [anchorDown])).triggeredGesture)

        // 食指（左侧）轻触并抬起 -> 触发 tipTapLeft
        let leftTap = TouchPoint(id: 2, x: 0.35, y: 0.50, size: 1.0, phase: .touching)
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 200.15, points: [anchorDown, leftTap])).triggeredGesture)
        XCTAssertEqual(machine.process(frame: TouchFrame(timestamp: 200.22, points: [anchorDown])).triggeredGesture, .tipTapLeft)

        // 不抬中指，无名指（右侧）轻触并抬起 -> 触发 tipTapRight
        let rightTap = TouchPoint(id: 3, x: 0.65, y: 0.50, size: 1.0, phase: .touching)
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 200.30, points: [anchorDown, rightTap])).triggeredGesture)
        XCTAssertEqual(machine.process(frame: TouchFrame(timestamp: 200.38, points: [anchorDown])).triggeredGesture, .tipTapRight)

        // 全抬指不应误触发其他手势
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 200.45, points: [])).triggeredGesture)
    }

    func testTipTapRepeatedLeftTapsWithoutLiftingAnchor() {
        let machine = GestureStateMachine()
        let anchor = TouchPoint(id: 10, x: 0.50, y: 0.55, size: 1.0, phase: .touching)

        _ = machine.process(frame: TouchFrame(timestamp: 210.00, points: [anchor]))
        for index in 0..<3 {
            let base = 210.15 + Double(index) * 0.20
            let left = TouchPoint(id: Int32(11 + index), x: 0.34, y: 0.50, size: 1.0, phase: .touching)
            XCTAssertNil(machine.process(frame: TouchFrame(timestamp: base, points: [anchor, left])).triggeredGesture)
            XCTAssertEqual(machine.process(frame: TouchFrame(timestamp: base + 0.08, points: [anchor])).triggeredGesture, .tipTapLeft)
        }
    }

    func testTipTapRejectedWhenTwoFingersLandSimultaneouslyOrAnchorHoldTooShort() {
        let machine = GestureStateMachine()

        // 1) 两指同帧落下
        let left = TouchPoint(id: 1, x: 0.35, y: 0.50, size: 1.0, phase: .touching)
        let anchor = TouchPoint(id: 2, x: 0.50, y: 0.55, size: 1.0, phase: .touching)
        _ = machine.process(frame: TouchFrame(timestamp: 220.00, points: [left, anchor]))
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 220.08, points: [anchor])).triggeredGesture)
        _ = machine.process(frame: TouchFrame(timestamp: 220.12, points: []))

        // 2) 锚点仅提前 50ms (< 120ms) 落下，即使在 2 指期间跨过 120ms 也不应复活触发
        _ = machine.process(frame: TouchFrame(timestamp: 221.00, points: [anchor]))
        _ = machine.process(frame: TouchFrame(timestamp: 221.05, points: [anchor, left]))
        _ = machine.process(frame: TouchFrame(timestamp: 221.14, points: [anchor, left]))
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 221.18, points: [anchor])).triggeredGesture)
    }

    func testTipTapRejectedWhenAnchorMovesOrTapperSlidesOrTimesOut() {
        let machine = GestureStateMachine()
        let anchorStart = TouchPoint(id: 1, x: 0.50, y: 0.55, size: 1.0, phase: .touching)
        let leftStart = TouchPoint(id: 2, x: 0.35, y: 0.50, size: 1.0, phase: .touching)

        // 1) 伴随指滑动距离 >= 0.055 不触发，但抬起后仍可用同一锚点重新轻触
        _ = machine.process(frame: TouchFrame(timestamp: 230.00, points: [anchorStart]))
        _ = machine.process(frame: TouchFrame(timestamp: 230.15, points: [anchorStart, leftStart]))
        let leftSlid = TouchPoint(id: 2, x: 0.35, y: 0.56, size: 1.0, phase: .touching)
        _ = machine.process(frame: TouchFrame(timestamp: 230.18, points: [anchorStart, leftSlid]))
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 230.22, points: [anchorStart])).triggeredGesture)

        // 2) 伴随指超时 (>= 250ms) 不触发，且后续停留期间不复活
        let leftAgain = TouchPoint(id: 3, x: 0.35, y: 0.50, size: 1.0, phase: .touching)
        _ = machine.process(frame: TouchFrame(timestamp: 230.30, points: [anchorStart, leftAgain]))
        _ = machine.process(frame: TouchFrame(timestamp: 230.58, points: [anchorStart, leftAgain]))
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 230.60, points: [anchorStart])).triggeredGesture)

        // 3) 首次轻触前锚点偏移 >= 0.045（如双指滚动）立即锁定整个周期
        let rightTap = TouchPoint(id: 4, x: 0.65, y: 0.50, size: 1.0, phase: .touching)
        let anchorMoved = TouchPoint(id: 1, x: 0.50, y: 0.60, size: 1.0, phase: .touching)
        _ = machine.process(frame: TouchFrame(timestamp: 230.70, points: [anchorStart, rightTap]))
        _ = machine.process(frame: TouchFrame(timestamp: 230.74, points: [anchorMoved, rightTap]))
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 230.78, points: [anchorMoved])).triggeredGesture)
    }

    func testTipTapRejectedOnThreeFingerTransitionOrAnchorLiftOrVerticalAlignment() {
        let machine = GestureStateMachine()
        let anchor = TouchPoint(id: 1, x: 0.50, y: 0.55, size: 1.0, phase: .touching)
        let left = TouchPoint(id: 2, x: 0.35, y: 0.50, size: 1.0, phase: .touching)
        let third = TouchPoint(id: 3, x: 0.65, y: 0.50, size: 1.0, phase: .touching)

        // 1) 出现 3 指后逐指抬起（3 -> 2 -> 1）绝不误触发 TipTap
        _ = machine.process(frame: TouchFrame(timestamp: 240.00, points: [anchor]))
        _ = machine.process(frame: TouchFrame(timestamp: 240.14, points: [anchor, left]))
        _ = machine.process(frame: TouchFrame(timestamp: 240.16, points: [anchor, left, third]))
        _ = machine.process(frame: TouchFrame(timestamp: 240.20, points: [anchor, left]))
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 240.24, points: [anchor])).triggeredGesture)
        _ = machine.process(frame: TouchFrame(timestamp: 240.30, points: []))

        // 2) 抬起锚点留下伴随指不触发
        _ = machine.process(frame: TouchFrame(timestamp: 241.00, points: [anchor]))
        _ = machine.process(frame: TouchFrame(timestamp: 241.15, points: [anchor, left]))
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 241.20, points: [left])).triggeredGesture)
        _ = machine.process(frame: TouchFrame(timestamp: 241.25, points: []))

        // 3) 水平间距过小（< 0.03，上下排列）不触发
        let verticalSecond = TouchPoint(id: 4, x: 0.51, y: 0.35, size: 1.0, phase: .touching)
        _ = machine.process(frame: TouchFrame(timestamp: 242.00, points: [anchor]))
        _ = machine.process(frame: TouchFrame(timestamp: 242.15, points: [anchor, verticalSecond]))
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 242.20, points: [anchor])).triggeredGesture)
    }

    func testTipTapRejectedWhenPhysicalClickConsumed() {
        let machine = GestureStateMachine()
        let anchor = TouchPoint(id: 1, x: 0.50, y: 0.55, size: 1.0, phase: .touching)
        let left = TouchPoint(id: 2, x: 0.35, y: 0.50, size: 1.0, phase: .touching)

        _ = machine.process(frame: TouchFrame(timestamp: 250.00, points: [anchor]))
        _ = machine.process(frame: TouchFrame(timestamp: 250.14, points: [anchor, left]))
        machine.markPhysicalClickConsumed()
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 250.20, points: [anchor])).triggeredGesture)
    }

    func testTipTapRejectedForBottomThumbRestOrLargeVerticalOffset() {
        let machine = GestureStateMachine()

        // 1) 锚点位于底边大拇指区域 (y = 0.08 < 0.15)，食指在上方轻点不触发
        let bottomThumb = TouchPoint(id: 1, x: 0.45, y: 0.08, size: 1.0, phase: .touching)
        let upperTap = TouchPoint(id: 2, x: 0.60, y: 0.45, size: 1.0, phase: .touching)
        _ = machine.process(frame: TouchFrame(timestamp: 260.00, points: [bottomThumb]))
        _ = machine.process(frame: TouchFrame(timestamp: 260.20, points: [bottomThumb, upperTap]))
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 260.26, points: [bottomThumb])).triggeredGesture)
        _ = machine.process(frame: TouchFrame(timestamp: 260.30, points: []))

        // 2) 两指高度差过大 (|dy| = 0.30 > 0.18) 不触发
        let lowAnchor = TouchPoint(id: 3, x: 0.50, y: 0.30, size: 1.0, phase: .touching)
        let highTap = TouchPoint(id: 4, x: 0.35, y: 0.60, size: 1.0, phase: .touching)
        _ = machine.process(frame: TouchFrame(timestamp: 261.00, points: [lowAnchor]))
        _ = machine.process(frame: TouchFrame(timestamp: 261.20, points: [lowAnchor, highTap]))
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 261.26, points: [lowAnchor])).triggeredGesture)
    }

    func testTipTapRequiresAnchorToResettleAfterCursorMove() {
        let machine = GestureStateMachine()

        // 1) 单指滑动光标到 t+0.50 才停稳，30ms 后伴随指轻触 -> 未停稳够 80ms，不触发
        let base1 = 270.00
        for step in 0...50 {
            let progress = Double(step) / 50.0
            let pt = TouchPoint(id: 1, x: 0.30 + 0.25 * progress, y: 0.50, size: 1.0, phase: .touching)
            _ = machine.process(frame: TouchFrame(timestamp: base1 + Double(step) * 0.01, points: [pt]))
        }
        let settledAnchor1 = TouchPoint(id: 1, x: 0.55, y: 0.50, size: 1.0, phase: .touching)
        let tapper1 = TouchPoint(id: 2, x: 0.40, y: 0.48, size: 1.0, phase: .touching)
        _ = machine.process(frame: TouchFrame(timestamp: base1 + 0.53, points: [settledAnchor1, tapper1]))
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: base1 + 0.58, points: [settledAnchor1])).triggeredGesture)
        _ = machine.process(frame: TouchFrame(timestamp: base1 + 0.65, points: []))

        // 2) 同样滑动结束后静止停稳到 t+0.62（> 80ms），再轻触抬起 -> 触发 .tipTapLeft
        let base2 = 280.00
        for step in 0...50 {
            let progress = Double(step) / 50.0
            let pt = TouchPoint(id: 3, x: 0.30 + 0.25 * progress, y: 0.50, size: 1.0, phase: .touching)
            _ = machine.process(frame: TouchFrame(timestamp: base2 + Double(step) * 0.01, points: [pt]))
        }
        let settledAnchor2 = TouchPoint(id: 3, x: 0.55, y: 0.50, size: 1.0, phase: .touching)
        let tapper2 = TouchPoint(id: 4, x: 0.40, y: 0.48, size: 1.0, phase: .touching)
        _ = machine.process(frame: TouchFrame(timestamp: base2 + 0.62, points: [settledAnchor2]))
        _ = machine.process(frame: TouchFrame(timestamp: base2 + 0.62, points: [settledAnchor2, tapper2]))
        XCTAssertEqual(machine.process(frame: TouchFrame(timestamp: base2 + 0.68, points: [settledAnchor2])).triggeredGesture, .tipTapLeft)
    }

    func testTipTapChainDisarmsAfterAnchorDrift() {
        let machine = GestureStateMachine()
        let anchorStart = TouchPoint(id: 1, x: 0.50, y: 0.55, size: 1.0, phase: .touching)
        let left1 = TouchPoint(id: 2, x: 0.35, y: 0.50, size: 1.0, phase: .touching)

        // 先触发一次，进入连击免检态
        _ = machine.process(frame: TouchFrame(timestamp: 290.00, points: [anchorStart]))
        _ = machine.process(frame: TouchFrame(timestamp: 290.12, points: [anchorStart, left1]))
        XCTAssertEqual(machine.process(frame: TouchFrame(timestamp: 290.18, points: [anchorStart])).triggeredGesture, .tipTapLeft)

        // 单指移动 0.05 (> 0.02)，解除连击免检并重新开始停稳计时
        let anchorDrifted = TouchPoint(id: 1, x: 0.55, y: 0.55, size: 1.0, phase: .touching)
        _ = machine.process(frame: TouchFrame(timestamp: 290.22, points: [anchorDrifted]))

        // 移动后仅 30ms 即轻触 -> 未重新停稳，不触发
        let left2 = TouchPoint(id: 3, x: 0.35, y: 0.50, size: 1.0, phase: .touching)
        _ = machine.process(frame: TouchFrame(timestamp: 290.25, points: [anchorDrifted, left2]))
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 290.30, points: [anchorDrifted])).triggeredGesture)
    }

    func testTipTapSnapshotActiveFlagAndCycleEndLifecycle() {
        let machine = GestureStateMachine()
        let anchor = TouchPoint(id: 1, x: 0.50, y: 0.55, size: 1.0, phase: .touching)
        let left = TouchPoint(id: 2, x: 0.35, y: 0.50, size: 1.0, phase: .touching)

        // 1) 单指停稳阶段：尚未出现伴随指，isTipTapInteractionActive 为 false
        let solo1 = machine.process(frame: TouchFrame(timestamp: 300.00, points: [anchor]))
        XCTAssertFalse(solo1.snapshot.isTipTapInteractionActive)
        XCTAssertFalse(solo1.didEndTipTapCycle)

        let solo2 = machine.process(frame: TouchFrame(timestamp: 300.12, points: [anchor]))
        XCTAssertFalse(solo2.snapshot.isTipTapInteractionActive)
        XCTAssertFalse(solo2.didEndTipTapCycle)

        // 2) 伴随指落下进入候选期：isTipTapInteractionActive 为 true
        let candidateStep = machine.process(frame: TouchFrame(timestamp: 300.15, points: [anchor, left]))
        XCTAssertTrue(candidateStep.snapshot.isTipTapInteractionActive)
        XCTAssertFalse(candidateStep.didEndTipTapCycle)

        // 3) 伴随指抬起触发 TipTap 后，中指未离板仍处于 TipTap 连击周期内
        let triggeredStep = machine.process(frame: TouchFrame(timestamp: 300.22, points: [anchor]))
        XCTAssertEqual(triggeredStep.triggeredGesture, .tipTapLeft)
        XCTAssertTrue(triggeredStep.snapshot.isTipTapInteractionActive)
        XCTAssertFalse(triggeredStep.didEndTipTapCycle)

        // 4) 全部抬指归零后：isTipTapInteractionActive 归 false，且 didEndTipTapCycle 为 true
        let releaseStep = machine.process(frame: TouchFrame(timestamp: 300.40, points: []))
        XCTAssertFalse(releaseStep.snapshot.isTipTapInteractionActive)
        XCTAssertTrue(releaseStep.didEndTipTapCycle)
    }

    func testNormalTwoFingerRightClickAndBottomThumbDoNotActivateTipTapSuppression() {
        let machine = GestureStateMachine()

        // 1) 普通双指同时落下（系统右键）：全程不激活 TipTap 交互态且周期结束不发 didEndTipTapCycle
        let finger1 = TouchPoint(id: 1, x: 0.45, y: 0.55, size: 1.0, phase: .touching)
        let finger2 = TouchPoint(id: 2, x: 0.58, y: 0.54, size: 1.0, phase: .touching)
        let downStep = machine.process(frame: TouchFrame(timestamp: 310.00, points: [finger1, finger2]))
        XCTAssertFalse(downStep.snapshot.isTipTapInteractionActive)
        XCTAssertFalse(downStep.didEndTipTapCycle)

        let upStep = machine.process(frame: TouchFrame(timestamp: 310.08, points: []))
        XCTAssertFalse(upStep.snapshot.isTipTapInteractionActive)
        XCTAssertFalse(upStep.didEndTipTapCycle)

        // 2) 底边拇指搭放（y < 0.15）后上方指轻触：同样不进入 TipTap 交互态
        let thumb = TouchPoint(id: 3, x: 0.45, y: 0.08, size: 1.0, phase: .touching)
        let upper = TouchPoint(id: 4, x: 0.60, y: 0.45, size: 1.0, phase: .touching)
        _ = machine.process(frame: TouchFrame(timestamp: 311.00, points: [thumb]))
        let thumbPairStep = machine.process(frame: TouchFrame(timestamp: 311.15, points: [thumb, upper]))
        XCTAssertFalse(thumbPairStep.snapshot.isTipTapInteractionActive)
        let thumbReleaseStep = machine.process(frame: TouchFrame(timestamp: 311.22, points: []))
        XCTAssertFalse(thumbReleaseStep.didEndTipTapCycle)
    }

    func testThreeFingerDragLockEmitsOnceAndNeverActivatesMergeInteraction() {
        let machine = GestureStateMachine()

        let start = machine.process(frame: TouchFrame(timestamp: 320.00, points: [
            TouchPoint(id: 1, x: 0.25, y: 0.40, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.35, y: 0.46, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.45, y: 0.40, size: 1.0, phase: .touching)
        ]))
        XCTAssertFalse(start.didEnterThreeFingerDragLock)
        XCTAssertFalse(start.snapshot.isThreeFingerMergeInteractionActive)

        // 首次进入拖拽锁定的那一帧：didEnterThreeFingerDragLock 为 true，合拢交互态保持 false
        let lockFrame = machine.process(frame: TouchFrame(timestamp: 320.06, points: [
            TouchPoint(id: 1, x: 0.35, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.45, y: 0.56, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.55, y: 0.50, size: 1.0, phase: .touching)
        ]))
        XCTAssertTrue(lockFrame.didEnterThreeFingerDragLock)
        XCTAssertFalse(lockFrame.snapshot.isThreeFingerMergeInteractionActive)
        XCTAssertNil(lockFrame.triggeredGesture)

        // 后续持续拖拽帧不再重复上报 didEnterThreeFingerDragLock
        let continueDrag = machine.process(frame: TouchFrame(timestamp: 320.12, points: [
            TouchPoint(id: 1, x: 0.50, y: 0.60, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.60, y: 0.66, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.70, y: 0.60, size: 1.0, phase: .touching)
        ]))
        XCTAssertFalse(continueDrag.didEnterThreeFingerDragLock)
        XCTAssertFalse(continueDrag.snapshot.isThreeFingerMergeInteractionActive)

        // 抬手归零：未触发合并，因此 didEndThreeFingerMergeCycle 为 false
        let release = machine.process(frame: TouchFrame(timestamp: 320.18, points: []))
        XCTAssertFalse(release.didEnterThreeFingerDragLock)
        XCTAssertFalse(release.didEndThreeFingerMergeCycle)
        XCTAssertFalse(release.snapshot.isThreeFingerMergeInteractionActive)
    }

    func testThreeFingerMergeConvergingActivatesPreemptiveSuppressionAndEndsCleanly() {
        let machine = GestureStateMachine()

        // 起始扩散半径：|x - 0.5| 均值约 0.20
        let start = machine.process(frame: TouchFrame(timestamp: 330.00, points: [
            TouchPoint(id: 1, x: 0.20, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.50, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.80, y: 0.50, size: 1.0, phase: .touching)
        ]))
        XCTAssertFalse(start.snapshot.isThreeFingerMergeInteractionActive)

        // 早期向内收缩（半径比 = 0.75 <= 0.82，尚未达到 0.55 触发阈值）
        let converging = machine.process(frame: TouchFrame(timestamp: 330.04, points: [
            TouchPoint(id: 1, x: 0.275, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.50, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.725, y: 0.50, size: 1.0, phase: .touching)
        ]))
        XCTAssertNil(converging.triggeredGesture)
        XCTAssertTrue(converging.snapshot.isThreeFingerMergeInteractionActive)
        XCTAssertFalse(converging.didEnterThreeFingerDragLock)
        XCTAssertFalse(converging.didEndThreeFingerMergeCycle)

        // 继续合拢触发 .threeFingerMerge（半径比 = 0.30 < 0.55）
        let triggered = machine.process(frame: TouchFrame(timestamp: 330.08, points: [
            TouchPoint(id: 1, x: 0.41, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.50, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.59, y: 0.50, size: 1.0, phase: .touching)
        ]))
        XCTAssertEqual(triggered.triggeredGesture, .threeFingerMerge)
        XCTAssertTrue(triggered.snapshot.isThreeFingerMergeInteractionActive)
        XCTAssertFalse(triggered.didEndThreeFingerMergeCycle)

        // 抬手归零：didEndThreeFingerMergeCycle 为 true 且快照交互态归 false
        let release = machine.process(frame: TouchFrame(timestamp: 330.15, points: []))
        XCTAssertTrue(release.didEndThreeFingerMergeCycle)
        XCTAssertFalse(release.snapshot.isThreeFingerMergeInteractionActive)
    }

    func testTipTapDisqualifiedTapperDoesNotReenterCandidateAndSwappedIDCancelsCandidate() {
        let machine = GestureStateMachine()

        // 1) 锚点停稳后，伴随指位移超限被淘汰（disqualifiedTapperID）
        let anchor = TouchPoint(id: 1, x: 0.50, y: 0.50, size: 1.0, phase: .touching)
        let tapperStart = TouchPoint(id: 2, x: 0.35, y: 0.50, size: 1.0, phase: .touching)
        let tapperMoved = TouchPoint(id: 2, x: 0.25, y: 0.50, size: 1.0, phase: .touching)

        _ = machine.process(frame: TouchFrame(timestamp: 400.00, points: [anchor]))
        let enterCandidate = machine.process(frame: TouchFrame(timestamp: 400.12, points: [anchor, tapperStart]))
        XCTAssertTrue(enterCandidate.snapshot.isTipTapInteractionActive)

        // 位移超过 tipTapMaxTapperDisplacement (0.055)，淘汰该伴随指
        let disqualified = machine.process(frame: TouchFrame(timestamp: 400.15, points: [anchor, tapperMoved]))
        XCTAssertFalse(disqualified.snapshot.isTipTapInteractionActive)

        // 后续帧同一伴随指仍在板面上：不得重新建立候选
        let stillDown = machine.process(frame: TouchFrame(timestamp: 400.18, points: [anchor, tapperStart]))
        XCTAssertFalse(stillDown.snapshot.isTipTapInteractionActive)
        let release1 = machine.process(frame: TouchFrame(timestamp: 400.22, points: [anchor]))
        XCTAssertNil(release1.triggeredGesture)
        _ = machine.process(frame: TouchFrame(timestamp: 400.30, points: []))

        // 2) 候选期内发生触点 ID 突变（伴随指 ID 消失被新 ID 替换）：安全取消候选且不误触发
        let anchor2 = TouchPoint(id: 10, x: 0.50, y: 0.50, size: 1.0, phase: .touching)
        let tapper2 = TouchPoint(id: 11, x: 0.35, y: 0.50, size: 1.0, phase: .touching)
        let replacement = TouchPoint(id: 12, x: 0.35, y: 0.50, size: 1.0, phase: .touching)

        _ = machine.process(frame: TouchFrame(timestamp: 410.00, points: [anchor2]))
        let enter2 = machine.process(frame: TouchFrame(timestamp: 410.12, points: [anchor2, tapper2]))
        XCTAssertTrue(enter2.snapshot.isTipTapInteractionActive)

        let swapped = machine.process(frame: TouchFrame(timestamp: 410.15, points: [anchor2, replacement]))
        XCTAssertFalse(swapped.snapshot.isTipTapInteractionActive)
        XCTAssertNil(swapped.triggeredGesture)

        let release2 = machine.process(frame: TouchFrame(timestamp: 410.18, points: [anchor2]))
        XCTAssertNil(release2.triggeredGesture)
    }

    func testThreeFingerMergeAndDragCyclesStayIsolatedAcrossConsecutiveCycles() {
        let machine = GestureStateMachine()

        // 周期 1：完成三指合拢并抬指
        _ = machine.process(frame: TouchFrame(timestamp: 420.00, points: [
            TouchPoint(id: 1, x: 0.20, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.50, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.80, y: 0.50, size: 1.0, phase: .touching)
        ]))
        let mergeStep = machine.process(frame: TouchFrame(timestamp: 420.06, points: [
            TouchPoint(id: 1, x: 0.42, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.50, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.58, y: 0.50, size: 1.0, phase: .touching)
        ]))
        XCTAssertEqual(mergeStep.triggeredGesture, .threeFingerMerge)
        let release1 = machine.process(frame: TouchFrame(timestamp: 420.12, points: []))
        XCTAssertTrue(release1.didEndThreeFingerMergeCycle)
        XCTAssertFalse(release1.snapshot.isThreeFingerMergeInteractionActive)

        // 周期 2：立即进行三指平行拖拽，不得被上一周期污染
        _ = machine.process(frame: TouchFrame(timestamp: 421.00, points: [
            TouchPoint(id: 4, x: 0.25, y: 0.40, size: 1.0, phase: .touching),
            TouchPoint(id: 5, x: 0.35, y: 0.46, size: 1.0, phase: .touching),
            TouchPoint(id: 6, x: 0.45, y: 0.40, size: 1.0, phase: .touching)
        ]))
        let dragStep = machine.process(frame: TouchFrame(timestamp: 421.06, points: [
            TouchPoint(id: 4, x: 0.35, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 5, x: 0.45, y: 0.56, size: 1.0, phase: .touching),
            TouchPoint(id: 6, x: 0.55, y: 0.50, size: 1.0, phase: .touching)
        ]))
        XCTAssertTrue(dragStep.didEnterThreeFingerDragLock)
        XCTAssertFalse(dragStep.snapshot.isThreeFingerMergeInteractionActive)
        XCTAssertNil(dragStep.triggeredGesture)
        let release2 = machine.process(frame: TouchFrame(timestamp: 421.12, points: []))
        XCTAssertFalse(release2.didEndThreeFingerMergeCycle)

        // 周期 3：物理点按已消费后，三指收缩不得激活合拢抑制也不得触发合并
        _ = machine.process(frame: TouchFrame(timestamp: 422.00, points: [
            TouchPoint(id: 7, x: 0.20, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 8, x: 0.50, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 9, x: 0.80, y: 0.50, size: 1.0, phase: .touching)
        ]))
        machine.markPhysicalClickConsumed()
        let suppressedMerge = machine.process(frame: TouchFrame(timestamp: 422.06, points: [
            TouchPoint(id: 7, x: 0.42, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 8, x: 0.50, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 9, x: 0.58, y: 0.50, size: 1.0, phase: .touching)
        ]))
        XCTAssertNil(suppressedMerge.triggeredGesture)
        XCTAssertFalse(suppressedMerge.snapshot.isThreeFingerMergeInteractionActive)
    }

    func testThreeFingerDragProtectionDisabledNeverEmitsDragLock() {
        var thresholds = GestureThresholds.default
        thresholds.enableThreeFingerDragProtection = false
        let machine = GestureStateMachine(thresholds: thresholds)

        _ = machine.process(frame: TouchFrame(timestamp: 430.00, points: [
            TouchPoint(id: 1, x: 0.20, y: 0.40, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.35, y: 0.46, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.50, y: 0.40, size: 1.0, phase: .touching)
        ]))

        // 大幅平行平移后顺势收缩：关闭保护时不发拖拽锁定且允许触发合并
        let shifted = machine.process(frame: TouchFrame(timestamp: 430.06, points: [
            TouchPoint(id: 1, x: 0.35, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.50, y: 0.56, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.65, y: 0.50, size: 1.0, phase: .touching)
        ]))
        XCTAssertFalse(shifted.didEnterThreeFingerDragLock)

        let merged = machine.process(frame: TouchFrame(timestamp: 430.12, points: [
            TouchPoint(id: 1, x: 0.44, y: 0.52, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.50, y: 0.54, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.56, y: 0.52, size: 1.0, phase: .touching)
        ]))
        XCTAssertFalse(merged.didEnterThreeFingerDragLock)
        XCTAssertEqual(merged.triggeredGesture, .threeFingerMerge)
    }
}
