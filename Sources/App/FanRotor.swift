import SwiftUI
import QuartzCore

struct FanRotor: NSViewRepresentable {
    let rpm: Double?
    let limit: Double?
    let visible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    func makeNSView(context: Context) -> RotorView { RotorView(frame: .zero) }

    func updateNSView(_ view: RotorView, context: Context) {
        let color = Palette.blue.resolve(in: context.environment).cgColor
        if view.blades.backgroundColor != color { view.blades.backgroundColor = color }
        view.setRate(RotorMotion.rate(rpm: rpm, limit: limit, visible: visible, reduced: reduced))
    }

    static func dismantleNSView(_ view: RotorView, coordinator: ()) {
        view.setRate(0)
    }

    final class RotorView: NSView {
        let blades = CALayer()
        private var motion = RotorMotion()
        private let symbol = NSImage(systemSymbolName: "fanblades.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .regular))

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            blades.mask = CALayer()
            layer?.addSublayer(blades)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            needsLayout = true
        }

        override func layout() {
            super.layout()
            guard let symbol, let mask = blades.mask else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            blades.bounds = CGRect(origin: .zero, size: symbol.size)
            blades.position = CGPoint(x: bounds.midX, y: bounds.midY)
            mask.frame = blades.bounds
            mask.contentsScale = window?.backingScaleFactor ?? 1
            mask.contents = symbol.layerContents(forContentsScale: mask.contentsScale)
            CATransaction.commit()
        }

        func setRate(_ rate: Double, at time: CFTimeInterval = CACurrentMediaTime()) {
            guard rate != motion.rate || (rate > 0 && blades.animation(forKey: "rotation") == nil) else { return }
            // Use the same layer clock for the old phase and the next revolution.
            let now = blades.convertTime(time, from: nil)
            motion.change(to: rate, at: now)
            let angle = -2 * Double.pi * motion.turns(at: now)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            blades.setAffineTransform(CGAffineTransform(rotationAngle: angle))
            guard rate > 0 else {
                blades.removeAnimation(forKey: "rotation")
                return
            }
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = angle
            spin.toValue = angle - 2 * Double.pi
            spin.beginTime = now
            spin.duration = 1 / rate
            spin.repeatCount = .infinity
            spin.timingFunction = CAMediaTimingFunction(name: .linear)
            spin.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)
            blades.add(spin, forKey: "rotation")
        }
    }
}
