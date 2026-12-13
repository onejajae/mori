import AppKit
import CoreText

enum BatteryPosition: String, CaseIterable {
    case left = "왼쪽"
    case right = "오른쪽"
}

enum StatusArt {
    // Measured on the supplied 2× menu bar: 46 × 24 pixels plus gap and terminal.
    static let batterySize = NSSize(width: 26, height: 12)
    static let bodyWidth: CGFloat = 23
    static let boltSize = NSSize(width: 5, height: 8)
    static let percentageFont: NSFont = {
        let base = NSFont.systemFont(ofSize: 10, weight: .semibold)
        guard let rounded = base.fontDescriptor.withDesign(.rounded) else { return base }
        return NSFont(descriptor: rounded, size: 10) ?? base
    }()

    private static let shell: CGPath = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 6, y: 0))
        p.addLine(to: CGPoint(x: 17, y: 0))
        p.addCurve(to: CGPoint(x: 23, y: 6), control1: CGPoint(x: 21.9, y: 0), control2: CGPoint(x: 23, y: 1.1))
        p.addCurve(to: CGPoint(x: 17, y: 12), control1: CGPoint(x: 23, y: 10.9), control2: CGPoint(x: 21.9, y: 12))
        p.addLine(to: CGPoint(x: 6, y: 12))
        p.addCurve(to: CGPoint(x: 0, y: 6), control1: CGPoint(x: 1.1, y: 12), control2: CGPoint(x: 0, y: 10.9))
        p.addCurve(to: CGPoint(x: 6, y: 0), control1: CGPoint(x: 0, y: 1.1), control2: CGPoint(x: 1.1, y: 0))
        p.closeSubpath()
        return p
    }()

    // Cache the glyph outlines. Layout uses the ink bounds, not the font's line height.
    private static let digits: [CGPath?] = (0...9).map { digit in
        var code = UniChar(48 + digit)
        var glyph = CGGlyph()
        let font = percentageFont as CTFont
        guard CTFontGetGlyphsForCharacters(font, &code, &glyph, 1) else { return nil }
        return CTFontCreatePathForGlyph(font, glyph, nil)
    }

    private static func drawLevel(_ level: Int, withBolt: Bool, in context: CGContext) {
        let shapes = String(level).compactMap { $0.wholeNumberValue.flatMap { digits[$0] } }
        let step: CGFloat = 6.42
        let compact = withBolt && shapes.count == 3
        let center: CGFloat = withBolt ? 8.93 : bodyWidth / 2
        for (index, shape) in shapes.enumerated() {
            let bounds = shape.boundingBoxOfPath
            let midX: CGFloat = compact ? [3.5, 7.8, 12.8][index] : center + (CGFloat(index) - CGFloat(shapes.count - 1) / 2) * step
            let sx: CGFloat = compact ? 0.76 : 0.965
            let sy: CGFloat = 1.03
            var transform = CGAffineTransform(a: sx, b: 0, c: 0, d: -sy,
                tx: midX - bounds.midX * sx, ty: 5.83 + bounds.midY * sy)
            if let positioned = shape.copy(using: &transform) {
                context.addPath(positioned)
                context.fillPath()
            }
        }
    }

    private static func drawBolt(_ state: Battery.Bolt, inside: Bool, in context: CGContext) {
        guard state != .none else { return }
        context.saveGState()
        defer { context.restoreGState() }
        let centerX: CGFloat = inside ? 18.1 : bodyWidth / 2
        context.translateBy(x: centerX - boltSize.width / 2, y: (batterySize.height - boltSize.height) / 2)
        // Outline and filled versions share a single silhouette, including the tips.
        let mark = CGMutablePath()
        mark.move(to: CGPoint(x: 3.4, y: 0.53))
        mark.addQuadCurve(to: CGPoint(x: 3.85, y: 0.72), control: CGPoint(x: 3.96, y: 0.27))
        mark.addLine(to: CGPoint(x: 2.95, y: 3.26))
        mark.addLine(to: CGPoint(x: 4.58, y: 3.26))
        mark.addQuadCurve(to: CGPoint(x: 4.85, y: 3.94), control: CGPoint(x: 5.18, y: 3.26))
        mark.addLine(to: CGPoint(x: 1.6, y: 7.69))
        mark.addQuadCurve(to: CGPoint(x: 1.15, y: 7.45), control: CGPoint(x: 1.04, y: 8.13))
        mark.addLine(to: CGPoint(x: 2.05, y: 4.74))
        mark.addLine(to: CGPoint(x: 0.42, y: 4.74))
        mark.addQuadCurve(to: CGPoint(x: 0.15, y: 4.06), control: CGPoint(x: -0.18, y: 4.74))
        mark.closeSubpath()
        if state == .outline {
            mark.addLines(between: [CGPoint(x: 2.82, y: 1.79), CGPoint(x: 2.2, y: 3.8),
                                    CGPoint(x: 4.25, y: 3.8), CGPoint(x: 2.18, y: 6.21),
                                    CGPoint(x: 2.8, y: 4.2), CGPoint(x: 0.75, y: 4.2)])
            mark.closeSubpath()
        }
        context.addPath(mark)
        context.fillPath(using: .evenOdd)
    }

    static func batteryIcon(_ battery: Battery, inside: Bool = false) -> NSImage {
        let image = NSImage(size: batterySize, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.setFillColor(NSColor.black.cgColor)
            context.setStrokeColor(NSColor.black.cgColor)
            context.setAlpha(0.6)
            context.move(to: CGPoint(x: 24, y: 4))
            context.addCurve(to: CGPoint(x: 24, y: 8), control1: CGPoint(x: 26, y: 4.5),
                             control2: CGPoint(x: 26, y: 7.5))
            context.closePath()
            context.fillPath()
            context.addPath(shell)
            context.clip()
            let body = CGRect(x: 0, y: 0, width: bodyWidth, height: batterySize.height)
            context.setAlpha(0.52)
            context.fill(body)
            if let value = battery.level {
                let level = min(100, max(0, value))
                let scale = max(1, abs(context.ctm.a))
                let width = floor(body.width * CGFloat(level) / 100 * scale) / scale
                context.setAlpha(1)
                context.fill(CGRect(x: 0, y: 0, width: width, height: body.height))
                context.setBlendMode(.destinationOut)
                context.setAlpha(0.9)
                if inside { drawLevel(level, withBolt: battery.bolt != .none, in: context) }
                drawBolt(battery.bolt, inside: inside, in: context)
            } else {
                context.setBlendMode(.destinationOut)
                context.setAlpha(1)
                context.fill(CGRect(x: 9.5, y: 5.5, width: 4, height: 1))
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    // Stats 3.1.3, StackWidget.drawTwoRows, with monospaced digits disabled.
    static let sensorFont = NSFont.systemFont(ofSize: 10, weight: .light)

    static func image(_ metrics: [Metric], _ sample: Sample) -> NSImage {
        let rows = metrics.filter { $0 != .battery }.map { $0.display(sample).1 as NSString }
        let battery = metrics.contains(.battery) ? batteryIcon(sample.battery, inside: true) : nil
        let batteryLeft = metrics.first == .battery
        let paired = !rows.isEmpty && battery != nil
        // Leave the outside spacing to MenuBarAgent. Reserve half-point precision
        // for the 2× status bar, including the terminal's transparent half point.
        let width: CGFloat = paired ? 51.5 : 28
        let iconX: CGFloat = paired ? (batteryLeft ? 0 : width - batterySize.width) : 1
        let textLimit: CGFloat = paired ? 22.5 : 26
        let style: [NSAttributedString.Key: Any] = [.font: sensorFont, .foregroundColor: NSColor.white]
        let lines = rows.map { value -> NSAttributedString in
            var attributes = style
            if value.size(withAttributes: style).width > textLimit {
                // Preserve the type size and weight for wide readings such as 100%.
                attributes[.font] = NSFont.systemFont(ofSize: 10, weight: .light, width: NSFont.Width(rawValue: -0.14))
            }
            return NSAttributedString(string: value as String, attributes: attributes)
        }
        // Keep the two rows on one axis. Wider readings can use the inner gap
        // without moving the battery or changing the length of the status item.
        let widest = lines.map { $0.size().width }.max() ?? 0
        let offset: CGFloat = max(8.25, (widest - 0.7) / 2)
        let center = paired ? (batteryLeft ? width - offset : offset) : width / 2
        let image = NSImage(size: NSSize(width: width, height: 22), flipped: true) { _ in
            for (index, line) in lines.enumerated() {
                line.draw(at: NSPoint(x: center - line.size().width / 2, y: CGFloat(index) * 9))
            }
            if let battery {
                let rect = CGRect(x: iconX, y: (22 - battery.size.height) / 2, width: battery.size.width, height: battery.size.height)
                battery.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
