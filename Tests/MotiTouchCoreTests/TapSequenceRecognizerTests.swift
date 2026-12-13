import XCTest

final class TapSequenceRecognizerTests: XCTestCase {
    func testSingleTapDispatchesAfterDoubleTapWindow() {
        var recognizer = TapSequenceRecognizer()

        let effects = recognizer.receiveTap(gesture: .fourFingerTap, timestamp: 10.0)
        XCTAssertEqual(effects, [
            .scheduleSingle(id: 1, gesture: .fourFingerTap, delay: TapSequenceRecognizer.doubleTapInterval)
        ])
        XCTAssertEqual(recognizer.resolveSingle(id: 1), [.dispatch(.fourFingerTap)])
        XCTAssertNil(recognizer.pending)
    }

    func testTwoQuickFourFingerTapsDispatchOnlyDoubleTap() {
        var recognizer = TapSequenceRecognizer()

        _ = recognizer.receiveTap(gesture: .fourFingerTap, timestamp: 20.0)
        let secondTap = recognizer.receiveTap(
            gesture: .fourFingerTap,
            timestamp: 20.0 + TapSequenceRecognizer.doubleTapInterval
        )

        XCTAssertEqual(secondTap, [
            .cancelSingle(id: 1),
            .dispatch(.fourFingerDoubleTap)
        ])
        XCTAssertEqual(recognizer.resolveSingle(id: 1), [])
    }

    func testLateSecondTapDoesNotBecomeDoubleTap() {
        var recognizer = TapSequenceRecognizer()

        _ = recognizer.receiveTap(gesture: .fourFingerTap, timestamp: 50.0)
        XCTAssertEqual(
            recognizer.receiveTap(
                gesture: .fourFingerTap,
                timestamp: 50.0 + TapSequenceRecognizer.doubleTapInterval + 0.001
            ),
            [
                .cancelSingle(id: 1),
                .dispatch(.fourFingerTap),
                .scheduleSingle(id: 2, gesture: .fourFingerTap, delay: TapSequenceRecognizer.doubleTapInterval)
            ]
        )
    }

    func testResetInvalidatesPendingSingleWithoutReusingItsID() {
        var recognizer = TapSequenceRecognizer()

        _ = recognizer.receiveTap(gesture: .fourFingerTap, timestamp: 60.0)
        XCTAssertEqual(recognizer.reset(), 1)
        XCTAssertEqual(recognizer.receiveTap(gesture: .fourFingerTap, timestamp: 61.0), [
            .scheduleSingle(id: 2, gesture: .fourFingerTap, delay: TapSequenceRecognizer.doubleTapInterval)
        ])
        XCTAssertEqual(recognizer.resolveSingle(id: 1), [])
    }
}
