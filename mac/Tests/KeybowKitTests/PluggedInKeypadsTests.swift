@testable import KeybowKit
import XCTest

final class PluggedInKeypadsTests: XCTestCase {
    private let keybow = KeypadDevice(serial: "E66000000000BBBB", model: .keybow2040, dataPort: "/dev/a")
    private let deck = KeypadDevice(serial: "DECK0001", model: .streamDeck, dataPort: "")

    /// What's plugged in, and how often it was looked for.
    private final class Desk: @unchecked Sendable {
        private let lock = NSLock()
        private var devices: [KeypadDevice]
        private var count = 0
        init(_ devices: [KeypadDevice]) { self.devices = devices }
        func plug(_ devices: [KeypadDevice]) { lock.withLock { self.devices = devices } }
        func look() -> [KeypadDevice] { lock.withLock { count += 1; return devices } }
        var looks: Int { lock.withLock { count } }
    }

    private func watching(_ desk: Desk, settleTime: TimeInterval = 0.05) -> PluggedInKeypads {
        PluggedInKeypads(listens: false, settleTime: settleTime) { desk.look() }
    }

    func testItLooksOnceHoweverOftenItsAsked() {
        let desk = Desk([keybow, deck])
        let pluggedIn = watching(desk)
        for _ in 0..<50 { XCTAssertEqual(pluggedIn.all, [keybow, deck]) }
        XCTAssertEqual(pluggedIn.boards, [keybow], "a Stream Deck has no port to talk over")
        XCTAssertEqual(desk.looks, 1)
    }

    func testNewsOfAKeypadIsPassedOnOnce() {
        let desk = Desk([])
        let pluggedIn = watching(desk)
        let told = expectation(description: "told")
        told.assertForOverFulfill = true
        pluggedIn.onChange { told.fulfill() }
        XCTAssertEqual(pluggedIn.all, [])
        desk.plug([keybow])
        pluggedIn.somethingChanged()
        wait(for: [told], timeout: 2)
        XCTAssertEqual(pluggedIn.all, [keybow])
        // Looking again as things settle finds the same, and says nothing.
        let settled = expectation(description: "settled")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { settled.fulfill() }
        wait(for: [settled], timeout: 2)
        XCTAssertEqual(desk.looks, 3)
    }

    func testNewsOfSomethingElseIsKeptQuiet() {
        let desk = Desk([keybow])
        let pluggedIn = watching(desk)
        let told = expectation(description: "told")
        told.isInverted = true
        pluggedIn.onChange { told.fulfill() }
        pluggedIn.somethingChanged()
        wait(for: [told], timeout: 0.3)
    }

    func testAPortThatTurnsUpLateIsFoundAsThingsSettle() {
        let desk = Desk([])
        let pluggedIn = watching(desk, settleTime: 0.2)
        XCTAssertEqual(pluggedIn.all, [])
        pluggedIn.somethingChanged()
        XCTAssertEqual(pluggedIn.all, [])
        let told = expectation(description: "told")
        pluggedIn.onChange { told.fulfill() }
        desk.plug([keybow])
        wait(for: [told], timeout: 2)
        XCTAssertEqual(pluggedIn.all, [keybow])
    }
}
