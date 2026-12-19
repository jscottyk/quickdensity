// Draws the preliminary QuickDensity icon (1024 px master) with AppKit.
// Run: swift icon/make-icon.swift icon/QuickDensity-1024.png
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "QuickDensity-1024.png"
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// macOS icon grid: 824 px body centred in 1024, corner radius ~185.
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)

// Soft drop shadow, then a warm paper-white body.
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow(); shadow.shadowBlurRadius = 28; shadow.shadowOffset = NSSize(width: 0, height: -12)
shadow.shadowColor = NSColor.black.withAlphaComponent(0.30); shadow.set()
NSColor(calibratedRed: 0.965, green: 0.955, blue: 0.935, alpha: 1).setFill(); shape.fill()
NSGraphicsContext.restoreGraphicsState()

NSGraphicsContext.saveGraphicsState()
shape.addClip()
NSGradient(starting: NSColor(calibratedWhite: 1, alpha: 0.9), ending: NSColor(calibratedRed: 0.93, green: 0.92, blue: 0.895, alpha: 1))!
    .draw(in: body, angle: -90)

// Step wedge along the bottom: paper to Dmax in six patches.
let steps: [CGFloat] = [0.93, 0.78, 0.60, 0.42, 0.24, 0.08]
let wedgeY: CGFloat = 170, wedgeH: CGFloat = 150, margin: CGFloat = 150
let w = (size - 2 * margin) / CGFloat(steps.count)
for (i, g) in steps.enumerated() {
    NSColor(calibratedWhite: g, alpha: 1).setFill()
    NSRect(x: margin + CGFloat(i) * w, y: wedgeY, width: w + 0.5, height: wedgeH).fill()
}
NSColor(calibratedWhite: 0, alpha: 0.18).setStroke()
let frame = NSBezierPath(rect: NSRect(x: margin, y: wedgeY, width: size - 2 * margin, height: wedgeH)); frame.lineWidth = 3; frame.stroke()

// Aperture ring over the darkest-but-one patch: the instrument reading a spot.
let cx = margin + 4.5 * w, cy = wedgeY + wedgeH / 2
let ring = NSBezierPath(ovalIn: NSRect(x: cx - 58, y: cy - 58, width: 116, height: 116))
ring.lineWidth = 14; NSColor(calibratedRed: 0.86, green: 0.20, blue: 0.16, alpha: 1).setStroke(); ring.stroke()

// "QD" wordmark.
let font = NSFont.systemFont(ofSize: 400, weight: .heavy)
let rounded = font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 400) } ?? font
let attrs: [NSAttributedString.Key: Any] = [.font: rounded, .foregroundColor: NSColor(calibratedWhite: 0.11, alpha: 1), .kern: -12]
let text = NSAttributedString(string: "QD", attributes: attrs)
let ts = text.size()
text.draw(at: NSPoint(x: (size - ts.width) / 2, y: 365 + (480 - ts.height) / 2))
NSGraphicsContext.restoreGraphicsState()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
