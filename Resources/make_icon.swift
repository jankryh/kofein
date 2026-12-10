// make_icon.swift — renders the Kofein app icon (1024 px PNG): hand-drawn cup on a macOS-style squircle.
// Usage: swift make_icon.swift out.png   (then see README / build an .icns with iconutil)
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

// Coffee cup drawn from plain Bézier shapes (no SF Symbols — they may not be used in app icons).
func drawCup() {
    let white = NSColor.white
    let dy: CGFloat = -60          // shift the whole drawing down for balanced margins
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y + dy) }
    func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y + dy, width: w, height: h) }

    // saucer
    let saucer = NSBezierPath(ovalIn: r(272, 300, 480, 84))
    // cup body: symmetric tulip, elliptical rim
    let body = NSBezierPath()
    body.move(to: p(322, 670))
    body.curve(to: p(432, 362), controlPoint1: p(322, 520), controlPoint2: p(350, 380))
    body.line(to: p(552, 362))
    body.curve(to: p(662, 670), controlPoint1: p(634, 380), controlPoint2: p(662, 520))
    body.close()
    body.appendOval(in: r(322, 640, 340, 60))   // rim
    // handle: slimmer ring
    let handle = NSBezierPath(ovalIn: r(612, 470, 140, 150))
    handle.appendOval(in: r(646, 506, 74, 78))
    handle.windingRule = .evenOdd

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 16, color: NSColor.black.withAlphaComponent(0.22).cgColor)
    white.setFill()
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    saucer.fill(); handle.fill(); body.fill()
    ctx.endTransparencyLayer()
    ctx.restoreGState()

    // coffee inside the rim
    NSColor(calibratedRed: 0.42, green: 0.22, blue: 0.11, alpha: 1).setFill()
    NSBezierPath(ovalIn: r(346, 648, 292, 44)).fill()

    // steam
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 10, color: NSColor.black.withAlphaComponent(0.15).cgColor)
    white.setStroke()
    for x in [432.0, 492.0, 552.0] {
        let s = NSBezierPath()
        s.lineWidth = 20; s.lineCapStyle = .round
        s.move(to: p(x, 738))
        s.curve(to: p(x, 840), controlPoint1: p(x + 32, 772), controlPoint2: p(x - 32, 806))
        s.stroke()
    }
    ctx.restoreGState()
}
drawCup()
img.unlockFocus()

let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
