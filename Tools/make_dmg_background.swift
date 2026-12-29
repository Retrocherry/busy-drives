import AppKit
// Draws the background of the disk image window: brushed metal, a plain arrow, and warning tape all the way around.
// Usage: make_dmg_background <metal texture> <output.png> <scale>
let size = NSSize(width: 660, height: 420), tapeWidth = 22.0
let scale = Double(CommandLine.arguments[3])!
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = size
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let black = NSColor(srgbRed: 0x16 / 255.0, green: 0x16 / 255.0, blue: 0x16 / 255.0, alpha: 1)
let yellow = NSColor(srgbRed: 1, green: 0.8, blue: 0, alpha: 1)
let all = NSRect(origin: .zero, size: size)

let metal = NSImage(contentsOfFile: CommandLine.arguments[1])!, tile = 400.0
for x in stride(from: 0, to: size.width, by: tile) {
    for y in stride(from: size.height - tile, to: -tile, by: -tile) { metal.draw(in: NSRect(x: x, y: y, width: tile, height: tile)) }
}
// Light catching the metal.
let light = NSColor.white, shade = NSColor.black
NSGradient(colors: [light.withAlphaComponent(0.5), light.withAlphaComponent(0), shade.withAlphaComponent(0.07), light.withAlphaComponent(0.45)],
           atLocations: [0, 0.38, 0.66, 1], colorSpace: .sRGB)!.draw(in: all, angle: -28)

// The tape: a frame of yellow and black diagonal stripes, with a thin black edge on the inside.
let inside = NSBezierPath(roundedRect: all.insetBy(dx: tapeWidth, dy: tapeWidth), xRadius: 10, yRadius: 10), stripe = 20.0
let frame = NSBezierPath(rect: all)
frame.append(inside); frame.windingRule = .evenOdd
NSGraphicsContext.saveGraphicsState()
frame.addClip()
yellow.setFill(); all.fill(); black.setFill()
for x in stride(from: -size.height, to: size.width, by: stripe * 2) {
    let band = NSBezierPath()
    band.move(to: NSPoint(x: x, y: 0)); band.line(to: NSPoint(x: x + stripe, y: 0))
    band.line(to: NSPoint(x: x + stripe + size.height, y: size.height)); band.line(to: NSPoint(x: x + size.height, y: size.height))
    band.close(); band.fill()
}
NSGraphicsContext.restoreGraphicsState()
black.setStroke(); inside.lineWidth = 2; inside.stroke()

// Apple's own arrow symbol, level with the middle of the icons.
let look = NSImage.SymbolConfiguration(pointSize: 58, weight: .semibold).applying(.init(paletteColors: [black]))
let arrow = NSImage(systemSymbolName: "arrow.right", accessibilityDescription: nil)!.withSymbolConfiguration(look)!
arrow.draw(in: NSRect(x: (size.width - arrow.size.width) / 2, y: size.height - 195 - arrow.size.height / 2,
                      width: arrow.size.width, height: arrow.size.height))
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
