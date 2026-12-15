import Foundation
import Network
import UIKit

/// The iPhone side: advertises itself, accepts the iPad app (control) and the iPad's screen broadcast (video),
/// sends trackpad / key / text messages and keeps what the iPad reports for the second screen.
final class PhoneHub: ObservableObject {
    @Published private(set) var connected = false
    @Published private(set) var hostName = ""
    @Published private(set) var state = HostState()
    @Published private(set) var mirroring = false
    @Published private(set) var turns = 0            // quarter turns that make the mirrored picture upright
    @Published private(set) var videoSize = CGSize.zero
    @Published private(set) var toast: String?

    let renderer = MirrorRenderer()
    private let queue = DispatchQueue(label: "strip.phone")
    private var listener: NWListener?
    private var all: [ObjectIdentifier: FramedConnection] = [:]   // queue only
    private var control: FramedConnection?                         // queue only
    private var video: FramedConnection?                           // queue only
    private var started = false
    private var serviceName = "iPhone"
    private var toastWork: DispatchWorkItem?
    private var notesWork: DispatchWorkItem?
    private let tapFeedback = UIImpactFeedbackGenerator(style: .light)

    func start() {
        guard !started else { return }
        started = true
        serviceName = UIDevice.current.name
        renderer.onFormat = { [weak self] size in DispatchQueue.main.async { self?.videoSize = size } }
        renderer.onOrientation = { [weak self] o in
            let turns = [1: 0, 6: 1, 3: 2, 8: 3][Int(o)] ?? 0   // CGImagePropertyOrientation → clockwise quarter turns
            DispatchQueue.main.async { self?.turns = turns }
        }
        renderer.onNeedKeyframe = { [weak self] in self?.queue.async { self?.requestKeyframe() } }
        queue.async { self.listen() }
    }

    // MARK: sending (from the UI, on the main thread)

    func send(_ m: Msg) { queue.async { self.control?.send(m) } }

    func move(_ dx: Double, _ dy: Double) { var m = Msg("move"); m.dx = dx; m.dy = dy; send(m) }
    func scroll(_ dx: Double, _ dy: Double) { var m = Msg("scroll"); m.dx = dx; m.dy = dy; send(m) }
    func click() { tapFeedback.impactOccurred(); send(Msg("click")) }
    func tapAt(_ x: Double, _ y: Double) { tapFeedback.impactOccurred(); var m = Msg("tapAt"); m.x = x; m.y = y; send(m) }
    func key(_ k: String) { tapFeedback.impactOccurred(intensity: 0.6); send(.key(k)) }
    func type(_ text: String) { var m = Msg("type"); m.text = text; send(m) }
    func open(_ text: String) { var m = Msg("open"); m.text = text; send(m) }

    func setNotes(_ text: String) {
        notesWork?.cancel()
        let work = DispatchWorkItem { [weak self] in var m = Msg("notes"); m.text = text; self?.send(m) }
        notesWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func show(_ text: String?) {
        toast = text
        toastWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.toast = nil }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: work)
    }

    // MARK: network (on `queue`)

    private func listen() {
        do {
            let l = try NWListener(using: Wire.parameters())
            l.service = NWListener.Service(name: serviceName, type: Wire.serviceType)
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.stateUpdateHandler = { [weak self] st in
                if case .failed = st { self?.relisten() }
            }
            l.start(queue: queue)
            listener = l
        } catch {
            relisten()
        }
    }

    private func relisten() {
        listener?.cancel()
        listener = nil
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.listen() }
    }

    private func accept(_ c: NWConnection) {
        let fc = FramedConnection(c, queue: queue)
        let id = ObjectIdentifier(fc)
        all[id] = fc
        fc.onFrame = { [weak self, weak fc] kind, data in
            guard let self, let fc else { return }
            self.handle(kind, data, from: fc)
        }
        fc.onClose = { [weak self] in
            self?.queue.async {
                guard let self else { return }
                self.all[id] = nil
                if let c = self.control, ObjectIdentifier(c) == id {
                    self.control = nil
                    DispatchQueue.main.async { self.connected = false }
                }
                if let v = self.video, ObjectIdentifier(v) == id {
                    self.video = nil
                    self.renderer.reset()
                    DispatchQueue.main.async { self.mirroring = false }
                }
            }
        }
        fc.start()
    }

    private func handle(_ kind: FrameKind, _ data: Data, from fc: FramedConnection) {
        switch kind {
        case .control:
            guard let m = Msg.decode(data) else { return }
            switch m.t {
            case "hello" where m.role == "video":
                if let old = video, old !== fc { old.close() }
                video = fc
                renderer.reset()
                DispatchQueue.main.async { self.mirroring = true }
            case "hello":
                if let old = control, old !== fc { old.close() }
                control = fc
                let name = m.name ?? "iPad"
                DispatchQueue.main.async { self.connected = true; self.hostName = name }
            case "state":
                if let s = m.state { DispatchQueue.main.async { self.state = s } }
            case "toast":
                let text = m.text
                DispatchQueue.main.async { self.show(text) }
            default:
                break
            }
        case .videoFormat:
            renderer.setFormat(data)
        case .videoFrame:
            renderer.enqueue(data)
        }
    }

    private func requestKeyframe() {
        renderer.dropUntilKeyframe()
        video?.send(Msg("keyframe"))
    }
}
