import AppKit

// Render at both Finder scales. The icon labels are drawn by Finder.
let width = 640, height = 400
func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
func caption(_ value: String, _ top: CGFloat, _ size: CGFloat, _ weight: NSFont.Weight, _ color: Int) {
    let line = NSAttributedString(string: value, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: rgb(color)])
    line.draw(at: NSPoint(x: (640 - line.size().width)/2, y: 400 - top - line.size().height))
}
for scale in [1, 2] {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width*scale, pixelsHigh: height*scale,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    (AffineTransform(scale: CGFloat(scale)) as NSAffineTransform).concat()
    NSGradient(starting: rgb(0xeef2ff), ending: rgb(0xf9fbff))!.draw(in: NSRect(x: 0, y: 0, width: 640, height: 400), angle: 90)
    let banner = NSBezierPath(rect: NSRect(x: 0, y: 288, width: 640, height: 112))
    NSGradient(starting: rgb(0x253393), ending: rgb(0x1765db))!.draw(in: banner, angle: 15)
    NSGraphicsContext.saveGraphicsState()
    banner.addClip()
    for r: CGFloat in [29,55,81,107,133,159] {
        rgb(0xbce4ff, 0.24).setStroke()
        NSBezierPath(ovalIn: NSRect(x: 552-r, y: 325-r, width: 2*r, height: 2*r)).stroke()
    }
    for (x,y) in [(552,325),(587,367),(478,358),(530,306)] {
        rgb(0xacffff, 0.92).setFill()
        NSBezierPath(ovalIn: NSRect(x: x-3, y: y-3, width: 6, height: 6)).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    caption("PRadar", 18, 36, .bold, 0xffffff)
    caption("Every review. On your radar.", 66, 15, .medium, 0xe2ecff)
    let arrow = NSBezierPath()
    arrow.lineWidth = 5
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.move(to: NSPoint(x: 274, y: 192))
    arrow.line(to: NSPoint(x: 366, y: 192))
    arrow.move(to: NSPoint(x: 347, y: 211))
    arrow.line(to: NSPoint(x: 366, y: 192))
    arrow.line(to: NSPoint(x: 347, y: 173))
    rgb(0x3263d9).setStroke()
    arrow.stroke()
    caption("Drag PRadar to Applications", 320, 17, .semibold, 0x23355c)
    caption("将 PRadar 拖入「应用程序」文件夹", 349, 13, .regular, 0x516284)
    let file = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("background-\(scale).tiff")
    try bitmap.tiffRepresentation!.write(to: file)
}
