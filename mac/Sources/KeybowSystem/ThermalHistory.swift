import Foundation

/// The key's last readings, for the window's graphs, and the highest CPU
/// Plimit seen since the app started — to learn how far it goes, as its
/// maximum isn't published.
///
/// Readings come every two seconds while the key is on a keypad with a
/// screen, so 400 of them are about the last 13 minutes.
public struct ThermalHistory: Equatable, Sendable {
    public struct Sample: Equatable, Sendable {
        public var time: Date
        public var cpuDie: Double?
        public var speedLimit: Int?
        public var cpuPlimit: Double?

        public init(time: Date, cpuDie: Double?, speedLimit: Int?, cpuPlimit: Double?) {
            self.time = time
            self.cpuDie = cpuDie
            self.speedLimit = speedLimit
            self.cpuPlimit = cpuPlimit
        }

        public init(_ snapshot: ThermalSnapshot, at time: Date) {
            self.init(time: time, cpuDie: snapshot.cpuDie ?? snapshot.hottestCore, speedLimit: snapshot.speedLimit,
                      cpuPlimit: snapshot.cpuPlimit)
        }
    }

    public struct Highest: Equatable, Sendable {
        public var value: Double
        public var time: Date
    }

    public let capacity: Int
    /// Oldest first, at most `capacity`.
    public private(set) var samples: [Sample] = []
    /// The highest CPU Plimit seen, and when — first seen, if it came again.
    public private(set) var highestPlimit: Highest?

    public init(capacity: Int = 400) {
        self.capacity = max(1, capacity)
    }

    /// A reading for the graphs.
    public mutating func append(_ sample: Sample) {
        samples.append(sample)
        if samples.count > capacity { samples.removeFirst(samples.count - capacity) }
        notice(sample.cpuPlimit, at: sample.time)
    }

    /// A Plimit seen outside the graphs' pace — the window's own reading —
    /// counts towards the highest.
    public mutating func notice(_ plimit: Double?, at time: Date) {
        guard let plimit, plimit > (highestPlimit?.value ?? -.infinity) else { return }
        highestPlimit = Highest(value: plimit, time: time)
    }
}
