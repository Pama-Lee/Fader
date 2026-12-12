// Renders the 1024px app icon: three faders on a dark rounded square.
import AppKit

let out = CommandLine.arguments[1]
let size: CGFloat = 1024
let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()
let inset: CGFloat = 100
let rect = NSRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let body = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(calibratedRed: 0.17, green: 0.19, blue: 0.24, alpha: 1),
           ending: NSColor(calibratedRed: 0.07, green: 0.08, blue: 0.10, alpha: 1))!.draw(in: body, angle: -90)

let tracks: [(x: CGFloat, knob: CGFloat, color: NSColor)] = [
    (0.32, 0.62, NSColor(calibratedRed: 0.98, green: 0.60, blue: 0.30, alpha: 1)),
    (0.50, 0.34, NSColor(calibratedRed: 0.35, green: 0.78, blue: 0.62, alpha: 1)),
    (0.68, 0.74, NSColor(calibratedRed: 0.45, green: 0.62, blue: 0.98, alpha: 1)),
]
let bottom = rect.minY + 150, top = rect.maxY - 150
for t in tracks {
    let x = rect.minX + rect.width * t.x
    NSColor(white: 1, alpha: 0.16).setFill()
    NSBezierPath(roundedRect: NSRect(x: x - 14, y: bottom, width: 28, height: top - bottom), xRadius: 14, yRadius: 14).fill()
    let y = bottom + (top - bottom) * t.knob
    t.color.setFill()
    NSBezierPath(roundedRect: NSRect(x: x - 14, y: bottom, width: 28, height: y - bottom), xRadius: 14, yRadius: 14).fill()
    NSColor.white.setFill()
    NSBezierPath(roundedRect: NSRect(x: x - 62, y: y - 30, width: 124, height: 60), xRadius: 22, yRadius: 22).fill()
}
image.unlockFocus()
let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
