// Draws Sift's icon (Finder-style blue tile, white folder that is also a sieve) to the PNG path given as the first argument. Run by build.sh.
import AppKit
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
func rgb(_ h: Int) -> NSColor { NSColor(red: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1) }
func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double) -> NSBezierPath { NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r) }

// Apple's icon grid: 824pt tile centred in 1024
let top = rgb(0x56B9FF), bottom = rgb(0x1560DC)
NSGradient(starting: top, ending: bottom)!.draw(in: box(100, 100, 824, 824, 186), angle: -90)

// Folder: tab behind, body in front
rgb(0xCDE5FF).set(); box(232, 560, 250, 170, 50).fill()
rgb(0xFAFCFF).set(); box(232, 296, 560, 360, 60).fill()

// Sieve holes: big at the top, small at the bottom, as if the files were being sifted
rgb(0x1F7AEC).set()
for (y, r) in [(566.0, 38.0), (470, 28), (386, 18)] {
    for x in [322.0, 449, 575, 702] { NSBezierPath(ovalIn: NSRect(x: x - r, y: y - r, width: r * 2, height: r * 2)).fill() }
}

try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
