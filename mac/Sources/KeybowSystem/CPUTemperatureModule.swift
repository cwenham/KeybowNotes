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
/// `powermetrics --samplers smc` would say, without running them — each
/// explained while it's pointed at. Pressing it again while the window's
/// up puts the window away.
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
    private var history = ThermalHistory()
    /// The window last opened, so the next press can close it.
    private var shown: ModuleDisplay?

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
        // A press while the window's up puts it away: the finger's already there.
        if let open = lock.withLock({ shown }), await host.closeDisplay(open) {
            lock.withLock { shown = nil }
            return .quiet
        }
        let snapshot = sensors.snapshot()
        let history = lock.withLock { () -> ThermalHistory in
            self.history.notice(snapshot.cpuPlimit, at: now)
            return self.history
        }
        let page = Self.details(snapshot, history: history, now: now)
        let window = ModuleDisplay(content: .fragment(page.html), fadeAfter: 30)
        lock.withLock { shown = window }
        // It fades by itself: nothing to wait for.
        Task { _ = await host.display(window) }
        return .quiet
    }

    // MARK: - Live

    public func liveInterval(for key: LiveKeySpec) -> TimeInterval? { key.type == Self.type ? 2 : nil }

    public func reading(for key: LiveKeySpec, now: Date) async -> LiveKeyReading? {
        guard key.type == Self.type else { return nil }
        let glance = sensors.glance()
        lock.withLock { history.append(ThermalHistory.Sample(glance, at: now)) }
        return Self.reading(glance)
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

    /// The sensors and limits, each with a note on what it means that shows
    /// while it's pointed at.
    static func details(_ snapshot: ThermalSnapshot, history: ThermalHistory = ThermalHistory(),
                        now: Date = Date()) -> ExplainedReadings {
        func celsius(_ value: Double) -> String { String(format: "%.1f °C", value) }
        func whole(_ value: Double) -> String { Int(value.rounded()).formatted() }

        var page = ExplainedReadings(title: "CPU temperature", hint: "Point at a reading to see what it means.")
        var headline: [ExplainedReadings.Part] = []
        if let die = snapshot.cpuDie {
            headline.append(.init("Die \(celsius(die))", bold: true, note: Notes.die))
        }
        if let hottest = snapshot.hottestCore {
            headline.append(.init("hottest core \(celsius(hottest))", note: Notes.hottestCore))
        }
        if headline.isEmpty { headline.append(.init("No temperature sensors found", bold: true)) }
        page.line(headline)
        let throttling = snapshot.throttling
        page.line([throttling > 0
            ? .init("Throttled \(Int((throttling * 100).rounded()))%", bold: true, note: Notes.throttled)
            : .init("Not throttled", note: Notes.throttled)])

        if let chart = chart(history, now: now)?.svg, !chart.isEmpty { page.figure(chart, note: Notes.chart) }

        if let speed = snapshot.speedLimit { page.row("CPU speed limit", "\(speed)%", note: Notes.speedLimit) }
        if let scheduler = snapshot.schedulerLimit {
            page.row("Scheduler limit", "\(scheduler)%", note: Notes.schedulerLimit)
        }
        if let available = snapshot.availableCPUs {
            page.row("CPUs available", snapshot.totalCPUs.map { "\(available) of \($0)" } ?? "\(available)",
                     note: Notes.availableCPUs)
        }
        page.row("Thermal warning", snapshot.warningLevel.map(warning) ?? "None recorded", note: Notes.warning)
        page.row("Thermal state", state(snapshot.thermalState), note: Notes.thermalState)
        if let plimit = snapshot.cpuPlimit { page.row("CPU Plimit", String(format: "%.2f", plimit), note: Notes.plimit) }
        if let highest = history.highestPlimit {
            page.row("Highest CPU Plimit", String(format: "%.2f", highest.value) + " at " + Self.clock(highest.time),
                     note: Notes.highestPlimit)
        }
        if let gpu = snapshot.gpuDie { page.row("GPU die", celsius(gpu), note: Notes.gpuDie) }
        for (index, fan) in snapshot.fans.enumerated() {
            var text = "\(whole(fan.rpm)) rpm"
            if let minimum = fan.minimum, let maximum = fan.maximum { text += " (\(whole(minimum))–\(whole(maximum)))" }
            page.row(snapshot.fans.count == 1 ? "Fan" : "Fan \(index + 1)", text, note: Notes.fan)
        }
        if let level = snapshot.cpuThermalLevel { page.row("CPU thermal level", "\(level)", note: Notes.cpuLevel) }
        if let level = snapshot.gpuThermalLevel { page.row("GPU thermal level", "\(level)", note: Notes.gpuLevel) }
        if let level = snapshot.ioThermalLevel { page.row("IO thermal level", "\(level)", note: Notes.ioLevel) }
        if !snapshot.cores.isEmpty {
            page.row("Cores", snapshot.cores.map { "\(Int($0.rounded()))" }.joined(separator: " · ") + " °C",
                     note: Notes.cores)
        }
        return page
    }

    // MARK: - The graphs

    /// The die, the speed limit and the Plimit over the last readings,
    /// graphs one above another. Nil before there are any.
    static func chart(_ history: ThermalHistory, now: Date) -> StripChart? {
        let samples = history.samples
        guard let oldest = samples.first else { return nil }
        // Hotter than 100 °C or a higher Plimit than has been seen widens the scale.
        let hottest = samples.compactMap(\.cpuDie).max() ?? 0
        let dieTop = max(100, (hottest / 10).rounded(.up) * 10)
        let plimitTop = max(5, ((history.highestPlimit?.value ?? 0) / 5).rounded(.up) * 5)
        return StripChart(
            columns: history.capacity,
            moments: samples.map { ago(now.timeIntervalSince($0.time)) },
            span: ago(now.timeIntervalSince(oldest.time)),
            strips: [
                .init(name: "CPU die", colour: "#338ced", values: samples.map(\.cpuDie), range: 20...dieTop,
                      suffix: " °C", decimals: 1),
                .init(name: "CPU speed limit", colour: "#e76624", values: samples.map { $0.speedLimit.map(Double.init) },
                      range: 0...100, suffix: "%"),
                .init(name: "CPU Plimit", colour: "#00a888", values: samples.map(\.cpuPlimit), range: 0...plimitTop,
                      decimals: 2),
            ])
    }

    /// "12 s ago", "3 min 20 s ago", "1 h 5 min ago".
    static func ago(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds.rounded()))
        if whole < 60 { return "\(whole) s ago" }
        if whole < 3600 { return "\(whole / 60) min" + (whole % 60 == 0 ? "" : " \(whole % 60) s") + " ago" }
        return "\(whole / 3600) h" + (whole % 3600 / 60 == 0 ? "" : " \(whole % 3600 / 60) min") + " ago"
    }

    /// The time of day, as the Mac shows it: "14:32".
    static func clock(_ time: Date) -> String {
        time.formatted(date: .omitted, time: .shortened)
    }

    /// What each reading means, shown while it's pointed at.
    enum Notes {
        static let die = """
            The temperature of the processor's silicon, from its own sensor: what the key shows. \
            A CPU slows itself down if it nears its maximum, about 100 °C for most Intel chips.
            """
        static let hottestCore = "The hottest of the cores' own sensors, each listed under Cores."
        static let throttled = """
            How much macOS is holding the CPU back to cool it: the biggest cut made by the CPU speed limit, \
            the scheduler limit or the CPUs available. This is the dark red line on the key. \
            The SMC's own CPU Plimit isn't counted.
            """
        static let speedLimit = """
            The share of its full speed macOS lets the CPU run at, to keep it cool or within its power. \
            100% is no limit. pmset -g therm calls it CPU_Speed_Limit.
            """
        static let schedulerLimit = """
            The share of the time macOS lets work run on the CPU; below 100% it makes the CPU idle \
            for the rest, to cool it. pmset calls it CPU_Scheduler_Limit.
            """
        static let availableCPUs = """
            How many of the CPU's threads (logical cores) macOS lets work run on. Fewer than all means \
            some are being rested to cool down. pmset calls it CPU_Available_CPUs.
            """
        static let warning = """
            The warning macOS raises when the Mac is too hot: Normal, Danger or Crisis. \
            None recorded means it hasn't raised one since the Mac started.
            """
        static let thermalState = """
            How hot macOS tells apps the Mac is, so they can do less: Nominal, Fair (warm, fine), \
            Serious or Critical (apps should cut back).
            """
        static let plimit = """
            How far the SMC — the chip that runs the fans and sensors — is limiting the CPU's \
            performance, in performance steps (P-states). 0 is no limit. It's separate from macOS's \
            limits above, so it isn't counted in Throttled. powermetrics shows the same number.
            """
        static let chart = """
            The last 400 readings, one every 2 seconds while the key is on a Stream Deck: about \
            13 minutes, the newest at the right. Each graph has its own scale, named above it. \
            The Plimit's scale grows as higher ones are seen. Point at a moment to read it.
            """
        static let highestPlimit = """
            The highest CPU Plimit seen since KeybowNotes started, and when: a way to learn how far \
            it goes, as Apple doesn't say. It counts readings taken while the key was on a Stream Deck, \
            and each time this window opened.
            """
        static let gpuDie = "The graphics processor's temperature, from its own sensor."
        static let fan = """
            How fast the fan is turning, with the slowest and fastest the SMC lets it run in brackets. \
            The SMC speeds it up as the Mac warms.
            """
        static let cpuLevel = """
            The heat pressure on the CPU, as the SMC reports it to macOS's power management, which \
            sets the limits above from it. Apple doesn't publish the scale: higher is hotter, so \
            compare it with itself over time. powermetrics shows the same number.
            """
        static let gpuLevel = "The same heat pressure, for the graphics processor."
        static let ioLevel = "The same heat pressure, for the chips that handle storage and other input and output."
        static let cores = "Each core's own temperature sensor, in order."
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
