@testable import KeybowKit
import XCTest

/// The driver's timer: it runs while something is under way, and rests otherwise.
final class SelectionDriverTests: XCTestCase {
    private final class FakeKeypad: KeypadConnection, @unchecked Sendable {
        let drawsKeys: Bool
        let events: AsyncStream<KeybowEvent>
        private let continuation: AsyncStream<KeybowEvent>.Continuation
        private let lock = NSLock()
        private var count = 0

        init(drawsKeys: Bool) {
            self.drawsKeys = drawsKeys
            (events, continuation) = AsyncStream.makeStream()
        }

        /// How often it's been lit or drawn.
        var updates: Int { lock.withLock { count } }
        func start() {}
        func stop() { continuation.finish() }
        func send(_ command: HostCommand) { lock.withLock { count += 1 } }
        func show(_ view: KeypadView) { lock.withLock { count += 1 } }
    }

    private func config() throws -> KeybowConfig {
        try KeybowConfig.parse(Data(#"""
            { "defaults": { "commitDelayMs": 300, "longPressCancelMs": 400 },
              "trees": { "main": [ { "label": "Copy", "action": { "type": "clipboard", "text": "x" } },
                                   { "label": "More", "children": [ { "label": "Copy", "action": { "type": "clipboard", "text": "y" } } ] } ] } }
            """#.utf8))
    }

    private func updates(of keypad: FakeKeypad, over seconds: TimeInterval) async throws -> Int {
        let before = keypad.updates
        try await Task.sleep(for: .seconds(seconds))
        return keypad.updates - before
    }

    private func running(drawsKeys: Bool) async throws -> (SelectionDriver, FakeKeypad) {
        let keypad = FakeKeypad(drawsKeys: drawsKeys)
        let driver = SelectionDriver(config: try config(), connection: keypad)
        driver.start()
        addTeardownBlock { driver.stop() }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertGreaterThan(keypad.updates, 0, "it shows its keys to start with")
        return (driver, keypad)
    }

    func testAtRestADrawnKeypadIsLeftAlone() async throws {
        let (_, keypad) = try await running(drawsKeys: true)
        let count = try await updates(of: keypad, over: 1)
        XCTAssertLessThanOrEqual(count, 1)
    }

    func testAPulseKeepsTheLightsMovingUntilItEnds() async throws {
        let (driver, keypad) = try await running(drawsKeys: false)
        var count = try await updates(of: keypad, over: 0.5)
        XCTAssertEqual(count, 0)
        driver.setPulsingKeys([0])
        count = try await updates(of: keypad, over: 1)
        XCTAssertGreaterThan(count, 5)
        driver.setPulsingKeys([])
        try await Task.sleep(for: .milliseconds(200))
        count = try await updates(of: keypad, over: 0.5)
        XCTAssertEqual(count, 0)
    }

    func testAChoiceMadeFromRestStillRuns() async throws {
        let (driver, keypad) = try await running(drawsKeys: false)
        let fired = expectation(description: "fired")
        let listener = Task {
            for await event in driver.events { if case .fire = event { fired.fulfill() } }
        }
        driver.inject(.down(key: 0))
        driver.inject(.up(key: 0))
        await fulfillment(of: [fired], timeout: 2)
        listener.cancel()
        try await Task.sleep(for: .milliseconds(300))
        let count = try await updates(of: keypad, over: 0.5)
        XCTAssertEqual(count, 0, "and it rests again")
    }

    func testAnInvalidPressFlashesAndGoesOut() async throws {
        let (driver, keypad) = try await running(drawsKeys: false)
        let count = keypad.updates
        driver.inject(.down(key: 3))
        driver.inject(.up(key: 3))
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(keypad.updates, count + 2, "red, then dark again")
    }

    func testAKeyHeldAtRestIsTimedUntilItsALongPress() throws {
        var navigator = Navigator(config: try config())
        let start = Date()
        XCTAssertFalse(navigator.isTimed)
        _ = navigator.keyDown(3, at: start)
        XCTAssertTrue(navigator.isTimed)
        _ = navigator.tick(at: start.addingTimeInterval(0.5))
        XCTAssertFalse(navigator.isTimed, "it has counted as one, and nothing's left to time")
        // So a choice begun while it's still held isn't cleared by it.
        _ = navigator.keyDown(1, at: start.addingTimeInterval(1))
        _ = navigator.keyUp(1, at: start.addingTimeInterval(1.05))
        XCTAssertTrue(navigator.isTimed)
        XCTAssertEqual(navigator.tick(at: start.addingTimeInterval(1.1)), [])
        XCTAssertNotNil(navigator.tree)
    }

    func testAPulseIsNotANewState() throws {
        let navigator = Navigator(config: try config())
        var lighting = Lighting()
        XCTAssertFalse(lighting.pulses(for: navigator))
        lighting.pulsing = [0]
        XCTAssertTrue(lighting.pulses(for: navigator))

        let idle = SelectionSnapshot.idle
        let brighter = SelectionSnapshot(tree: nil, selection: nil, currentRow: nil, options: [],
                                         colours: [KeyColour](repeating: KeyColour(red: 9, green: 9, blue: 9), count: 16),
                                         pending: nil)
        XCTAssertNotEqual(idle, brighter)
        XCTAssertTrue(idle.matchesApartFromColours(brighter))
        let choosing = SelectionSnapshot(tree: .main, selection: nil, currentRow: 0, options: [], colours: idle.colours,
                                         pending: nil)
        XCTAssertFalse(idle.matchesApartFromColours(choosing))
    }
}
