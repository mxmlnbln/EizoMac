// Renders the EizoMac app icon and writes Resources/AppIcon.icns.
// Usage: swift Scripts/make-icon.swift   (run from the project root)
import AppKit

func render(size: CGFloat) -> NSBitmapImageRep {
    let px = Int(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: size / 1024, y: size / 1024)

    func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: a)
    }
    let space = CGColorSpaceCreateDeviceRGB()

    // Background squircle (macOS icon grid: 824 pt body inside 1024 canvas), day → night gradient.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: color(0x000000, 0.35))
    ctx.addPath(squircle); ctx.setFillColor(color(0x2A2160)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(squircle); ctx.clip()
    let bg = CGGradient(colorsSpace: space, colors: [color(0xFFB04A), color(0xE8606A), color(0x5A3FA8), color(0x1E1B4B)] as CFArray,
                        locations: [0, 0.32, 0.68, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 140, y: 930), end: CGPoint(x: 880, y: 90), options: [])
    // Soft top highlight
    let gloss = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, 0.22), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gloss, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 560), options: [])
    ctx.restoreGState()

    // Monitor: bezel, screen, neck, foot.
    let bezel = CGRect(x: 212, y: 365, width: 600, height: 400)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: color(0x10082E, 0.45))
    ctx.addPath(CGPath(roundedRect: bezel, cornerWidth: 38, cornerHeight: 38, transform: nil))
    ctx.setFillColor(color(0xF6F3FF)); ctx.fillPath()
    ctx.restoreGState()
    let neck = CGMutablePath()
    neck.move(to: CGPoint(x: 470, y: 368)); neck.addLine(to: CGPoint(x: 554, y: 368))
    neck.addLine(to: CGPoint(x: 572, y: 262)); neck.addLine(to: CGPoint(x: 452, y: 262)); neck.closeSubpath()
    ctx.addPath(neck); ctx.setFillColor(color(0xE4DEF5)); ctx.fillPath()
    ctx.addPath(CGPath(roundedRect: CGRect(x: 372, y: 236, width: 280, height: 34), cornerWidth: 17, cornerHeight: 17, transform: nil))
    ctx.setFillColor(color(0xF6F3FF)); ctx.fillPath()

    // Screen split diagonally into day (left) and night (right).
    let screen = bezel.insetBy(dx: 26, dy: 26)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: screen, cornerWidth: 16, cornerHeight: 16, transform: nil)); ctx.clip()
    let day = CGGradient(colorsSpace: space, colors: [color(0x8FD3FF), color(0x4AA3F0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(day, start: CGPoint(x: screen.minX, y: screen.maxY), end: CGPoint(x: screen.midX, y: screen.minY), options: [])
    let split = CGMutablePath()
    split.move(to: CGPoint(x: screen.midX + 70, y: screen.maxY)); split.addLine(to: CGPoint(x: screen.maxX, y: screen.maxY))
    split.addLine(to: CGPoint(x: screen.maxX, y: screen.minY)); split.addLine(to: CGPoint(x: screen.midX - 70, y: screen.minY))
    split.closeSubpath()
    ctx.saveGState()
    ctx.addPath(split); ctx.clip()
    let night = CGGradient(colorsSpace: space, colors: [color(0x2B2470), color(0x120F38)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(night, start: CGPoint(x: screen.midX, y: screen.maxY), end: CGPoint(x: screen.maxX, y: screen.minY), options: [])
    // Stars
    ctx.setFillColor(color(0xFFFFFF, 0.9))
    for (x, y, r) in [(700.0, 700.0, 6.0), (742, 610, 4.5), (640, 455, 5), (735, 470, 3.5), (610, 690, 3.5)] {
        ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    }
    // Crescent moon
    let moonC = CGPoint(x: 660, y: 580), moonR: CGFloat = 78
    ctx.saveGState()
    ctx.addRect(CGRect(x: 0, y: 0, width: 1024, height: 1024))   // everything except the "bite" circle
    ctx.addEllipse(in: CGRect(x: moonC.x - moonR + 44, y: moonC.y - moonR + 34, width: 2 * moonR, height: 2 * moonR))
    ctx.clip(using: .evenOdd)
    ctx.setFillColor(color(0xFFE9A8))
    ctx.fillEllipse(in: CGRect(x: moonC.x - moonR, y: moonC.y - moonR, width: 2 * moonR, height: 2 * moonR))
    ctx.restoreGState()
    ctx.restoreGState()

    // Sun with rays (day side)
    let sunC = CGPoint(x: 380, y: 572), sunR: CGFloat = 58
    ctx.setStrokeColor(color(0xFFD23F)); ctx.setLineWidth(20); ctx.setLineCap(.round)
    for i in 0..<8 {
        let a = CGFloat(i) * .pi / 4
        ctx.move(to: CGPoint(x: sunC.x + cos(a) * (sunR + 22), y: sunC.y + sin(a) * (sunR + 22)))
        ctx.addLine(to: CGPoint(x: sunC.x + cos(a) * (sunR + 48), y: sunC.y + sin(a) * (sunR + 48)))
    }
    ctx.strokePath()
    ctx.setFillColor(color(0xFFD23F))
    ctx.fillEllipse(in: CGRect(x: sunC.x - sunR, y: sunC.y - sunR, width: 2 * sunR, height: 2 * sunR))
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: iconset)
try! fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        let png = render(size: CGFloat(base * scale)).representation(using: .png, properties: [:])!
        try! png.write(to: iconset.appendingPathComponent(name))
    }
}
try! render(size: 1024).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "Resources/AppIcon-1024.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try! p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "Resources/AppIcon.icns geschrieben" : "iconutil fehlgeschlagen")
