import Foundation

public enum KeybowEvent: Equatable, Sendable {
    case connected(path: String)
    case disconnected(reason: String)
    case message(DeviceMessage)
    /// Back or Cancel, from a keypad with keys of its own for them.
    case navigate(KeypadNavigation)
    /// A pinned key, by its place among them: run at once.
    case pinned(Int)
}

/// A keypad, as the selection driver sees it: key events in, what to show out.
/// A Keybow's link is a `KeybowConnection`; a Stream Deck's draws its keys.
public protocol KeypadConnection: AnyObject, Sendable {
    /// One consumer: the selection driver.
    var events: AsyncStream<KeybowEvent> { get }
    func start()
    func stop()
    func send(_ command: HostCommand)
    /// True for a keypad that draws its keys from `show(_:)` rather than
    /// lighting them from `send(.leds…)`.
    var drawsKeys: Bool { get }
    /// The whole state, for a keypad that draws its keys. Called whenever the
    /// lights would be worked out: often, so it should be cheap when nothing changed.
    func show(_ view: KeypadView)
    /// 0.05 to 1, for a keypad whose brightness is its own (a screen's backlight).
    func setBrightness(_ value: Double)
}

extension KeypadConnection {
    public var drawsKeys: Bool { false }
    public func show(_ view: KeypadView) {}
    public func setBrightness(_ value: Double) {}
}

/// Keeps a connection to a keypad alive: finds the device, holds the data port
/// open, sends heartbeats, and reconnects after unplugging or sleep. Given a
/// serial number, only that keypad; else the first found.
///
/// Events arrive on `events`; commands go out through `send(_:)`. Everything is
/// serialised on a private queue, so it is safe to call from anywhere.
///
/// `events` is an `AsyncStream`, which has **one** consumer: two `for await`
/// loops over it compete and each sees only some of the events. When something
/// else needs the same news, republish it (see `SelectionDriver`).
public final class KeybowConnection: KeypadConnection, @unchecked Sendable {
    public struct Timings: Sendable {
        /// How often to look for the device while disconnected, and to ping while connected.
        public var tick: TimeInterval = 1.0
        /// Ping at most this often.
        public var heartbeat: TimeInterval = 2.0
        /// Give up on a connection that has said nothing for this long.
        public var silenceTimeout: TimeInterval = 8.0

        public init() {}
    }

    private let queue = DispatchQueue(label: "KeybowConnection")
    private let timings: Timings
    /// The keypad's unique ID, or nil for whichever is found first.
    public let serial: String?
    private let pluggedIn: PluggedInKeypads
    private var found: KeypadDevice?

    private var port: SerialPort?
    private var readSource: DispatchSourceRead?
    private var timer: DispatchSourceTimer?
    private var assembler = LineAssembler()
    private var lastHeard = Date.distantPast
    private var lastPinged = Date.distantPast
    private var continuation: AsyncStream<KeybowEvent>.Continuation?

    public let events: AsyncStream<KeybowEvent>

    public init(serial: String? = nil, timings: Timings = Timings(), pluggedIn: PluggedInKeypads = .shared) {
        self.serial = serial
        self.pluggedIn = pluggedIn
        self.timings = timings
        var capturedContinuation: AsyncStream<KeybowEvent>.Continuation!
        self.events = AsyncStream { capturedContinuation = $0 }
        self.continuation = capturedContinuation
    }

    public var isConnected: Bool {
        queue.sync { port != nil }
    }

    /// The keypad last connected to.
    public var device: KeypadDevice? {
        queue.sync { found }
    }

    private func candidate() -> KeypadDevice? {
        pluggedIn.boards.first { serial == nil || $0.serial == serial }
    }

    public func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(deadline: .now(), repeating: timings.tick, leeway: .milliseconds(100))
            source.setEventHandler { [weak self] in self?.tick() }
            source.resume()
            timer = source
        }
    }

    public func stop() {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            teardown(reason: "stopped")
            continuation?.finish()
            continuation = nil
        }
    }

    public func send(_ command: HostCommand) {
        queue.async { [self] in
            guard let port else { return }
            do {
                try port.write(line: command.line)
            } catch {
                teardown(reason: "write failed: \(error)")
            }
        }
    }

    // MARK: - Private

    private func tick() {
        guard port != nil else {
            attemptConnect()
            return
        }

        // Has the device been unplugged, or come back on another port?
        if let path = port?.path, pluggedIn.boards.first(where: { $0.serial == found?.serial })?.dataPort != path {
            teardown(reason: "device disappeared")
            return
        }

        let now = Date()
        if now.timeIntervalSince(lastHeard) > timings.silenceTimeout {
            teardown(reason: "no reply for \(Int(timings.silenceTimeout))s")
            return
        }
        if now.timeIntervalSince(lastPinged) >= timings.heartbeat {
            lastPinged = now
            if let port {
                do {
                    try port.write(line: HostCommand.ping.line)
                } catch {
                    teardown(reason: "write failed: \(error)")
                }
            }
        }
    }

    private func attemptConnect() {
        guard let candidate = candidate() else { return }
        do {
            let opened = try SerialPort(path: candidate.dataPort)
            port = opened
            found = candidate
            assembler = LineAssembler()
            lastHeard = Date()
            lastPinged = .distantPast

            let source = DispatchSource.makeReadSource(fileDescriptor: opened.descriptor, queue: queue)
            source.setEventHandler { [weak self] in self?.readIncoming() }
            source.resume()
            readSource = source

            continuation?.yield(.connected(path: opened.path))
            // Say hello immediately rather than waiting for the heartbeat: the
            // firmware answers with HELLO, which tells us the protocol version.
            try opened.write(line: HostCommand.ping.line)
            lastPinged = Date()
        } catch {
            continuation?.yield(.disconnected(reason: "\(error)"))
            port = nil
        }
    }

    private func readIncoming() {
        guard let port else { return }
        let data = port.readAvailable()
        guard !data.isEmpty else { return }
        lastHeard = Date()
        for line in assembler.append(data) {
            continuation?.yield(.message(DeviceMessage(line: line)))
        }
    }

    private func teardown(reason: String) {
        readSource?.cancel()
        readSource = nil
        guard port != nil else { return }
        port = nil
        continuation?.yield(.disconnected(reason: reason))
    }
}
