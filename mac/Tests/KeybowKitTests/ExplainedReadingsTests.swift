@testable import KeybowKit
import XCTest

/// A page of readings whose notes show while each is pointed at.
final class ExplainedReadingsTests: XCTestCase {
    func testEachNoteIsShownOnlyForWhatsPointedAt() {
        var page = ExplainedReadings(title: "Heat", hint: "Point at one.")
        page.line([.init("Die 70 °C", bold: true, note: "The die."), .init("plain")])
        page.row("Fan", "1,200 rpm", note: "The fan.")
        page.row("Bare", "1")
        let html = page.html
        XCTAssertTrue(html.contains("<span id=\"r0\" class=\"noted\"><b>Die 70 °C</b></span> · <span>plain</span>"), html)
        XCTAssertTrue(html.contains("<tr id=\"r1\" class=\"noted\"><td>Fan</td><td>1,200 rpm</td></tr>"), html)
        XCTAssertTrue(html.contains("<tr><td>Bare</td><td>1</td></tr>"), "nothing to point at: \(html)")
        XCTAssertTrue(html.contains("<div class=\"note\" id=\"n1\">The fan.</div>"), html)
        XCTAssertTrue(html.contains("body:has(#r1:hover) #n1"), html)
        XCTAssertTrue(html.contains("body:not(:has(.noted:hover)) .hint"), html)
        XCTAssertEqual(page.note(for: "Fan"), "The fan.")
        XCTAssertEqual(page.note(for: "Die 70 °C"), "The die.")
    }

    func testTextIsEscaped() {
        var page = ExplainedReadings(title: "<b>", hint: "&")
        page.row("a<b", "1 > 0", note: "x & y")
        let html = page.html
        XCTAssertTrue(html.contains("<h3>&lt;b&gt;</h3>"), html)
        XCTAssertTrue(html.contains("<td>a&lt;b</td><td>1 &gt; 0</td>"), html)
        XCTAssertTrue(html.contains(">x &amp; y</div>"), html)
    }

    func testWithoutNotesThereIsNothingToPointAt() {
        var page = ExplainedReadings(title: "Plain", hint: "Point")
        page.row("A", "1")
        XCTAssertFalse(page.html.contains("<style>"))
    }
}
