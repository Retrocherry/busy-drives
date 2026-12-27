import AppKit
// Draws the app icon: a drive with an eject mark. Usage: make_icon <output.png>
let size = 1024.0
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
}
let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
NSGradient(starting: color(0xF6A623), ending: color(0xFFC95C))!.draw(in: tile, angle: 90)
let ink = color(0x3A2606)
let body = NSBezierPath(roundedRect: NSRect(x: 262, y: 262, width: 500, height: 190), xRadius: 48, yRadius: 48)
ink.setFill(); body.fill()
color(0xFFC95C).setFill()
NSBezierPath(ovalIn: NSRect(x: 654, y: 333, width: 48, height: 48)).fill()
ink.setFill(); ink.setStroke()
let triangle = NSBezierPath()
triangle.move(to: NSPoint(x: 372, y: 600)); triangle.line(to: NSPoint(x: 652, y: 600)); triangle.line(to: NSPoint(x: 512, y: 752))
triangle.close(); triangle.lineJoinStyle = .round; triangle.lineWidth = 36
triangle.fill(); triangle.stroke()
NSBezierPath(roundedRect: NSRect(x: 354, y: 502, width: 316, height: 46), xRadius: 23, yRadius: 23).fill()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
