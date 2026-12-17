import AppKit
for size in [16,32,128,256,512] {
    for scale in [1,2] {
        let n = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let t = AffineTransform(scale: CGFloat(n)/100)
        (t as NSAffineTransform).concat()
        let rect = NSRect(x: 7, y: 7, width: 86, height: 86)
        NSGradient(starting: .systemIndigo, ending: .systemBlue)!.draw(in: NSBezierPath(roundedRect: rect, xRadius: 20, yRadius: 20), angle: 65)
        NSColor.white.setStroke()
        let path = NSBezierPath()
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.lineWidth = 6
        path.move(to: NSPoint(x: 25,y: 47))
        for (x,y) in [(25,29),(75,29),(75,47),(60,47),(55,40),(45,40),(40,47),(25,47)] {
            path.line(to: NSPoint(x:x,y:y))
        }
        path.move(to: NSPoint(x: 37,y: 65))
        path.line(to: NSPoint(x: 46,y: 56))
        path.line(to: NSPoint(x: 64,y: 74))
        path.stroke()
        let name = "build/Review.iconset/icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: name))
    }
}
