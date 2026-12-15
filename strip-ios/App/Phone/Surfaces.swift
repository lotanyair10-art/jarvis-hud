import SwiftUI
import UIKit
import AVFoundation

// MARK: trackpad

/// One finger moves the iPad's pointer (faster flicks go further), a tap clicks, two fingers scroll.
final class TrackpadView: UIView {
    var speed = 2.0
    var onMove: ((Double, Double) -> Void)?
    var onScroll: ((Double, Double) -> Void)?
    var onClick: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        let one = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        one.maximumNumberOfTouches = 1
        let two = UIPanGestureRecognizer(target: self, action: #selector(handleScroll(_:)))
        two.minimumNumberOfTouches = 2
        two.maximumNumberOfTouches = 2
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        for g in [one, two, tap] as [UIGestureRecognizer] { addGestureRecognizer(g) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        let accel = 1 + min(2.5, Double(hypot(t.x, t.y)) / 12)
        onMove?(Double(t.x) * speed * accel, Double(t.y) * speed * accel)
    }

    @objc private func handleScroll(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        onScroll?(-Double(t.x) * 2.2, -Double(t.y) * 2.2)   // natural scrolling, like a Mac trackpad
    }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        if g.state == .ended { onClick?() }
    }
}

struct TrackpadSurface: UIViewRepresentable {
    var speed: Double
    var onMove: (Double, Double) -> Void
    var onScroll: (Double, Double) -> Void
    var onClick: () -> Void

    func makeUIView(context: Context) -> TrackpadView { TrackpadView() }

    func updateUIView(_ view: TrackpadView, context: Context) {
        view.speed = speed
        view.onMove = onMove
        view.onScroll = onScroll
        view.onClick = onClick
    }
}

// MARK: mirror

/// The iPad's screen, turned upright. A tap on the picture taps the same spot on the iPad (inside Strip).
final class MirrorContainerView: UIView {
    private let display = UIView()
    private let renderer: MirrorRenderer
    var onTap: ((Double, Double) -> Void)?
    var turns = 0 { didSet { if turns != oldValue { setNeedsLayout() } } }
    var videoSize = CGSize.zero

    init(renderer: MirrorRenderer) {
        self.renderer = renderer
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true
        display.layer.addSublayer(renderer.layer)
        addSubview(display)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let quarter = ((turns % 4) + 4) % 4
        let sideways = quarter % 2 == 1
        display.transform = .identity
        display.bounds = CGRect(origin: .zero, size: sideways ? CGSize(width: bounds.height, height: bounds.width) : bounds.size)
        display.center = CGPoint(x: bounds.midX, y: bounds.midY)
        display.transform = CGAffineTransform(rotationAngle: CGFloat(quarter) * .pi / 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        renderer.layer.frame = display.bounds
        CATransaction.commit()
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard videoSize.width > 0, videoSize.height > 0 else { return }
        let picture = display.convert(AVMakeRect(aspectRatio: videoSize, insideRect: display.bounds), to: self)
        let p = g.location(in: self)
        guard picture.contains(p) else { return }
        onTap?(Double((p.x - picture.minX) / picture.width), Double((p.y - picture.minY) / picture.height))
    }
}

struct MirrorSurface: UIViewRepresentable {
    let hub: PhoneHub
    var turns: Int
    var videoSize: CGSize

    func makeUIView(context: Context) -> MirrorContainerView {
        let view = MirrorContainerView(renderer: hub.renderer)
        let hub = self.hub
        view.onTap = { x, y in hub.tapAt(x, y) }
        return view
    }

    func updateUIView(_ view: MirrorContainerView, context: Context) {
        view.turns = turns
        view.videoSize = videoSize
    }
}
