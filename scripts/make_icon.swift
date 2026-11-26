// Renders the Recruiter Radar app icon (radar sweep on an indigo squircle) into AppIcon.appiconset.
import AppKit
import CoreGraphics

let out = URL(fileURLWithPath: CommandLine.arguments[1])

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setShouldAntialias(true)
    // macOS icon grid: 824/1024 body with shadow room.
    let inset = s * 0.098
    let body = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let radius = body.width * 0.225
    let path = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(path); ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fillPath()
    ctx.restoreGState()

    // Background gradient
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    let bg = CGGradient(colorsSpace: cs, colors: [
        CGColor(red: 0.10, green: 0.12, blue: 0.32, alpha: 1),
        CGColor(red: 0.16, green: 0.29, blue: 0.70, alpha: 1),
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: body.minX, y: body.minY), end: CGPoint(x: body.maxX, y: body.maxY), options: [])

    let c = CGPoint(x: body.midX, y: body.midY)
    let R = body.width * 0.36

    // Sweep wedge (soft green fading)
    let sweep = CGGradient(colorsSpace: cs, colors: [
        CGColor(red: 0.35, green: 0.95, blue: 0.70, alpha: 0.55),
        CGColor(red: 0.35, green: 0.95, blue: 0.70, alpha: 0.0),
    ] as CFArray, locations: [0, 1])!
    ctx.saveGState()
    let wedge = CGMutablePath()
    wedge.move(to: c)
    wedge.addArc(center: c, radius: R, startAngle: .pi * 0.25, endAngle: .pi * 0.62, clockwise: false)
    wedge.closeSubpath()
    ctx.addPath(wedge); ctx.clip()
    ctx.drawRadialGradient(sweep, startCenter: c, startRadius: 0, endCenter: c, endRadius: R, options: [])
    ctx.restoreGState()

    // Rings
    ctx.setStrokeColor(CGColor(red: 0.75, green: 0.85, blue: 1, alpha: 0.55))
    for (i, f) in [1.0, 0.68, 0.36].enumerated() {
        ctx.setLineWidth(max(1, s * (i == 0 ? 0.014 : 0.009)))
        ctx.strokeEllipse(in: CGRect(x: c.x - R * f, y: c.y - R * f, width: 2 * R * f, height: 2 * R * f))
    }
    // Crosshair
    ctx.setLineWidth(max(1, s * 0.006))
    ctx.setStrokeColor(CGColor(red: 0.75, green: 0.85, blue: 1, alpha: 0.25))
    ctx.move(to: CGPoint(x: c.x - R, y: c.y)); ctx.addLine(to: CGPoint(x: c.x + R, y: c.y))
    ctx.move(to: CGPoint(x: c.x, y: c.y - R)); ctx.addLine(to: CGPoint(x: c.x, y: c.y + R))
    ctx.strokePath()

    // Sweep arm
    ctx.setStrokeColor(CGColor(red: 0.55, green: 1, blue: 0.80, alpha: 0.95))
    ctx.setLineWidth(max(1.5, s * 0.016)); ctx.setLineCap(.round)
    let a = CGFloat.pi * 0.62
    ctx.move(to: c); ctx.addLine(to: CGPoint(x: c.x + cos(a) * R, y: c.y + sin(a) * R)); ctx.strokePath()

    // Blips (opportunities)
    func blip(_ angle: CGFloat, _ r: CGFloat, _ size: CGFloat, _ color: CGColor) {
        let p = CGPoint(x: c.x + cos(angle) * R * r, y: c.y + sin(angle) * R * r)
        let d = s * size
        ctx.setFillColor(color.copy(alpha: 0.30)!)
        ctx.fillEllipse(in: CGRect(x: p.x - d, y: p.y - d, width: 2 * d, height: 2 * d))
        ctx.setFillColor(color)
        ctx.fillEllipse(in: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d))
    }
    blip(.pi * 0.47, 0.78, 0.045, CGColor(red: 1, green: 0.78, blue: 0.30, alpha: 1))
    blip(.pi * 1.35, 0.55, 0.032, CGColor(red: 0.55, green: 1, blue: 0.80, alpha: 1))
    blip(.pi * 1.88, 0.86, 0.028, CGColor(red: 0.55, green: 1, blue: 0.80, alpha: 1))
    // Centre dot
    ctx.setFillColor(CGColor(red: 0.85, green: 0.95, blue: 1, alpha: 1))
    let cd = s * 0.022
    ctx.fillEllipse(in: CGRect(x: c.x - cd, y: c.y - cd, width: 2 * cd, height: 2 * cd))

    // Top sheen
    let sheen = CGGradient(colorsSpace: cs, colors: [CGColor(gray: 1, alpha: 0.14), CGColor(gray: 1, alpha: 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: body.midX, y: body.maxY), end: CGPoint(x: body.midX, y: body.midY), options: [])
    ctx.restoreGState()

    let img = ctx.makeImage()!
    return NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
        try! render(pt * scale).write(to: out.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(pt)x\(pt)", "scale": "\(scale)x", "filename": name])
    }
}
let json: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try! JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]).write(to: out.appendingPathComponent("Contents.json"))
print("wrote \(images.count) icon images")
