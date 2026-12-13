import SwiftUI
import QuartzCore

// SwiftUI updates the label once per sample. Core Animation interpolates only the arc.
struct UsageRing: NSViewRepresentable {
    let percent: Double?
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> RingView { RingView(frame: .zero) }

    func updateNSView(_ view: RingView, context: Context) {
        view.update(fraction: percent.map { CGFloat($0 / 100) }, color: tint.resolve(in: context.environment).cgColor,
                    animated: !reduceMotion && !context.transaction.disablesAnimations)
    }

    final class RingView: NSView {
        private let track = CAShapeLayer()
        private let progress = CAShapeLayer()
        private var hasReading = false

        override func makeBackingLayer() -> CALayer {
            let backing = CALayer()
            for ring in [track, progress] {
                ring.fillColor = nil
                ring.lineCap = .round
                backing.addSublayer(ring)
            }
            return backing
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            needsLayout = true
        }

        override func layout() {
            super.layout()
            let diameter = min(bounds.width, bounds.height)
            guard diameter > 0 else { return }
            let width = diameter * 5 / 52
            let path = CGMutablePath()
            path.addArc(center: CGPoint(x: bounds.width / 2, y: bounds.height / 2),
                        radius: (diameter - width) / 2,
                        startAngle: .pi / 2, endAngle: -3 * .pi / 2, clockwise: true)

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for ring in [track, progress] {
                ring.frame = bounds
                ring.contentsScale = window?.backingScaleFactor ?? layer?.contentsScale ?? 1
                ring.lineWidth = width
                ring.path = path
            }
            CATransaction.commit()
        }

        func update(fraction: CGFloat?, color: CGColor, animated: Bool) {
            let target = fraction ?? 0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }

            if progress.strokeColor != color {
                progress.strokeColor = color
                track.strokeColor = color.copy(alpha: 0.3)
            }
            if !animated || fraction == nil || !hasReading {
                progress.removeAnimation(forKey: "strokeEnd")
            } else if progress.strokeEnd != target {
                // If a new sample interrupts a transition, continue from the visible arc.
                let animation = CABasicAnimation(keyPath: "strokeEnd")
                animation.fromValue = progress.presentation()?.strokeEnd ?? progress.strokeEnd
                animation.toValue = target
                animation.duration = 0.28
                animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
                progress.add(animation, forKey: "strokeEnd")
            }
            progress.strokeEnd = target
            hasReading = fraction != nil
        }
    }
}
