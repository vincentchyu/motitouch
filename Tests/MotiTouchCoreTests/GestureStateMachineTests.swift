import XCTest

final class GestureStateMachineTests: XCTestCase {
    func testThreeFingerTapSuccess() {
        let machine = GestureStateMachine()

        let down = TouchFrame(
            timestamp: 10.0,
            points: [
                TouchPoint(id: 1, x: 0.3, y: 0.5, size: 1.0, phase: .touching),
                TouchPoint(id: 2, x: 0.5, y: 0.5, size: 1.0, phase: .touching),
                TouchPoint(id: 3, x: 0.7, y: 0.5, size: 1.0, phase: .touching)
            ]
        )
        XCTAssertNil(machine.process(frame: down).triggeredGesture)

        // 微小抖动 (< 0.03) 且持续时间 90ms (< 180ms)
        let hold = TouchFrame(
            timestamp: 10.09,
            points: [
                TouchPoint(id: 1, x: 0.305, y: 0.502, size: 1.0, phase: .touching),
                TouchPoint(id: 2, x: 0.503, y: 0.501, size: 1.0, phase: .touching),
                TouchPoint(id: 3, x: 0.695, y: 0.502, size: 1.0, phase: .touching)
            ]
        )
        XCTAssertNil(machine.process(frame: hold).triggeredGesture)

        let up = TouchFrame(timestamp: 10.10, points: [])
        XCTAssertEqual(machine.process(frame: up).triggeredGesture, .threeFingerTap)
    }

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

    func testTapRejectedWhenDurationOrDisplacementExceedsLimit() {
        let machine = GestureStateMachine()

        // 耗时过长 (>= 180ms)
        _ = machine.process(frame: TouchFrame(timestamp: 1.0, points: [
            TouchPoint(id: 1, x: 0.3, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.5, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.7, y: 0.5, size: 1.0, phase: .touching)
        ]))
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 1.25, points: [])).triggeredGesture)

        // 位移过大 (>= 0.03)
        _ = machine.process(frame: TouchFrame(timestamp: 2.0, points: [
            TouchPoint(id: 1, x: 0.3, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.5, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.7, y: 0.5, size: 1.0, phase: .touching)
        ]))
        _ = machine.process(frame: TouchFrame(timestamp: 2.05, points: [
            TouchPoint(id: 1, x: 0.35, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.55, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.75, y: 0.5, size: 1.0, phase: .touching)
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
            TouchPoint(id: 3, x: 0.7, y: 0.5, size: 1.0, phase: .touching)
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
                overrides: [.threeFingerTap: .keyCombo(.refreshPage)]
            )
        ]

        XCTAssertEqual(config.resolvedAction(for: .threeFingerTap, frontmostBundleID: "com.apple.Safari"), .middleClick)
        XCTAssertEqual(config.resolvedAction(for: .threeFingerTap, frontmostBundleID: "com.disabled.app"), .none)
        XCTAssertEqual(config.resolvedAction(for: .threeFingerTap, frontmostBundleID: "com.custom.app"), .keyCombo(.refreshPage))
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

    func testSystemThreeFingerDragSignalLocksCycleAgainstMergeAndTap() {
        let machine = GestureStateMachine()

        // 三指刚触碰
        _ = machine.process(frame: TouchFrame(timestamp: 80.0, points: [
            TouchPoint(id: 1, x: 0.25, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.50, y: 0.60, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.75, y: 0.50, size: 1.0, phase: .touching)
        ]))

        // EventTapInterceptor 放行系统三指拖拽合成点击并通知状态机锁定
        machine.markSystemThreeFingerDragDetected()
        XCTAssertTrue(machine.latestSnapshot.isThreeFingerDragging)

        // 本周期内后续即使剧烈并拢或快速抬指，也绝不触发 merge 或 tap
        let pinched = machine.process(frame: TouchFrame(timestamp: 80.06, points: [
            TouchPoint(id: 1, x: 0.46, y: 0.52, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.50, y: 0.54, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.54, y: 0.52, size: 1.0, phase: .touching)
        ]))
        XCTAssertNil(pinched.triggeredGesture)
        XCTAssertNil(machine.process(frame: TouchFrame(timestamp: 80.09, points: [])).triggeredGesture)

        // 抬手归零后，下一触摸周期正常恢复合并识别
        _ = machine.process(frame: TouchFrame(timestamp: 81.0, points: [
            TouchPoint(id: 1, x: 0.25, y: 0.50, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.50, y: 0.60, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.75, y: 0.50, size: 1.0, phase: .touching)
        ]))
        let nextCycle = machine.process(frame: TouchFrame(timestamp: 81.08, points: [
            TouchPoint(id: 1, x: 0.46, y: 0.52, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.50, y: 0.54, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.54, y: 0.52, size: 1.0, phase: .touching)
        ]))
        XCTAssertEqual(nextCycle.triggeredGesture, .threeFingerMerge)
    }

    func testUpdateThresholdsAndResetClearsActiveCycle() {
        let machine = GestureStateMachine()
        var custom = GestureThresholds.default
        custom.tapMaxDuration = 0.05
        machine.updateThresholds(custom)

        _ = machine.process(frame: TouchFrame(timestamp: 90.0, points: [
            TouchPoint(id: 1, x: 0.3, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 2, x: 0.5, y: 0.5, size: 1.0, phase: .touching),
            TouchPoint(id: 3, x: 0.7, y: 0.5, size: 1.0, phase: .touching)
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
}
