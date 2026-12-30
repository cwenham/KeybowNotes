import Foundation
import IOKit
import IOKit.hid
import IOKit.serial

/// The keypads plugged in, kept up to date by the IO registry's own news of
/// devices coming and going.
///
/// Finding them means going through the registry, which takes milliseconds.
/// Every connection asks each second, so it's done once and remembered until
/// something is plugged in or unplugged.
public final class PluggedInKeypads: @unchecked Sendable {
    public static let shared = PluggedInKeypads()

    private let look: @Sendable () -> [KeypadDevice]
    private let listens: Bool
    private let settleTime: TimeInterval

    /// Everything below is touched only on this queue.
    private let queue = DispatchQueue(label: "PluggedInKeypads")
    private var known: [KeypadDevice]?
    private var handlers: [@Sendable () -> Void] = []
    private var settling: DispatchWorkItem?
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []

    /// `look` finds them. Tests give their own, and no `listens`: they bring
    /// the news themselves, with `somethingChanged()`.
    init(listens: Bool = true, settleTime: TimeInterval = 1,
         look: @escaping @Sendable () -> [KeypadDevice] = { KeypadDevice.connected() }) {
        self.listens = listens
        self.settleTime = settleTime
        self.look = look
    }

    deinit {
        iterators.forEach { IOObjectRelease($0) }
        if let port { IONotificationPortDestroy(port) }
    }

    /// Boards with their data port up, and Stream Decks, as of the last news.
    public var all: [KeypadDevice] {
        queue.sync { current() }
    }

    /// The boards alone: those with a serial port to talk over.
    public var boards: [KeypadDevice] { all.filter(\.model.isBoard) }

    /// Calls `handler` on the main queue whenever `all` changes.
    public func onChange(_ handler: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            handlers.append(handler)
            _ = current()
        }
    }

    /// Something was plugged in or unplugged, perhaps a keypad. Looks at once,
    /// and again shortly after: a board's two ports arrive one at a time.
    func somethingChanged() {
        queue.async { [self] in
            lookAgain()
            settling?.cancel()
            let again = DispatchWorkItem { [weak self] in self?.lookAgain() }
            settling = again
            queue.asyncAfter(deadline: .now() + settleTime, execute: again)
        }
    }

    // MARK: - On the queue

    /// Listens before the first look, so nothing slips in between.
    private func current() -> [KeypadDevice] {
        if let known { return known }
        if listens { listen() }
        let found = look()
        known = found
        return found
    }

    private func lookAgain() {
        let before = known
        let found = look()
        known = found
        guard found != before else { return }
        for handler in handlers { DispatchQueue.main.async(execute: handler) }
    }

    private func listen() {
        guard port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        IONotificationPortSetDispatchQueue(port, queue)
        for news in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            for matching in [Self.serialPorts(), Self.streamDecks()] {
                guard let matching else { continue }
                var iterator: io_iterator_t = 0
                let result = IOServiceAddMatchingNotification(port, news, matching, { context, iterator in
                    PluggedInKeypads.drain(iterator)
                    guard let context else { return }
                    Unmanaged<PluggedInKeypads>.fromOpaque(context).takeUnretainedValue().somethingChanged()
                }, Unmanaged.passUnretained(self).toOpaque(), &iterator)
                guard result == KERN_SUCCESS else { continue }
                // It tells of the next one only once these are gone through.
                Self.drain(iterator)
                iterators.append(iterator)
            }
        }
    }

    private static func drain(_ iterator: io_iterator_t) {
        while case let service = IOIteratorNext(iterator), service != 0 { IOObjectRelease(service) }
    }

    private static func serialPorts() -> CFDictionary? {
        guard let matching = IOServiceMatching(kIOSerialBSDServiceValue) as NSMutableDictionary? else { return nil }
        matching[kIOSerialBSDTypeKey] = kIOSerialBSDAllTypes
        return matching
    }

    private static func streamDecks() -> CFDictionary? {
        guard let matching = IOServiceMatching(kIOHIDDeviceKey) as NSMutableDictionary? else { return nil }
        matching[kIOHIDVendorIDKey] = StreamDeckModel.vendorID
        return matching
    }
}
