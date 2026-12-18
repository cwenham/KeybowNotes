import Foundation
import KeybowKit

/// The CPU die's temperature, live, on a key of a keypad with screens:
///
///   # pinned
///   1. Heat [CPU Temp]
///
/// The key shows the temperature as a number and a fill rising from the
/// bottom (0–100 °C), looked at every two seconds. When the Mac is holding
/// the CPU back to cool it, a dark red line crosses the key as high as the
/// share held back: none at all when it isn't. Pressing the key shows the
/// sensors and limits in a small window — what `pmset -g therm` and
/// `powermetrics --samplers smc` would say, without running them.
public final class CPUTemperatureModule: KeybowModule, @unchecked Sendable {
    public static let id = "cpuTemperature"
    static let type = "cpuTemperature"

    public let manifest = ModuleManifest(
        id: id, name: "CPU temperature",
        actionTypes: [
            ModuleActionType(
                type: type, title: "CPU temperature", keywords: ["CPU Temp", "CPU Temperature"],
                symbol: "thermometer.medium", fields: [], needsDisplay: true),
        ],
        symbol: "thermometer.medium")

    private let sensors: ThermalSensors
    private let lock = NSLock()
    private var host: ModuleHost?

    public init(sensors: ThermalSensors = MacThermalSensors()) {
        self.sensors = sensors
    }

    public func start(host: ModuleHost) {
        lock.withLock { self.host = host }
    }

    /// On the press: it's a look at what's going on, nothing to cancel.
    public func firesAtOnce(_ request: ModuleRequest) -> Bool { true }

    public func summary(of request: ModuleRequest, now: Date) -> ModuleSummary {
        ModuleSummary(verb: "Show", subject: "CPU temperature")
    }

    public func run(_ request: ModuleRequest, now: Date) async -> ActionOutcome {
        guard let host = lock.withLock({ self.host }) else { return .failure("Nothing here can show it") }
        let shown = ModuleDisplay(content: .markdown(Self.details(sensors.snapshot())), fadeAfter: 30)
        // It fades by itself: nothing to wait for.
        Task { _ = await host.display(shown) }
        return .quiet
    }

    // MARK: - Live

    public func liveInterval(for key: LiveKeySpec) -> TimeInterval? { key.type == Self.type ? 2 : nil }

    public func reading(for key: LiveKeySpec, now: Date) async -> LiveKeyReading? {
        guard key.type == Self.type else { return nil }
        return Self.reading(sensors.glance())
    }

    public func standInReading(for key: LiveKeySpec) -> LiveKeyReading? {
        guard key.type == Self.type else { return nil }
        var example = ThermalSnapshot()
        example.cpuDie = 64
        example.speedLimit = 70
        return Self.reading(example)
    }

    static func reading(_ snapshot: ThermalSnapshot) -> LiveKeyReading {
        let mark = snapshot.throttling
        guard let celsius = snapshot.cpuDie ?? snapshot.hottestCore else {
            return LiveKeyReading(value: "–", caption: "CPU °C", mark: mark)
        }
        return LiveKeyReading(value: "\(Int(celsius.rounded()))°", caption: "CPU °C", level: celsius / 100,
                              levelColour: colour(celsius), mark: mark)
    }

    /// Green while it's comfortable, amber when it's hot, red near the
    /// point where the CPU slows itself down.
    static func colour(_ celsius: Double) -> KeyColour {
        if celsius >= 95 { return KeyColour(red: 0xE0, green: 0x30, blue: 0x30) }
        if celsius >= 80 { return KeyColour(red: 0xF0, green: 0xA0, blue: 0x20) }
        return KeyColour(red: 0x20, green: 0xB0, blue: 0x50)
    }

    // MARK: - The window

    /// The sensors and limits, as a short Markdown page.
    static func details(_ snapshot: ThermalSnapshot) -> String {
        func celsius(_ value: Double) -> String { String(format: "%.1f °C", value) }
        func rpm(_ value: Double) -> String { "\(Int(value.rounded()).formatted()) rpm" }

        var lines = ["### CPU temperature", ""]
        var headline: [String] = []
        if let die = snapshot.cpuDie { headline.append("**Die \(celsius(die))**") }
        if let hottest = snapshot.hottestCore { headline.append("hottest core \(celsius(hottest))") }
        if headline.isEmpty { headline.append("**No temperature sensors found**") }
        lines.append(headline.joined(separator: " · "))
        lines.append("")
        let throttling = snapshot.throttling
        lines.append(throttling > 0
            ? "**Throttled \(Int((throttling * 100).rounded()))%**"
            : "Not throttled")
        lines.append("")

        var rows: [(String, String)] = []
        if let speed = snapshot.speedLimit { rows.append(("CPU speed limit", "\(speed)%")) }
        if let scheduler = snapshot.schedulerLimit { rows.append(("Scheduler limit", "\(scheduler)%")) }
        if let available = snapshot.availableCPUs {
            rows.append(("CPUs available", snapshot.totalCPUs.map { "\(available) of \($0)" } ?? "\(available)"))
        }
        rows.append(("Thermal warning", snapshot.warningLevel.map(warning) ?? "None recorded"))
        rows.append(("Thermal state", state(snapshot.thermalState)))
        if let gpu = snapshot.gpuDie { rows.append(("GPU die", celsius(gpu))) }
        for (index, fan) in snapshot.fans.enumerated() {
            var text = rpm(fan.rpm)
            if let minimum = fan.minimum, let maximum = fan.maximum {
                text += " (\(Int(minimum.rounded()).formatted())–\(Int(maximum.rounded()).formatted()))"
            }
            rows.append((snapshot.fans.count == 1 ? "Fan" : "Fan \(index + 1)", text))
        }
        if let level = snapshot.cpuThermalLevel { rows.append(("CPU thermal level", "\(level)")) }
        if let level = snapshot.gpuThermalLevel { rows.append(("GPU thermal level", "\(level)")) }
        if let level = snapshot.ioThermalLevel { rows.append(("IO thermal level", "\(level)")) }
        if !snapshot.cores.isEmpty {
            rows.append(("Cores", snapshot.cores.map { "\(Int($0.rounded()))" }.joined(separator: " · ") + " °C"))
        }
        lines.append("| Reading | Now |")
        lines.append("|---|---|")
        for (name, value) in rows { lines.append("| \(name) | \(value) |") }
        return lines.joined(separator: "\n")
    }

    static func warning(_ level: Int) -> String {
        switch level {
        case 0: return "Normal"
        case 5: return "Danger"
        case 10: return "Crisis"
        default: return "Level \(level)"
        }
    }

    static func state(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }
}
