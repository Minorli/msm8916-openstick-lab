import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: swift generate-icon.swift <output_icns_path> [preview_png_path]\n", stderr)
    exit(2)
}

let outputICNSPath = CommandLine.arguments[1]
let previewPNGPath = CommandLine.arguments.count >= 3 ? CommandLine.arguments[2] : nil
let size: CGFloat = 1024

func makeSquirclePath(in rect: CGRect, radius: CGFloat) -> CGPath {
    // Smooth continuous superellipse approximation matching Apple HIG macOS icon mask
    let path = CGMutablePath()
    let minX = rect.minX, maxX = rect.maxX
    let minY = rect.minY, maxY = rect.maxY
    let r = radius
    let k: CGFloat = r * 1.28

    path.move(to: CGPoint(x: minX + k, y: minY))
    path.addLine(to: CGPoint(x: maxX - k, y: minY))
    path.addCurve(
        to: CGPoint(x: maxX, y: minY + k),
        control1: CGPoint(x: maxX - r * 0.42, y: minY),
        control2: CGPoint(x: maxX, y: minY + r * 0.42)
    )
    path.addLine(to: CGPoint(x: maxX, y: maxY - k))
    path.addCurve(
        to: CGPoint(x: maxX - k, y: maxY),
        control1: CGPoint(x: maxX, y: maxY - r * 0.42),
        control2: CGPoint(x: maxX - r * 0.42, y: maxY)
    )
    path.addLine(to: CGPoint(x: minX + k, y: maxY))
    path.addCurve(
        to: CGPoint(x: minX, y: maxY - k),
        control1: CGPoint(x: minX + r * 0.42, y: maxY),
        control2: CGPoint(x: minX, y: maxY - r * 0.42)
    )
    path.addLine(to: CGPoint(x: minX, y: minY + k))
    path.addCurve(
        to: CGPoint(x: minX + k, y: minY),
        control1: CGPoint(x: minX, y: minY + r * 0.42),
        control2: CGPoint(x: minX + r * 0.42, y: minY)
    )
    path.closeSubpath()
    return path
}

func renderMasterBitmap() -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(size),
        pixelsHigh: Int(size),
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: size, height: size)

    NSGraphicsContext.saveGraphicsState()
    let gctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = gctx
    let ctx = gctx.cgContext
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let cs = CGColorSpaceCreateDeviceRGB()
    let iconRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = makeSquirclePath(in: iconRect, radius: 184)

    // 1. Soft Dock drop shadow beneath the squircle tile
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -20),
        blur: 36,
        color: NSColor(calibratedRed: 0.02, green: 0.05, blue: 0.16, alpha: 0.36).cgColor
    )
    ctx.addPath(squircle)
    ctx.setFillColor(NSColor(calibratedRed: 0.08, green: 0.16, blue: 0.42, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Clipped deep sapphire Liquid Glass tile background
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let bgGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            NSColor(calibratedRed: 0.10, green: 0.56, blue: 0.99, alpha: 1.0).cgColor,
            NSColor(calibratedRed: 0.11, green: 0.33, blue: 0.85, alpha: 1.0).cgColor,
            NSColor(calibratedRed: 0.07, green: 0.15, blue: 0.48, alpha: 1.0).cgColor,
            NSColor(calibratedRed: 0.04, green: 0.08, blue: 0.25, alpha: 1.0).cgColor
        ] as CFArray,
        locations: [0.0, 0.38, 0.76, 1.0]
    )!
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: size * 0.5, y: iconRect.maxY),
        end: CGPoint(x: size * 0.5, y: iconRect.minY),
        options: []
    )

    // Luminous cyan-cobalt ambient aura behind the stick
    let aura = CGGradient(
        colorsSpace: cs,
        colors: [
            NSColor(calibratedRed: 0.32, green: 0.78, blue: 1.0, alpha: 0.36).cgColor,
            NSColor(calibratedRed: 0.20, green: 0.55, blue: 1.0, alpha: 0.12).cgColor,
            NSColor(calibratedRed: 0.10, green: 0.30, blue: 0.80, alpha: 0.0).cgColor
        ] as CFArray,
        locations: [0.0, 0.5, 1.0]
    )!
    ctx.drawRadialGradient(
        aura,
        startCenter: CGPoint(x: size * 0.5, y: size * 0.62),
        startRadius: 0,
        endCenter: CGPoint(x: size * 0.5, y: size * 0.56),
        endRadius: 430,
        options: [.drawsBeforeStartLocation]
    )

    // Top Liquid Glass curved reflection
    let topSheen = CGGradient(
        colorsSpace: cs,
        colors: [
            NSColor(calibratedWhite: 1.0, alpha: 0.26).cgColor,
            NSColor(calibratedWhite: 1.0, alpha: 0.0).cgColor
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        topSheen,
        start: CGPoint(x: size * 0.5, y: iconRect.maxY),
        end: CGPoint(x: size * 0.5, y: iconRect.maxY - 220),
        options: []
    )

    // Subtle lower-left indigo depth vignette
    let bottomRim = CGGradient(
        colorsSpace: cs,
        colors: [
            NSColor(calibratedRed: 0.35, green: 0.72, blue: 1.0, alpha: 0.16).cgColor,
            NSColor(calibratedRed: 0.35, green: 0.72, blue: 1.0, alpha: 0.0).cgColor
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        bottomRim,
        start: CGPoint(x: size * 0.5, y: iconRect.minY),
        end: CGPoint(x: size * 0.5, y: iconRect.minY + 120),
        options: []
    )

    // 3. Sculpted brushed-titanium USB-A connector at bottom of dongle
    let stickW: CGFloat = 236
    let stickH: CGFloat = 352
    let stickRect = CGRect(x: (size - stickW) / 2, y: 266, width: stickW, height: stickH)

    let plugW: CGFloat = 122
    let plugH: CGFloat = 98
    let plugRect = CGRect(x: (size - plugW) / 2, y: stickRect.minY - plugH + 22, width: plugW, height: plugH)
    let plugPath = NSBezierPath(roundedRect: plugRect, xRadius: 18, yRadius: 18)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 24, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    plugPath.fill()
    ctx.restoreGState()

    ctx.saveGState()
    plugPath.addClip()
    let metalGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            NSColor(calibratedRed: 0.70, green: 0.74, blue: 0.80, alpha: 1.0).cgColor,
            NSColor(calibratedRed: 0.94, green: 0.96, blue: 0.99, alpha: 1.0).cgColor,
            NSColor(calibratedRed: 0.76, green: 0.80, blue: 0.86, alpha: 1.0).cgColor,
            NSColor(calibratedRed: 0.58, green: 0.63, blue: 0.71, alpha: 1.0).cgColor
        ] as CFArray,
        locations: [0.0, 0.34, 0.72, 1.0]
    )!
    ctx.drawLinearGradient(
        metalGrad,
        start: CGPoint(x: plugRect.minX, y: plugRect.midY),
        end: CGPoint(x: plugRect.maxX, y: plugRect.midY),
        options: []
    )
    // Recessed shadow right under stick body on plug
    let collarShadow = CGGradient(
        colorsSpace: cs,
        colors: [
            NSColor.black.withAlphaComponent(0.34).cgColor,
            NSColor.black.withAlphaComponent(0.0).cgColor
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        collarShadow,
        start: CGPoint(x: plugRect.midX, y: stickRect.minY + 4),
        end: CGPoint(x: plugRect.midX, y: stickRect.minY - 30),
        options: []
    )
    ctx.restoreGState()

    // Two metallic USB retention cutouts
    NSColor(calibratedRed: 0.16, green: 0.22, blue: 0.36, alpha: 0.75).setFill()
    NSBezierPath(roundedRect: CGRect(x: plugRect.minX + 25, y: plugRect.minY + 22, width: 24, height: 22), xRadius: 5, yRadius: 5).fill()
    NSBezierPath(roundedRect: CGRect(x: plugRect.maxX - 49, y: plugRect.minY + 22, width: 24, height: 22), xRadius: 5, yRadius: 5).fill()

    // 4. Sculpted pearlescent white 3D dongle body
    let stickPath = NSBezierPath(roundedRect: stickRect, xRadius: 58, yRadius: 58)
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -22),
        blur: 40,
        color: NSColor(calibratedRed: 0.02, green: 0.05, blue: 0.18, alpha: 0.48).cgColor
    )
    NSColor.white.setFill()
    stickPath.fill()
    ctx.restoreGState()

    ctx.saveGState()
    stickPath.addClip()
    // 3D cylindrical horizontal ceramic shading
    let bodyGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            NSColor(calibratedRed: 0.85, green: 0.89, blue: 0.96, alpha: 1.0).cgColor,
            NSColor(calibratedRed: 0.99, green: 0.995, blue: 1.0, alpha: 1.0).cgColor,
            NSColor(calibratedRed: 0.95, green: 0.97, blue: 1.0, alpha: 1.0).cgColor,
            NSColor(calibratedRed: 0.80, green: 0.85, blue: 0.94, alpha: 1.0).cgColor
        ] as CFArray,
        locations: [0.0, 0.28, 0.74, 1.0]
    )!
    ctx.drawLinearGradient(
        bodyGrad,
        start: CGPoint(x: stickRect.minX, y: stickRect.midY),
        end: CGPoint(x: stickRect.maxX, y: stickRect.midY),
        options: []
    )
    // Vertical soft ambient shading at bottom of stick
    let vGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            NSColor.white.withAlphaComponent(0.35).cgColor,
            NSColor.clear.cgColor,
            NSColor(calibratedRed: 0.55, green: 0.65, blue: 0.82, alpha: 0.28).cgColor
        ] as CFArray,
        locations: [0.0, 0.4, 1.0]
    )!
    ctx.drawLinearGradient(
        vGrad,
        start: CGPoint(x: stickRect.midX, y: stickRect.maxY),
        end: CGPoint(x: stickRect.midX, y: stickRect.minY),
        options: []
    )
    ctx.restoreGState()

    // Crisp rim bevel on dongle body
    NSColor.white.withAlphaComponent(0.75).setStroke()
    stickPath.lineWidth = 3
    stickPath.stroke()

    // 5. Recessed dark obsidian OLED glass visor inside dongle body
    let visorRect = CGRect(x: stickRect.minX + 34, y: stickRect.minY + 58, width: stickRect.width - 68, height: 176)
    let visorPath = NSBezierPath(roundedRect: visorRect, xRadius: 30, yRadius: 30)
    ctx.saveGState()
    visorPath.addClip()
    let visorGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            NSColor(calibratedRed: 0.06, green: 0.11, blue: 0.26, alpha: 1.0).cgColor,
            NSColor(calibratedRed: 0.09, green: 0.19, blue: 0.44, alpha: 1.0).cgColor
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        visorGrad,
        start: CGPoint(x: visorRect.midX, y: visorRect.maxY),
        end: CGPoint(x: visorRect.midX, y: visorRect.minY),
        options: []
    )
    ctx.restoreGState()
    NSColor.white.withAlphaComponent(0.22).setStroke()
    visorPath.lineWidth = 2.5
    visorPath.stroke()

    // 4 glowing precision signal bars inside visor
    let barBaseY: CGFloat = visorRect.minY + 32
    let barW: CGFloat = 20
    let barGap: CGFloat = 14
    let barsTotalW = 4 * barW + 3 * barGap
    let barStartX = visorRect.midX - barsTotalW / 2
    let barHeights: [CGFloat] = [34, 58, 84, 112]
    for (idx, h) in barHeights.enumerated() {
        let r = CGRect(x: barStartX + CGFloat(idx) * (barW + barGap), y: barBaseY, width: barW, height: h)
        let bp = NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10)
        ctx.saveGState()
        if idx < 3 {
            ctx.setShadow(offset: .zero, blur: 10, color: NSColor(calibratedRed: 0.25, green: 0.78, blue: 1.0, alpha: 0.75).cgColor)
            NSColor(calibratedRed: 0.36, green: 0.84, blue: 1.0, alpha: 1.0).setFill()
        } else {
            NSColor(calibratedRed: 0.36, green: 0.84, blue: 1.0, alpha: 0.32).setFill()
        }
        bp.fill()
        ctx.restoreGState()
    }

    // 6. Luminous emerald status LED dot near top of stick
    let ledCenter = CGPoint(x: stickRect.midX, y: stickRect.maxY - 56)
    let ledGlow = CGGradient(
        colorsSpace: cs,
        colors: [
            NSColor(calibratedRed: 0.18, green: 0.96, blue: 0.56, alpha: 0.65).cgColor,
            NSColor(calibratedRed: 0.18, green: 0.96, blue: 0.56, alpha: 0.0).cgColor
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(ledGlow, startCenter: ledCenter, startRadius: 0, endCenter: ledCenter, endRadius: 38, options: [.drawsBeforeStartLocation])

    let ledRect = CGRect(x: ledCenter.x - 13, y: ledCenter.y - 13, width: 26, height: 26)
    NSColor(calibratedRed: 0.16, green: 0.89, blue: 0.50, alpha: 1.0).setFill()
    NSBezierPath(ovalIn: ledRect).fill()
    NSColor.white.withAlphaComponent(0.75).setFill()
    NSBezierPath(ovalIn: CGRect(x: ledCenter.x - 5, y: ledCenter.y + 2, width: 8, height: 6)).fill()

    // 7. Three frosted-glass radio arcs radiating smoothly above the stick
    let arcCenter = CGPoint(x: size * 0.5, y: stickRect.maxY + 12)
    let arcSpecs: [(CGFloat, CGFloat, CGFloat)] = [
        (86, 22, 0.96),
        (146, 22, 0.72),
        (206, 22, 0.44)
    ]
    for (radius, width, alpha) in arcSpecs {
        let arc = NSBezierPath()
        arc.appendArc(withCenter: arcCenter, radius: radius, startAngle: 44, endAngle: 136, clockwise: false)
        arc.lineWidth = width
        arc.lineCapStyle = .round
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: 2),
            blur: 14,
            color: NSColor(calibratedRed: 0.55, green: 0.88, blue: 1.0, alpha: alpha * 0.55).cgColor
        )
        NSColor.white.withAlphaComponent(alpha).setStroke()
        arc.stroke()
        ctx.restoreGState()
    }

    ctx.restoreGState()

    // 8. Outer Liquid Glass hairline specular border around squircle
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.setLineWidth(4.5)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.30).cgColor)
    ctx.strokePath()
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func renderResizedPNG(pixelSize: Int, master: NSImage) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: pixelSize, height: pixelSize)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    master.draw(
        in: NSRect(x: 0, y: 0, width: pixelSize, height: pixelSize),
        from: NSRect(origin: .zero, size: master.size),
        operation: .copy,
        fraction: 1.0
    )
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let masterRep = renderMasterBitmap()
let masterImage = NSImage(size: NSSize(width: size, height: size))
masterImage.addRepresentation(masterRep)

if let previewPath = previewPNGPath,
   let png = masterRep.representation(using: .png, properties: [:]) {
    let url = URL(fileURLWithPath: previewPath)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try png.write(to: url)
}

let entries: [(String, Int)] = [
    ("icp4", 16), ("icp5", 32), ("icp6", 64),
    ("ic07", 128), ("ic08", 256), ("ic09", 512), ("ic10", 1024),
    ("ic11", 32), ("ic12", 64), ("ic13", 256), ("ic14", 512)
]

var body = Data()
for (typeCode, px) in entries {
    let pngData = renderResizedPNG(pixelSize: px, master: masterImage)
    var chunkLen = UInt32(8 + pngData.count).bigEndian
    body.append(contentsOf: typeCode.utf8)
    withUnsafeBytes(of: &chunkLen) { body.append(contentsOf: $0) }
    body.append(pngData)
}

var icns = Data()
icns.append(contentsOf: "icns".utf8)
var totalLen = UInt32(8 + body.count).bigEndian
withUnsafeBytes(of: &totalLen) { icns.append(contentsOf: $0) }
icns.append(body)

let icnsURL = URL(fileURLWithPath: outputICNSPath)
try FileManager.default.createDirectory(at: icnsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try icns.write(to: icnsURL)
