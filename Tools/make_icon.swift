import AppKit
// Draws the app icon: a drive with an eject mark, framed in warning tape.
// Usage: make_icon <output.png>
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
}
func rounded(_ rect: NSRect, _ radius: Double) -> NSBezierPath { NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius) }

let tile = NSRect(x: 100, y: 100, width: 824, height: 824), corner = 186.0
let tapeWidth = 74.0
let stripe = 62.0 // measured along the edge

// Tape: yellow, with black diagonal stripes.
NSGraphicsContext.saveGraphicsState()
rounded(tile, corner).addClip()
color(0xFFCC00).setFill(); tile.fill()
color(0x161616).setFill()
for x in stride(from: tile.minX - tile.height, to: tile.maxX, by: stripe * 2) {
    let band = NSBezierPath()
    band.move(to: NSPoint(x: x, y: tile.minY)); band.line(to: NSPoint(x: x + stripe, y: tile.minY))
    band.line(to: NSPoint(x: x + stripe + tile.height, y: tile.maxY)); band.line(to: NSPoint(x: x + tile.height, y: tile.maxY))
    band.close(); band.fill()
}
NSGraphicsContext.restoreGraphicsState()

// A thin dark edge, then the orange tile inside it.
let inner = tile.insetBy(dx: tapeWidth, dy: tapeWidth), innerCorner = corner - tapeWidth * 0.8
color(0x161616).setFill(); rounded(inner.insetBy(dx: -11, dy: -11), innerCorner + 9).fill()
NSGradient(starting: color(0xF6A623), ending: color(0xFFC95C))!.draw(in: rounded(inner, innerCorner), angle: 90)

// The drive and eject mark, scaled to fit inside the tape.
let fit = NSAffineTransform()
fit.translateX(by: 512, yBy: 512); fit.scale(by: 0.84); fit.translateX(by: -512, yBy: -512)
fit.concat()
let ink = color(0x3A2606)
ink.setFill(); rounded(NSRect(x: 262, y: 262, width: 500, height: 190), 48).fill()
color(0xFFC95C).setFill()
NSBezierPath(ovalIn: NSRect(x: 654, y: 333, width: 48, height: 48)).fill()
ink.setFill(); ink.setStroke()
let triangle = NSBezierPath()
triangle.move(to: NSPoint(x: 372, y: 600)); triangle.line(to: NSPoint(x: 652, y: 600)); triangle.line(to: NSPoint(x: 512, y: 752))
triangle.close(); triangle.lineJoinStyle = .round; triangle.lineWidth = 36
triangle.fill(); triangle.stroke()
rounded(NSRect(x: 354, y: 502, width: 316, height: 46), 23).fill()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
