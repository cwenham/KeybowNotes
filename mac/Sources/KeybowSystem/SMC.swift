import Foundation
import IOKit

/// The Mac's System Management Controller: its temperature sensors, fans and
/// the like, read by their four-letter keys ("TCXc", "F0Ac") through the
/// AppleSMC driver. No root needed, and a read takes about half a
/// millisecond, so it's quick even when the Mac is struggling — far quicker
/// than starting `powermetrics`.
///
/// Which keys there are depends on the Mac. Values come back as numbers in
/// whatever form the key keeps them; those not understood are nil.
public final class SMC: @unchecked Sendable {
    public static let shared = SMC()

    private let lock = NSLock()
    private var connection: io_connect_t = 0
    private var opened = false
    /// Each key's size and type, asked once.
    private var infos: [UInt32: KeyInfo] = [:]

    public init() {}

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    /// A key's value as a number, or nil if there's no such key here.
    public func number(_ key: String) -> Double? {
        guard let code = Self.code(key) else { return nil }
        return lock.withLock {
            guard open(), let info = info(code), let bytes = read(code, info) else { return nil }
            return Self.decode(bytes, type: info.dataType)
        }
    }

    /// Several keys' values, in one go; keys not here are left out.
    public func numbers(_ keys: [String]) -> [String: Double] {
        var found: [String: Double] = [:]
        for key in keys { found[key] = number(key) }
        return found
    }

    // MARK: - The driver

    /// The structure the driver takes and gives back, laid out as its C
    /// `SMCKeyData_t` is: 80 bytes. Padding is spelt out, since Swift packs a
    /// nested struct to its size, not its stride, as C doesn't.
    private struct KeyData {
        var key: UInt32 = 0
        var version: (UInt8, UInt8, UInt8, UInt8, UInt16) = (0, 0, 0, 0, 0)
        var limits: (UInt16, UInt16, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0)
        var info = KeyInfo()
        var result: UInt8 = 0
        var status: UInt8 = 0
        var command: UInt8 = 0
        var padding: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
    }

    private struct KeyInfo {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var attributes: UInt8 = 0
        var padding: (UInt8, UInt8, UInt8) = (0, 0, 0)
    }

    private static let readBytes: UInt8 = 5
    private static let readInfo: UInt8 = 9
    private static let structMethod: UInt32 = 2

    private func open() -> Bool {
        if opened { return connection != 0 }
        opened = true
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        if IOServiceOpen(service, mach_task_self_, 0, &connection) != kIOReturnSuccess { connection = 0 }
        return connection != 0
    }

    private func call(_ input: inout KeyData) -> KeyData? {
        assert(MemoryLayout<KeyData>.size == 80)
        var output = KeyData()
        var size = MemoryLayout<KeyData>.size
        let result = IOConnectCallStructMethod(connection, Self.structMethod, &input, MemoryLayout<KeyData>.size,
                                               &output, &size)
        return result == kIOReturnSuccess && output.result == 0 ? output : nil
    }

    private func info(_ code: UInt32) -> KeyInfo? {
        if let known = infos[code] { return known }
        var input = KeyData()
        input.key = code
        input.command = Self.readInfo
        guard let output = call(&input), output.info.dataSize > 0, output.info.dataSize <= 32 else { return nil }
        infos[code] = output.info
        return output.info
    }

    private func read(_ code: UInt32, _ info: KeyInfo) -> [UInt8]? {
        var input = KeyData()
        input.key = code
        input.info.dataSize = info.dataSize
        input.command = Self.readBytes
        guard let output = call(&input) else { return nil }
        return withUnsafeBytes(of: output.bytes) { Array($0.prefix(Int(info.dataSize))) }
    }

    // MARK: - Keys and values

    /// "TCXc" as the driver wants it: four ASCII letters, big-endian.
    static func code(_ key: String) -> UInt32? {
        let letters = Array(key.utf8)
        guard letters.count == 4 else { return nil }
        return letters.reduce(0) { $0 << 8 | UInt32($1) }
    }

    /// A type's four letters, as a number.
    private static func tag(_ letters: String) -> UInt32 { code(letters) ?? 0 }

    /// A value by its type: the forms temperatures, fans and counts are kept in.
    static func decode(_ bytes: [UInt8], type: UInt32) -> Double? {
        func big(_ count: Int) -> UInt64? {
            guard bytes.count >= count else { return nil }
            return bytes.prefix(count).reduce(0) { $0 << 8 | UInt64($1) }
        }
        switch type {
        case tag("sp78"):   // Signed, 8 fraction bits: temperatures on Intel Macs.
            return big(2).map { Double(Int16(bitPattern: UInt16($0))) / 256 }
        case tag("fp88"):   // Unsigned, 8 fraction bits: the SMC's performance limits.
            return big(2).map { Double($0) / 256 }
        case tag("fpe2"):   // Unsigned, 2 fraction bits: older fans.
            return big(2).map { Double($0) / 4 }
        case tag("flt "):   // A float, as the SMC keeps it: little-endian.
            guard bytes.count >= 4 else { return nil }
            let bits = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            return Double(Float(bitPattern: bits))
        case tag("ui8 "): return big(1).map { Double($0) }
        case tag("ui16"): return big(2).map { Double($0) }
        case tag("ui32"): return big(4).map { Double($0) }
        default: return nil
        }
    }
}
