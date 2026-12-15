import Foundation
import Network

/// How the iPhone and the iPad talk.
///
/// The iPhone advertises a Bonjour service; the iPad app (control) and the iPad's screen-broadcast extension (video)
/// find it and connect over TCP, on the same Wi-Fi or directly over peer-to-peer Wi-Fi.
/// Every frame on the wire is: 1 byte kind, 4 bytes big-endian length, then the payload.
enum Wire {
    static let serviceType = "_strip._tcp"

    static func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        let params = NWParameters(tls: nil, tcp: tcp)
        params.includePeerToPeer = true
        return params
    }
}

enum FrameKind: UInt8 {
    case control = 1       // a JSON `Msg`
    case videoFormat = 2   // H.264 parameter sets: [u16 length][SPS][u16 length][PPS]
    case videoFrame = 3    // [u8 orientation][H.264 sample, 4-byte length-prefixed NAL units]
}

/// One control message. `t` is the kind; only the fields that kind needs are set.
///   phone → iPad: move, scroll (dx, dy) · click · tapAt (x, y in 0…1) · key (k) · type (text) · open (text) · notes (text)
///   iPad → phone: hello (role, name) · state · toast (text)
///   phone → broadcast: keyframe
struct Msg: Codable {
    var t: String
    var dx: Double?
    var dy: Double?
    var x: Double?
    var y: Double?
    var k: String?
    var text: String?
    var role: String?
    var name: String?
    var state: HostState?

    init(_ t: String) { self.t = t }

    static func key(_ k: String) -> Msg { var m = Msg("key"); m.k = k; return m }
    static func decode(_ data: Data) -> Msg? { try? JSONDecoder().decode(Msg.self, from: data) }
}

/// What the iPad shows, for the phone's second screen.
struct HostState: Codable, Equatable {
    var title = ""
    var url = ""
    var canBack = false
    var canForward = false
    var battery = -1
    var notes = ""
}

/// A TCP connection that carries whole frames.
final class FramedConnection {
    let connection: NWConnection
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var pending = 0
    private var closed = false

    var onReady: (() -> Void)?
    var onFrame: ((FrameKind, Data) -> Void)?
    var onClose: (() -> Void)?

    init(_ connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    /// Frames handed to the network that it hasn't taken yet: the video sender skips frames while this is high.
    var pendingSends: Int {
        lock.lock(); defer { lock.unlock() }
        return pending
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.onReady?()
            case .failed, .cancelled, .waiting: self?.close()
            default: break
            }
        }
        connection.start(queue: queue)
        readHeader()
    }

    func send(_ kind: FrameKind, _ payload: Data) {
        var frame = Data(capacity: payload.count + 5)
        frame.append(kind.rawValue)
        let n = UInt32(payload.count)
        frame.append(contentsOf: [UInt8((n >> 24) & 0xff), UInt8((n >> 16) & 0xff), UInt8((n >> 8) & 0xff), UInt8(n & 0xff)])
        frame.append(payload)
        lock.lock(); pending += 1; lock.unlock()
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.lock.lock(); self.pending -= 1; self.lock.unlock()
            if error != nil { self.close() }
        })
    }

    func send(_ msg: Msg) {
        if let data = try? JSONEncoder().encode(msg) { send(.control, data) }
    }

    func close() {
        lock.lock()
        let wasClosed = closed
        closed = true
        lock.unlock()
        guard !wasClosed else { return }
        connection.cancel()
        onClose?()
    }

    private func readHeader() {
        connection.receive(minimumIncompleteLength: 5, maximumLength: 5) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            guard let data, data.count == 5, error == nil else {
                if isComplete || error != nil { self.close() } else { self.readHeader() }
                return
            }
            let bytes = [UInt8](data)
            let length = Int(bytes[1]) << 24 | Int(bytes[2]) << 16 | Int(bytes[3]) << 8 | Int(bytes[4])
            guard length <= 16_000_000 else { self.close(); return }
            if length == 0 {
                self.deliver(bytes[0], Data())
                self.readHeader()
            } else {
                self.readBody(kind: bytes[0], length: length)
            }
        }
    }

    private func readBody(kind: UInt8, length: Int) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, error in
            guard let self else { return }
            guard let data, data.count == length, error == nil else { self.close(); return }
            self.deliver(kind, data)
            self.readHeader()
        }
    }

    private func deliver(_ kind: UInt8, _ data: Data) {
        if let k = FrameKind(rawValue: kind) { onFrame?(k, data) }
    }
}

/// Finds iPhones running Strip.
final class PhoneBrowser {
    private let queue: DispatchQueue
    private var browser: NWBrowser?
    var onChange: (([NWEndpoint]) -> Void)?

    init(queue: DispatchQueue) { self.queue = queue }

    var current: [NWEndpoint] {
        (browser?.browseResults.map(\.endpoint) ?? []).sorted { $0.debugDescription < $1.debugDescription }
    }

    func start() {
        let params = NWParameters()
        params.includePeerToPeer = true
        let b = NWBrowser(for: .bonjour(type: Wire.serviceType, domain: nil), using: params)
        b.browseResultsChangedHandler = { [weak self] _, _ in
            guard let self else { return }
            self.onChange?(self.current)
        }
        b.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.restart() }
        }
        b.start(queue: queue)
        browser = b
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }

    private func restart() {
        stop()
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.start() }
    }
}

/// Keeps one connection to the first iPhone found, and dials again whenever it drops.
/// Used by the iPad app (role "control") and by the broadcast extension (role "video").
final class PhoneDialer {
    private let role: String
    private let deviceName: String
    private let queue: DispatchQueue
    private let browser: PhoneBrowser
    private let lock = NSLock()
    private var conn: FramedConnection?
    private var ready = false
    private var running = false   // touched on `queue` only

    var onReady: ((String) -> Void)?   // the phone's name; called on `queue`
    var onClosed: (() -> Void)?        // called on `queue`
    var onMessage: ((Msg) -> Void)?    // called on `queue`

    init(role: String, deviceName: String, queue: DispatchQueue) {
        self.role = role
        self.deviceName = deviceName
        self.queue = queue
        self.browser = PhoneBrowser(queue: queue)
    }

    var isReady: Bool {
        lock.lock(); defer { lock.unlock() }
        return ready
    }

    var pendingSends: Int { current?.pendingSends ?? 0 }

    private var current: FramedConnection? {
        lock.lock(); defer { lock.unlock() }
        return conn
    }

    private func setConn(_ c: FramedConnection?, ready r: Bool) {
        lock.lock(); conn = c; ready = r; lock.unlock()
    }

    func start() {
        queue.async {
            self.running = true
            self.browser.onChange = { [weak self] endpoints in self?.dial(endpoints) }
            self.browser.start()
        }
    }

    func stop() {
        queue.async {
            self.running = false
            self.browser.stop()
            let c = self.current
            self.setConn(nil, ready: false)
            c?.close()
        }
    }

    func send(_ msg: Msg) { current?.send(msg) }
    func send(_ kind: FrameKind, _ data: Data) { current?.send(kind, data) }

    private func dial(_ endpoints: [NWEndpoint]) {
        guard running, current == nil, let endpoint = endpoints.first else { return }
        var name = "iPhone"
        if case let .service(name: n, type: _, domain: _, interface: _) = endpoint { name = n }
        let fc = FramedConnection(NWConnection(to: endpoint, using: Wire.parameters()), queue: queue)
        let id = ObjectIdentifier(fc)
        setConn(fc, ready: false)

        fc.onReady = { [weak self] in
            guard let self, let c = self.current, ObjectIdentifier(c) == id else { return }
            var hello = Msg("hello")
            hello.role = self.role
            hello.name = self.deviceName
            c.send(hello)
            self.setConn(c, ready: true)
            self.onReady?(name)
        }
        fc.onFrame = { [weak self] kind, data in
            if kind == .control, let m = Msg.decode(data) { self?.onMessage?(m) }
        }
        fc.onClose = { [weak self] in
            self?.queue.async {
                guard let self, let c = self.current, ObjectIdentifier(c) == id else { return }
                let wasReady = self.isReady
                self.setConn(nil, ready: false)
                if wasReady { self.onClosed?() }
                self.queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    guard let self else { return }
                    self.dial(self.browser.current)
                }
            }
        }
        fc.start()
    }
}
