import XCTest

final class PalmRejectionFilterTests: XCTestCase {
    private let filter = PalmRejectionFilter()
    private let thresholds = GestureThresholds.default

    func testFiltersNonActivePhases() {
        let frame = TouchFrame(
            timestamp: 1.0,
            points: [
                TouchPoint(id: 1, x: 0.5, y: 0.5, size: 1.0, phase: .touching),
                TouchPoint(id: 2, x: 0.6, y: 0.5, size: 1.0, phase: .hovering),
                TouchPoint(id: 3, x: 0.7, y: 0.5, size: 1.0, phase: .breaking),
                TouchPoint(id: 4, x: 0.4, y: 0.5, size: 1.0, phase: .making)
            ]
        )

        let filtered = filter.filter(frame: frame, thresholds: thresholds)
        XCTAssertEqual(filtered.map(\.id), [1, 4])
    }

    func testFiltersLargePalmContactAtEdges() {
        let frame = TouchFrame(
            timestamp: 1.0,
            points: [
                // 左边缘大面积误触，应过滤
                TouchPoint(id: 1, x: 0.02, y: 0.4, size: 3.5, phase: .touching),
                // 底边缘大面积误触，应过滤
                TouchPoint(id: 2, x: 0.5, y: 0.03, size: 2.8, phase: .touching),
                // 中心区域大面积指腹，不应过滤
                TouchPoint(id: 3, x: 0.5, y: 0.5, size: 3.5, phase: .touching),
                // 边缘正常指尖（面积较小），不应误杀
                TouchPoint(id: 4, x: 0.03, y: 0.5, size: 1.2, phase: .touching)
            ]
        )

        let filtered = filter.filter(frame: frame, thresholds: thresholds)
        XCTAssertEqual(filtered.map(\.id), [3, 4])
    }
}
