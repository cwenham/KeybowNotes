import Darwin
import Foundation
import IOKit.pwr_mgt

/// How hot the Mac is and how much it's holding the CPU back, at one moment:
/// what `pmset -g therm` and `powermetrics --samplers smc` report, read
/// directly — the kernel, the power manager and the SMC — rather than by
/// starting either, so it's quick when the Mac is busy, and needs no root.
public struct ThermalSnapshot: Equatable, Sendable {
    public struct Fan: Equatable, Sendable {
        public var rpm: Double
        public var minimum: Double?
        public var maximum: Double?

        public init(rpm: Double, minimum: Double? = nil, maximum: Double? = nil) {
            self.rpm = rpm
            self.minimum = minimum
            self.maximum = maximum
        }
    }

    // From the SMC, in °C.
    public var cpuDie: Double?
    public var cores: [Double] = []
    public var gpuDie: Double?
    public var fans: [Fan] = []
    /// How far the SMC is limiting the CPU, in performance steps: what
    /// `powermetrics` calls its "CPU Plimit". 0 for no limit.
    public var cpuPlimit: Double?

    // From the power manager: `pmset -g therm`.
    /// Percent of full speed the CPU may run at.
    public var speedLimit: Int?
    /// Percent of the time the scheduler may run things.
    public var schedulerLimit: Int?
    public var availableCPUs: Int?
    public var totalCPUs: Int?
    /// The thermal warning level, if one has been recorded: 0 normal, 5
    /// danger, 10 crisis.
    public var warningLevel: Int?

    // From the kernel: what `powermetrics` calls thermal levels. Intel only.
    public var cpuThermalLevel: Int?
    public var gpuThermalLevel: Int?
    public var ioThermalLevel: Int?

    public var thermalState: ProcessInfo.ThermalState = .nominal

    public init() {}

    /// The hottest core.
    public var hottestCore: Double? { cores.max() }

    /// How much the CPU is being held back, 0 to 1: the most any of the power
    /// manager's limits takes away — speed, the scheduler's time, or CPUs
    /// taken out of use. 0 when none is known.
    public var throttling: Double {
        var held = 0.0
        if let speedLimit { held = max(held, 1 - Double(speedLimit) / 100) }
        if let schedulerLimit { held = max(held, 1 - Double(schedulerLimit) / 100) }
        if let availableCPUs, let totalCPUs, totalCPUs > 0 {
            held = max(held, 1 - Double(availableCPUs) / Double(totalCPUs))
        }
        return min(1, max(0, held))
    }
}

public protocol ThermalSensors: Sendable {
    /// The CPU's temperature, its Plimit and the limits on it: quick enough
    /// to ask every couple of seconds.
    func glance() -> ThermalSnapshot
    /// Everything there is to show.
    func snapshot() -> ThermalSnapshot
}

/// This Mac's sensors.
public struct MacThermalSensors: ThermalSensors {
    private let smc: SMC

    public init(smc: SMC = .shared) {
        self.smc = smc
    }

    public func glance() -> ThermalSnapshot {
        var snapshot = ThermalSnapshot()
        readLimits(into: &snapshot)
        snapshot.cpuDie = cpuDie()
        if snapshot.cpuDie == nil { snapshot.cores = cores() }
        // For the window's graphs, which the key's readings fill.
        snapshot.cpuPlimit = smc.number(Self.cpuPlimitKey)
        return snapshot
    }

    public func snapshot() -> ThermalSnapshot {
        var snapshot = ThermalSnapshot()
        readLimits(into: &snapshot)
        snapshot.cpuDie = cpuDie()
        snapshot.cores = cores()
        snapshot.gpuDie = first(of: Self.gpuDieKeys)
        snapshot.fans = fans()
        snapshot.cpuPlimit = smc.number(Self.cpuPlimitKey)
        snapshot.cpuThermalLevel = Self.sysctl("machdep.xcpm.cpu_thermal_level")
        snapshot.gpuThermalLevel = Self.sysctl("machdep.xcpm.gpu_thermal_level")
        snapshot.ioThermalLevel = Self.sysctl("machdep.xcpm.io_thermal_level")
        return snapshot
    }

    // MARK: The SMC

    /// The CPU die's temperature, by the keys Macs keep it under, first
    /// found: PECI on Intel Macs (an iMac Pro's "TCXc"), then older names.
    static let cpuDieKeys = ["TCXc", "TCXC", "TC0D", "TC0H"]
    /// Each core: "TC0c", "TC1c", … on Intel Macs.
    static let coreKeys = (0..<32).map { "TC\(String($0, radix: 32).uppercased())c" }
    /// CPU sensors on Apple silicon, whose die is the hottest of them.
    static let appleSiliconCPUKeys = ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0T", "Tp0X", "Tp0b",
                                      "Tp0f", "Tp0j", "Te05", "Te0L", "Te0P", "Te0S"]
    /// The CPU's performance limit, as `powermetrics` reads it (it keeps its
    /// keys back to front: "cASM"). Its GPU limits are "MSAi" and "MSAg",
    /// but which is which isn't yet certain, so they're left out.
    static let cpuPlimitKey = "MSAc"
    static let gpuDieKeys = ["TG0D", "TG0P", "Tg05", "Tg0D", "Tg0L", "Tg0T"]

    /// A temperature a sensor could give: some keys hold an offset or a
    /// placeholder (-127) instead.
    static func plausible(_ celsius: Double) -> Bool { celsius > 5 && celsius < 130 }

    private func first(of keys: [String]) -> Double? {
        for key in keys { if let value = smc.number(key), Self.plausible(value) { return value } }
        return nil
    }

    private func cpuDie() -> Double? {
        if let die = first(of: Self.cpuDieKeys) { return die }
        return Self.appleSiliconCPUKeys.compactMap { smc.number($0) }.filter(Self.plausible).max()
    }

    private func cores() -> [Double] {
        var found: [Double] = []
        for key in Self.coreKeys {
            // Keys run on with no gaps; the first missing one ends them.
            guard let value = smc.number(key) else { break }
            if Self.plausible(value) { found.append(value) }
        }
        return found
    }

    private func fans() -> [ThermalSnapshot.Fan] {
        let count = Int(smc.number("FNum") ?? 0)
        return (0..<min(count, 10)).compactMap { fan in
            guard let rpm = smc.number("F\(fan)Ac") else { return nil }
            return ThermalSnapshot.Fan(rpm: rpm, minimum: smc.number("F\(fan)Mn"), maximum: smc.number("F\(fan)Mx"))
        }
    }

    // MARK: The power manager and the kernel

    private func readLimits(into snapshot: inout ThermalSnapshot) {
        var status: Unmanaged<CFDictionary>?
        if IOPMCopyCPUPowerStatus(&status) == kIOReturnSuccess,
           let limits = status?.takeRetainedValue() as? [String: Any] {
            snapshot.speedLimit = (limits["CPU_Speed_Limit"] as? NSNumber)?.intValue
            snapshot.schedulerLimit = (limits["CPU_Scheduler_Limit"] as? NSNumber)?.intValue
            snapshot.availableCPUs = (limits["CPU_Available_CPUs"] as? NSNumber)?.intValue
        }
        snapshot.totalCPUs = Self.sysctl("hw.logicalcpu_max")
        var level: UInt32 = 0
        if IOPMGetThermalWarningLevel(&level) == kIOReturnSuccess { snapshot.warningLevel = Int(level) }
        snapshot.thermalState = ProcessInfo.processInfo.thermalState
    }

    /// A whole number from the kernel, of whatever width it's kept in.
    static func sysctl(_ name: String) -> Int? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        switch size {
        case 4: return Int(Int32(truncatingIfNeeded: value))
        case 8: return Int(value)
        default: return nil
        }
    }
}
