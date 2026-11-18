// Renders Orchard's app icon (1024×1024 PNG): green gradient squircle with
// a white layered-stack symbol. Usage: swift make-icon.swift out.png [ios]
import AppKit

let out = CommandLine.arguments[1]
let ios = CommandLine.arguments.count > 2   // iOS: full-bleed square, no shadow
let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

let rect: CGRect = ios ? CGRect(x: 0, y: 0, width: size, height: size)
                       : CGRect(x: 100, y: 100, width: 824, height: 824)   // macOS icon grid
let path = CGPath(roundedRect: rect, cornerWidth: ios ? 0 : 185, cornerHeight: ios ? 0 : 185, transform: nil)
if !ios {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(path); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
    ctx.restoreGState()
}
ctx.saveGState()
ctx.addPath(path); ctx.clip()
let colors = [NSColor(red: 0.42, green: 0.86, blue: 0.62, alpha: 1).cgColor,
              NSColor(red: 0.13, green: 0.58, blue: 0.36, alpha: 1).cgColor,
              NSColor(red: 0.05, green: 0.36, blue: 0.27, alpha: 1).cgColor] as CFArray
let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.55, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
// soft top highlight
let hl = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: [NSColor.white.withAlphaComponent(0.22).cgColor, NSColor.white.withAlphaComponent(0).cgColor] as CFArray,
                    locations: [0, 1])!
ctx.drawLinearGradient(hl, start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.midY), options: [])
ctx.restoreGState()

let cfg = NSImage.SymbolConfiguration(pointSize: rect.width * 0.46, weight: .medium)
    .applying(.init(paletteColors: [.white]))
if let sym = NSImage(systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
    let s = sym.size
    let r = CGRect(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2 - rect.height * 0.01, width: s.width, height: s.height)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 20, color: NSColor.black.withAlphaComponent(0.25).cgColor)
    sym.draw(in: r)
    ctx.restoreGState()
}
img.unlockFocus()
let rep = NSBitmapImageRep(cgImage: img.cgImage(forProposedRect: nil, context: nil, hints: nil)!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
