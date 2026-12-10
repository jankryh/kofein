// make_icon.swift — renders Kofein app icon (1024px PNG) from SF Symbol on a macOS-style squircle.
// Usage: swift make_icon.swift out.png
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let S: CGFloat = 1024
let img = NSImage(size: NSSize(width: S, height: S))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

// macOS Big Sur+ icon grid: 824px squircle centered, with soft shadow
let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: S - 2 * inset, height: S - 2 * inset)
let path = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
NSColor.black.setFill(); path.fill()
ctx.restoreGState()

// warm coffee gradient
path.addClip()
let grad = NSGradient(colors: [
    NSColor(calibratedRed: 0.98, green: 0.80, blue: 0.52, alpha: 1),   // crema
    NSColor(calibratedRed: 0.80, green: 0.47, blue: 0.22, alpha: 1),   // caramel
    NSColor(calibratedRed: 0.42, green: 0.22, blue: 0.11, alpha: 1),   // espresso
])!
grad.draw(in: rect, angle: -90)

// subtle top highlight
let hl = NSGradient(colors: [NSColor.white.withAlphaComponent(0.28), NSColor.white.withAlphaComponent(0)])!
hl.draw(in: CGRect(x: rect.minX, y: rect.midY, width: rect.width, height: rect.height / 2), angle: -90)

// SF Symbol cup, white, with soft shadow
let cfg = NSImage.SymbolConfiguration(pointSize: 420, weight: .semibold)
    .applying(.init(paletteColors: [.white]))
if let sym = NSImage(systemSymbolName: "cup.and.saucer.fill", accessibilityDescription: nil)?
    .withSymbolConfiguration(cfg) {
    let sz = sym.size
    let r = CGRect(x: (S - sz.width) / 2, y: (S - sz.height) / 2 - 20, width: sz.width, height: sz.height)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 16, color: NSColor.black.withAlphaComponent(0.22).cgColor)
    sym.draw(in: r)
    ctx.restoreGState()
}
img.unlockFocus()

let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
