import AppKit
let dir = URL(fileURLWithPath: ".build/Mori.iconset")
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
for base in [16,32,128,256,512] {
    for factor in [1,2] {
        let n = base * factor
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,bitsPerPixel: 0)!
        let gc = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        let c = gc.cgContext
        c.scaleBy(x: CGFloat(n)/1024,y: CGFloat(n)/1024)
        let shape = NSBezierPath(roundedRect: NSRect(x: 82,y: 82,width: 860,height: 860), xRadius: 210, yRadius: 210)
        NSGradient(starting: NSColor(srgbRed: 0.17,green: 0.26,blue: 0.30,alpha: 1), ending: NSColor(srgbRed: 0.045,green: 0.06,blue: 0.11,alpha: 1))!.draw(in: shape,angle: -75)
        c.setLineWidth(70); c.setLineCap(.round); c.setLineJoin(.round)
        c.setStrokeColor(NSColor(srgbRed: 0.40,green: 0.93,blue: 0.76,alpha: 1).cgColor)
        c.move(to: CGPoint(x: 208,y: 472))
        for (x,y) in [(310,472),(398,712),(543,309),(649,582),(710,472),(816,472)] { c.addLine(to: CGPoint(x:x,y:y)) }
        c.strokePath()
        NSGraphicsContext.restoreGraphicsState()
        try bitmap.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent("icon_\(base)x\(base)\(factor==2 ? "@2x" : "").png"))
    }
}
