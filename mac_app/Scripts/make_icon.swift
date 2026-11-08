// Draws the Travel Location Extractor app icon and writes App/Resources/AppIcon.icns.
//
//   swift Scripts/make_icon.swift            (run from mac_app/)
//
// Design: a folded paper map with a dashed travel route between stops and a red location pin,
// on a teal-to-blue macOS rounded square. Everything is drawn with Core Graphics, so the icon
// can be regenerated or tweaked without any design tools.

import AppKit
import Foundation

let canvas: CGFloat = 1024

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func drawIcon(in ctx: CGContext) {
    let s = canvas
    // Core Graphics origin is bottom-left; flip so the coordinates below read top-down.
    ctx.translateBy(x: 0, y: s)
    ctx.scaleBy(x: 1, y: -1)

    // macOS icon grid: 824 pt body centred on the 1024 canvas, continuous-corner radius ~185.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

    // Drop shadow under the body.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 14), blur: 28, color: color(0x000000, 0.30))
    ctx.addPath(bodyPath)
    ctx.setFillColor(color(0x1E6FB0))
    ctx.fillPath()
    ctx.restoreGState()

    // Background gradient (teal top -> deep blue bottom).
    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()
    let bg = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                        colors: [color(0x35C2B0), color(0x1F86C7), color(0x1A4F9C)] as CFArray,
                        locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: s / 2, y: 100), end: CGPoint(x: s / 2, y: 924), options: [])

    // Soft latitude/longitude grid in the background.
    ctx.setStrokeColor(color(0xFFFFFF, 0.10))
    ctx.setLineWidth(4)
    for i in 1..<6 {
        let y = 100 + CGFloat(i) * 824 / 6
        ctx.move(to: CGPoint(x: 100, y: y)); ctx.addLine(to: CGPoint(x: 924, y: y))
        let x = 100 + CGFloat(i) * 824 / 6
        ctx.move(to: CGPoint(x: x, y: 100)); ctx.addLine(to: CGPoint(x: x, y: 924))
    }
    ctx.strokePath()
    ctx.restoreGState()

    // Folded map: three panels with a zig-zag fold, slightly tilted.
    ctx.saveGState()
    ctx.translateBy(x: s / 2, y: s / 2 + 40)
    ctx.rotate(by: -0.07)
    let w: CGFloat = 560, h: CGFloat = 420, rise: CGFloat = 34
    let left = -w / 2, panel = w / 3
    let xs = [left, left + panel, left + 2 * panel, left + w]
    let tops: [CGFloat] = [-h / 2, -h / 2 + rise, -h / 2, -h / 2 + rise]
    let bottoms = tops.map { $0 + h }
    let shades: [UInt32] = [0xF7F1E3, 0xE7DEC9, 0xF7F1E3]

    ctx.setShadow(offset: CGSize(width: 0, height: 16), blur: 24, color: color(0x0B2A55, 0.35))
    let mapOutline = CGMutablePath()
    mapOutline.move(to: CGPoint(x: xs[0], y: tops[0]))
    for i in 1...3 { mapOutline.addLine(to: CGPoint(x: xs[i], y: tops[i])) }
    for i in stride(from: 3, through: 0, by: -1) { mapOutline.addLine(to: CGPoint(x: xs[i], y: bottoms[i])) }
    mapOutline.closeSubpath()
    ctx.addPath(mapOutline)
    ctx.setFillColor(color(0xF7F1E3))
    ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)

    for i in 0..<3 {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: xs[i], y: tops[i]))
        p.addLine(to: CGPoint(x: xs[i + 1], y: tops[i + 1]))
        p.addLine(to: CGPoint(x: xs[i + 1], y: bottoms[i + 1]))
        p.addLine(to: CGPoint(x: xs[i], y: bottoms[i]))
        p.closeSubpath()
        ctx.addPath(p)
        ctx.setFillColor(color(shades[i]))
        ctx.fillPath()
    }

    // Green land blobs and a blue river on the map.
    ctx.saveGState()
    ctx.addPath(mapOutline)
    ctx.clip()
    ctx.setFillColor(color(0xBFDDA8))
    ctx.addEllipse(in: CGRect(x: left + 30, y: -120, width: 190, height: 150))
    ctx.addEllipse(in: CGRect(x: left + 330, y: 40, width: 230, height: 170))
    ctx.fillPath()
    ctx.setStrokeColor(color(0x8EC5E8))
    ctx.setLineWidth(18)
    ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: left - 10, y: 150))
    ctx.addCurve(to: CGPoint(x: left + w + 10, y: -60),
                 control1: CGPoint(x: left + 180, y: 60), control2: CGPoint(x: left + 360, y: 120))
    ctx.strokePath()
    ctx.restoreGState()

    // Dashed route through three stops.
    let stops = [CGPoint(x: left + 80, y: 110), CGPoint(x: left + 250, y: -40), CGPoint(x: left + 430, y: 60)]
    ctx.setStrokeColor(color(0xE8732C))
    ctx.setLineWidth(16)
    ctx.setLineCap(.round)
    ctx.setLineDash(phase: 0, lengths: [2, 30])
    ctx.move(to: stops[0])
    ctx.addQuadCurve(to: stops[1], control: CGPoint(x: left + 120, y: -10))
    ctx.addQuadCurve(to: stops[2], control: CGPoint(x: left + 360, y: -110))
    ctx.strokePath()
    ctx.setLineDash(phase: 0, lengths: [])
    for stop in stops.dropLast() {
        ctx.setFillColor(color(0xFFFFFF))
        ctx.addEllipse(in: CGRect(x: stop.x - 22, y: stop.y - 22, width: 44, height: 44))
        ctx.fillPath()
        ctx.setFillColor(color(0xE8732C))
        ctx.addEllipse(in: CGRect(x: stop.x - 13, y: stop.y - 13, width: 26, height: 26))
        ctx.fillPath()
    }

    // Location pin at the last stop.
    let tip = stops[2]
    let r: CGFloat = 96
    let center = CGPoint(x: tip.x, y: tip.y - 170)
    let pin = CGMutablePath()
    pin.move(to: tip)
    pin.addCurve(to: CGPoint(x: center.x - r, y: center.y),
                 control1: CGPoint(x: tip.x - 30, y: tip.y - 60), control2: CGPoint(x: center.x - r, y: center.y + 60))
    pin.addArc(center: center, radius: r, startAngle: .pi, endAngle: 0, clockwise: false)
    pin.addCurve(to: tip,
                 control1: CGPoint(x: center.x + r, y: center.y + 60), control2: CGPoint(x: tip.x + 30, y: tip.y - 60))
    pin.closeSubpath()
    ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 18, color: color(0x5A0E0E, 0.45))
    ctx.addPath(pin)
    ctx.setFillColor(color(0xE53935))
    ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    // Highlight on the pin.
    ctx.saveGState()
    ctx.addPath(pin)
    ctx.clip()
    let shine = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                           colors: [color(0xFFFFFF, 0.35), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(shine, start: CGPoint(x: center.x - r, y: center.y - r),
                           end: CGPoint(x: center.x + r / 2, y: center.y + r), options: [])
    ctx.restoreGState()
    // Camera-lens dot in the pin head.
    ctx.setFillColor(color(0xFFFFFF))
    ctx.addEllipse(in: CGRect(x: center.x - 50, y: center.y - 50, width: 100, height: 100))
    ctx.fillPath()
    ctx.setFillColor(color(0x1F86C7))
    ctx.addEllipse(in: CGRect(x: center.x - 30, y: center.y - 30, width: 60, height: 60))
    ctx.fillPath()
    ctx.setFillColor(color(0xFFFFFF, 0.9))
    ctx.addEllipse(in: CGRect(x: center.x - 18, y: center.y - 20, width: 16, height: 16))
    ctx.fillPath()
    ctx.restoreGState()

    // Subtle top gloss on the body.
    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()
    let gloss = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                           colors: [color(0xFFFFFF, 0.18), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gloss, start: CGPoint(x: s / 2, y: 100), end: CGPoint(x: s / 2, y: 420), options: [])
    ctx.restoreGState()
}

func renderPNG(size: Int, to url: URL) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(size) / canvas, y: CGFloat(size) / canvas)
    drawIcon(in: ctx)
    try rep.representation(using: .png, properties: [:])!.write(to: url)
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let resources = root.appendingPathComponent("App/Resources")
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)

for base in [16, 32, 128, 256, 512] {
    try renderPNG(size: base, to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try renderPNG(size: base * 2, to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try renderPNG(size: 1024, to: resources.appendingPathComponent("AppIcon-1024.png"))

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
try? FileManager.default.removeItem(at: iconset)
print("Wrote \(resources.path)/AppIcon.icns and AppIcon-1024.png")
