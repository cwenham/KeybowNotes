@testable import KeybowKit
import XCTest

/// Graphs one above another, sharing the time across.
final class StripChartTests: XCTestCase {
    private func chart(_ values: [Double?], columns: Int = 4) -> StripChart {
        StripChart(columns: columns, moments: values.indices.map { "\($0) s ago" }, span: "\(values.count) s ago",
                   strips: [StripChart.Strip(name: "Die", colour: "#338ced", values: values, range: 0...100,
                                             suffix: " °C", decimals: 1)],
                   width: 400)
    }

    func testTheNewestIsAtTheRightEdge() {
        let two = chart([10, 20])
        XCTAssertEqual(two.x(1), 350, "the last of 4 columns of 100")
        XCTAssertEqual(two.x(0), 250, "fewer readings start partway across")
        XCTAssertEqual(two.y(100, strip: 0), two.plotTop(0))
        XCTAssertEqual(two.y(0, strip: 0), two.plotTop(0) + StripChart.plotHeight)
        XCTAssertEqual(two.y(150, strip: 0), two.plotTop(0), "held to the scale's edge")
    }

    func testOnlyTheNewestFit() {
        let many = chart([1, 2, 3, 4, 5, 6], columns: 4)
        XCTAssertEqual(many.count, 4)
        XCTAssertTrue(many.svg.contains(">6.0 °C</text>"))
        XCTAssertFalse(many.svg.contains(">2.0 °C</text>"), "pushed off the left")
    }

    func testAGapBreaksTheLine() {
        let svg = chart([10, nil, 30, 40]).svg
        let lines = svg.components(separatedBy: "fill=\"none\" stroke=\"#338ced\"").count - 1
        XCTAssertEqual(lines, 2, svg)
        XCTAssertTrue(svg.contains(">–</text>"), "the gap's moment says so")
    }

    func testItsLabelledAndEachMomentCanBePointedAt() {
        let svg = chart([10, 20.25]).svg
        XCTAssertTrue(svg.contains(">Die · 0–100 °C</text>"), svg)
        XCTAssertTrue(svg.contains("class=\"value rest\""), "the latest, until a moment's pointed at")
        XCTAssertTrue(svg.contains(">20.2 °C</text>") || svg.contains(">20.3 °C</text>"))
        XCTAssertEqual(svg.components(separatedBy: "<g class=\"col\">").count - 1, 2)
        XCTAssertTrue(svg.contains(">1 s ago</text>"))
        XCTAssertTrue(svg.contains(".strips:has(.col:hover) .rest"))
    }

    func testNothingBeforeTheFirstReading() {
        XCTAssertEqual(chart([]).svg, "")
    }
}
