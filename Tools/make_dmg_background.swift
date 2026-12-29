import AppKit
// Draws the background of the disk image window: white paper, a warning tape arrow and tape along the bottom.
// Usage: make_dmg_background <paper texture> <output.png> <scale>
let size = NSSize(width: 660, height: 420), tapeHeight = 36.0
let scale = Double(CommandLine.arguments[3])!
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = size
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let black = NSColor(srgbRed: 0x16 / 255.0, green: 0x16 / 255.0, blue: 0x16 / 255.0, alpha: 1)
let yellow = NSColor(srgbRed: 1, green: 0.8, blue: 0, alpha: 1)
let all = NSRect(origin: .zero, size: size)

NSColor.white.setFill(); all.fill()
let paper = NSImage(contentsOfFile: CommandLine.arguments[1])!, tile = 240.0
for x in stride(from: 0, to: size.width, by: tile) {
    for y in stride(from: size.height - tile, to: -tile, by: -tile) { paper.draw(in: NSRect(x: x, y: y, width: tile, height: tile)) }
}

/// Fills a shape with yellow and black diagonal stripes.
func tape(_ shape: NSBezierPath, stripe: Double) {
    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    let area = shape.bounds
    yellow.setFill(); area.fill(); black.setFill()
    for x in stride(from: area.minX - area.height, to: area.maxX, by: stripe * 2) {
        let band = NSBezierPath()
        band.move(to: NSPoint(x: x, y: area.minY)); band.line(to: NSPoint(x: x + stripe, y: area.minY))
        band.line(to: NSPoint(x: x + stripe + area.height, y: area.maxY)); band.line(to: NSPoint(x: x + area.height, y: area.maxY))
        band.close(); band.fill()
    }
    NSGraphicsContext.restoreGraphicsState()
}
tape(NSBezierPath(rect: NSRect(x: 0, y: 0, width: size.width, height: tapeHeight)), stripe: 23)

// The arrow, level with the middle of the icons.
let middle = size.height - 205, left = 268.0, right = 392.0, head = 50.0
let arrow = NSBezierPath()
arrow.move(to: NSPoint(x: left, y: middle - 15)); arrow.line(to: NSPoint(x: right - head, y: middle - 15))
arrow.line(to: NSPoint(x: right - head, y: middle - 40)); arrow.line(to: NSPoint(x: right, y: middle))
arrow.line(to: NSPoint(x: right - head, y: middle + 40)); arrow.line(to: NSPoint(x: right - head, y: middle + 15))
arrow.line(to: NSPoint(x: left, y: middle + 15)); arrow.close()
arrow.lineJoinStyle = .round; arrow.lineWidth = 9
black.setStroke(); arrow.stroke()
tape(arrow, stripe: 13)

let centered = NSMutableParagraphStyle(); centered.alignment = .center
NSAttributedString(string: "Drag Busy Drives into Applications", attributes: [
    .font: NSFont.systemFont(ofSize: 26, weight: .bold), .foregroundColor: black, .paragraphStyle: centered, .kern: -0.4,
]).draw(in: NSRect(x: 0, y: size.height - 76, width: size.width, height: 40))
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
