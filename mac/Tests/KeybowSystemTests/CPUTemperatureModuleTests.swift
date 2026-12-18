@testable import KeybowKit
@testable import KeybowSystem
import XCTest

private struct FakeSensors: ThermalSensors {
    var now: ThermalSnapshot
    func glance() -> ThermalSnapshot { now }
    func snapshot() -> ThermalSnapshot { now }
}

/// The CPU temperature key: live on a keypad with screens, with a line for
/// throttling, and a window of sensors when pressed.
final class CPUTemperatureModuleTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private let key = LiveKeySpec(type: "cpuTemperature")

    private func snapshot(die: Double? = 73.25, speed: Int? = 100, scheduler: Int? = 100,
                          available: Int? = 16, total: Int? = 16) -> ThermalSnapshot {
        var snapshot = ThermalSnapshot()
        snapshot.cpuDie = die
        snapshot.speedLimit = speed
        snapshot.schedulerLimit = scheduler
        snapshot.availableCPUs = available
        snapshot.totalCPUs = total
        return snapshot
    }

    func testThrottlingIsTheMostAnyLimitTakesAway() {
        XCTAssertEqual(snapshot().throttling, 0)
        XCTAssertEqual(snapshot(speed: 75).throttling, 0.25, accuracy: 0.0001)
        XCTAssertEqual(snapshot(speed: 90, scheduler: 60).throttling, 0.4, accuracy: 0.0001)
        XCTAssertEqual(snapshot(available: 12).throttling, 0.25, accuracy: 0.0001, "CPUs taken out of use")
        XCTAssertEqual(snapshot(speed: nil, scheduler: nil, available: nil).throttling, 0, "nothing known")
    }

    func testTheKeyShowsTheDieAndALineOnlyWhenThrottled() async throws {
        let cool = CPUTemperatureModule(sensors: FakeSensors(now: snapshot()))
        let first = await cool.reading(for: key, now: start)
        let reading = try XCTUnwrap(first)
        XCTAssertEqual(reading.value, "73°")
        XCTAssertEqual(reading.caption, "CPU °C")
        XCTAssertEqual(reading.level ?? -1, 0.7325, accuracy: 0.0001)
        XCTAssertNil(reading.mark, "no line without throttling")

        let hot = CPUTemperatureModule(sensors: FakeSensors(now: snapshot(die: 99, speed: 1)))
        let second = await hot.reading(for: key, now: start)
        let throttled = try XCTUnwrap(second)
        XCTAssertEqual(throttled.mark ?? -1, 0.99, accuracy: 0.0001, "99% is at the top")
        XCTAssertEqual(throttled.fillColour, CPUTemperatureModule.colour(99))

        XCTAssertEqual(cool.liveInterval(for: key), 2)
        XCTAssertNil(cool.liveInterval(for: LiveKeySpec(type: "cpu")))
    }

    func testWithoutADieSensorTheHottestCoreStandsIn() async {
        var sensors = snapshot(die: nil)
        sensors.cores = [61, 70.6, 66]
        let module = CPUTemperatureModule(sensors: FakeSensors(now: sensors))
        let reading = await module.reading(for: key, now: start)
        XCTAssertEqual(reading?.value, "71°")
        let none = await CPUTemperatureModule(sensors: FakeSensors(now: snapshot(die: nil))).reading(for: key, now: start)
        XCTAssertEqual(none?.value, "–")
        XCTAssertNil(none?.level)
    }

    func testPressingShowsTheSensorsAtOnce() async throws {
        var sensors = snapshot(speed: 80)
        sensors.cores = [72, 74]
        sensors.fans = [.init(rpm: 1199.6, minimum: 1100, maximum: 3000), .init(rpm: 3000)]
        sensors.cpuThermalLevel = 172
        sensors.cpuPlimit = 10.609
        let module = CPUTemperatureModule(sensors: FakeSensors(now: sensors))
        let host = MemoryModuleHost()
        module.start(host: host)
        let request = ModuleRequest(type: "cpuTemperature", fields: [:], labels: ["Heat"])
        XCTAssertTrue(module.firesAtOnce(request))
        _ = await module.run(request, now: start)
        for _ in 0..<50 where host.displayed.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        guard case .fragment(let html)? = host.displayed.first?.content else { return XCTFail("nothing shown") }
        XCTAssertTrue(html.contains("<b>Die 73.2 °C</b>"), html)

        let page = CPUTemperatureModule.details(sensors)
        XCTAssertEqual(page.lines.map { $0.map(\.text) }, [["Die 73.2 °C", "hottest core 74.0 °C"], ["Throttled 20%"]])
        let rows = page.rows.map { "\($0.name): \($0.value)" }
        XCTAssertEqual(rows, ["CPU speed limit: 80%", "Scheduler limit: 100%", "CPUs available: 16 of 16",
                              "Thermal warning: None recorded", "Thermal state: Nominal", "CPU Plimit: 10.61",
                              "Fan 1: 1,200 rpm (1,100–3,000)", "Fan 2: 3,000 rpm", "CPU thermal level: 172",
                              "Cores: 72 · 74 °C"])
        XCTAssertTrue(page.rows.allSatisfy { $0.note != nil }, "every reading is explained")
        XCTAssertNotNil(page.note(for: "Throttled 20%"))
    }

    func testTheKeywordsCompileAndItNeedsAScreen() throws {
        let registry = ModuleRegistry()
        registry.register(CPUTemperatureModule(sensors: FakeSensors(now: snapshot())), host: MemoryModuleHost())
        XCTAssertTrue(registry.isLive("cpuTemperature"))
        XCTAssertTrue(registry.needsDisplay("cpuTemperature"))
        let (document, problems) = OutlineParser.parse("# pinned\n1. Heat [CPU Temp]\n2. Hot [CPU Temperature]\n")
        XCTAssertEqual(problems, [])
        let compiled = OutlineCompiler.compile(document, locateApp: { _ in nil }, vocabulary: registry.vocabulary)
        let config = try XCTUnwrap(compiled.config)
        XCTAssertEqual(config.liveKeys(registry: registry), [key])
    }

    // MARK: The SMC's numbers

    func testSMCValuesDecode() {
        func type(_ letters: String) -> UInt32 { SMC.code(letters)! }
        XCTAssertEqual(SMC.code("TCXc"), 0x5443_5863)
        XCTAssertNil(SMC.code("TCX"))
        XCTAssertEqual(SMC.decode([0x49, 0x40], type: type("sp78")), 73.25)
        XCTAssertEqual(SMC.decode([0x81, 0x00], type: type("sp78")), -127)
        XCTAssertEqual(SMC.decode([0x12, 0xC0], type: type("fpe2")), 1200)
        // 3018.79 as a little-endian float, as an iMac Pro's fan gives it.
        let float = withUnsafeBytes(of: Float(3018.79).bitPattern.littleEndian) { Array($0) }
        XCTAssertEqual(SMC.decode(float, type: type("flt ")) ?? 0, 3018.79, accuracy: 0.01)
        XCTAssertEqual(SMC.decode([2], type: type("ui8 ")), 2)
        XCTAssertEqual(SMC.decode([0x0A, 0x9B], type: type("fp88")) ?? 0, 10.61, accuracy: 0.01, "a CPU Plimit")
        XCTAssertNil(SMC.decode([1, 2], type: type("hex_")))
    }

    func testPlausibleTemperaturesOnly() {
        XCTAssertTrue(MacThermalSensors.plausible(73.25))
        XCTAssertFalse(MacThermalSensors.plausible(-127), "a sensor that isn't there")
        XCTAssertFalse(MacThermalSensors.plausible(-22.6), "an offset, not a temperature")
        XCTAssertEqual(MacThermalSensors.coreKeys.prefix(3), ["TC0c", "TC1c", "TC2c"])
        XCTAssertEqual(MacThermalSensors.coreKeys[10], "TCAc")
    }

    /// This Mac's own sensors, printed with how long they took to read:
    /// `KEYBOW_REAL_SENSORS=1 swift test --filter CPUTemperatureModuleTests`.
    func testThisMacsSensors() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["KEYBOW_REAL_SENSORS"] != nil)
        let sensors = MacThermalSensors(smc: SMC())
        var clock = ContinuousClock.now
        let first = sensors.glance()
        print("First glance: \(ContinuousClock.now - clock)")
        clock = .now
        let glance = sensors.glance()
        print("Glance: \(ContinuousClock.now - clock), die \(glance.cpuDie ?? -1), throttling \(glance.throttling)")
        clock = .now
        let full = sensors.snapshot()
        print("Snapshot: \(ContinuousClock.now - clock)")
        let page = CPUTemperatureModule.details(full)
        for line in page.lines { print(line.map(\.text).joined(separator: " · ")) }
        for row in page.rows { print("\(row.name): \(row.value)") }
        // KEYBOW_DETAILS_HTML=<file>: the window's page, to look at.
        if let path = ProcessInfo.processInfo.environment["KEYBOW_DETAILS_HTML"] {
            try page.html.write(toFile: path, atomically: true, encoding: .utf8)
        }
        XCTAssertNotNil(first.cpuDie ?? first.hottestCore)
    }
}
