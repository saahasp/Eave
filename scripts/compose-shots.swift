// Composes a render-gallery island PNG into a marketing shot: the island attached under a synthetic notch at the top
// center of a procedurally generated dark desktop, with a faint menu bar and a soft shadow. No external images.
//
// Usage: compose-shots <render.png> <output.png> --canvas WxH [--render-scale 2] [--point-scale 2]
//                      [--palette indigo|teal|ember|violet] [--window]
//
// --window composes an opaque window render (the setup walkthrough) instead: rounded corners, a hairline edge,
// the window controls and a deep shadow, centered under the menu bar and a closed notch.
//
// The render comes from scripts/render-gallery.sh: island surfaces sit on a flat gray backdrop (GalleryFixtures
// .islandBackdrop) with a synthetic camera housing drawn at the top center. The backdrop is keyed out from the image
// edges inward, and the housing is painted solid black, as the hardware would look.
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Options {
    var input = "", output = ""
    var width = 2400, height = 1500
    /// Pixels per point in the render, and in the composed shot.
    var renderScale: CGFloat = 2, pointScale: CGFloat = 2
    var palette = "indigo"
    var window = false
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("compose-shots: \(message)\n".utf8))
    exit(1)
}

func parse() -> Options {
    var options = Options()
    var args = Array(CommandLine.arguments.dropFirst())
    guard args.count >= 2 else { fail("usage: compose-shots <render.png> <output.png> --canvas WxH [options]") }
    options.input = args.removeFirst()
    options.output = args.removeFirst()
    while !args.isEmpty {
        let flag = args.removeFirst()
        func value() -> String { if args.isEmpty { fail("\(flag) needs a value") }; return args.removeFirst() }
        switch flag {
        case "--canvas":
            let parts = value().split(separator: "x").compactMap { Int($0) }
            guard parts.count == 2 else { fail("--canvas WxH") }
            (options.width, options.height) = (parts[0], parts[1])
        case "--render-scale": options.renderScale = CGFloat(Double(value()) ?? 2)
        case "--point-scale": options.pointScale = CGFloat(Double(value()) ?? 2)
        case "--palette": options.palette = value()
        case "--window": options.window = true
        default: fail("unknown flag \(flag)")
        }
    }
    return options
}

// The synthetic housing the gallery draws (NotchController.previewHousing), in points.
let housing = CGSize(width: 185, height: 32)
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: sRGB, components: [r, g, b, a])!
}

// MARK: Keying

/// Returns the render with the gray backdrop made transparent and the housing painted black.
func keyed(_ image: CGImage, renderScale: CGFloat) -> CGImage {
    let width = image.width, height = image.height
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                        space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let data = ctx.data!.bindMemory(to: UInt8.self, capacity: width * height * 4)
    // Memory row 0 is the top of the image. Sample the key from the bottom-left corner, which is always backdrop.
    func offset(_ x: Int, _ y: Int) -> Int { (y * width + x) * 4 }
    let corner = offset(0, height - 1)
    let key = (Int(data[corner]), Int(data[corner + 1]), Int(data[corner + 2]))
    let keyLuma = Double(key.0 + key.1 + key.2) / 3
    func isKey(_ i: Int) -> Bool {
        abs(Int(data[i]) - key.0) <= 6 && abs(Int(data[i + 1]) - key.1) <= 6 && abs(Int(data[i + 2]) - key.2) <= 6
    }
    // Flood fill the backdrop from the left, right and bottom edges (the island is attached to the top edge).
    var background = [Bool](repeating: false, count: width * height)
    var stack: [Int] = []
    for x in 0..<width { stack.append((height - 1) * width + x) }
    for y in 0..<height { stack.append(y * width); stack.append(y * width + width - 1) }
    for x in 0..<width { stack.append(x) }
    while let p = stack.popLast() {
        guard !background[p], isKey(p * 4) else { continue }
        background[p] = true
        let x = p % width, y = p / width
        if x > 0 { stack.append(p - 1) }
        if x < width - 1 { stack.append(p + 1) }
        if y > 0 { stack.append(p - width) }
        if y < height - 1 { stack.append(p + width) }
    }
    // Edge pixels next to the backdrop blend the island's black outline with the gray: recover their coverage.
    let radius = 3
    for y in 0..<height {
        for x in 0..<width {
            let p = y * width + x, i = p * 4
            if background[p] {
                data[i] = 0; data[i + 1] = 0; data[i + 2] = 0; data[i + 3] = 0
                continue
            }
            var nearBackground = false
            search: for dy in -radius...radius {
                for dx in -radius...radius {
                    let nx = x + dx, ny = y + dy
                    if nx >= 0, ny >= 0, nx < width, ny < height, background[ny * width + nx] {
                        nearBackground = true
                        break search
                    }
                }
            }
            guard nearBackground else { continue }
            let luma = Double(Int(data[i]) + Int(data[i + 1]) + Int(data[i + 2])) / 3
            let alpha = max(0, min(1, 1 - luma / keyLuma))
            data[i] = 0; data[i + 1] = 0; data[i + 2] = 0; data[i + 3] = UInt8((alpha * 255).rounded())
        }
    }
    // The housing: solid black, slightly oversized to cover the gallery's hairline.
    let hw = housing.width * renderScale + 4, hh = housing.height * renderScale + 2
    let rect = CGRect(x: (CGFloat(width) - hw) / 2, y: CGFloat(height) - hh, width: hw, height: hh)
    ctx.setFillColor(color(0, 0, 0))
    ctx.addPath(housingPath(rect, radius: 10 * renderScale))
    ctx.fillPath()
    return ctx.makeImage()!
}

/// A rectangle with rounded bottom corners, in a y-up space.
func housingPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
    path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.minX, y: rect.minY),
                radius: radius)
    path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY),
                radius: radius)
    path.closeSubpath()
    return path
}

// MARK: Wallpaper

struct Palette {
    let top: CGColor, bottom: CGColor
    /// Soft glows: center (fractions of the canvas, y-down), radius (fraction of width), color.
    let glows: [(CGPoint, CGFloat, CGColor)]
}

func palette(_ name: String) -> Palette {
    switch name {
    case "teal":
        return Palette(top: color(0.03, 0.06, 0.08), bottom: color(0.01, 0.02, 0.03), glows: [
            (CGPoint(x: 0.18, y: 0.85), 0.55, color(0.05, 0.42, 0.45, 0.45)),
            (CGPoint(x: 0.85, y: 0.35), 0.45, color(0.10, 0.22, 0.55, 0.40)),
        ])
    case "ember":
        return Palette(top: color(0.07, 0.04, 0.05), bottom: color(0.02, 0.01, 0.02), glows: [
            (CGPoint(x: 0.80, y: 0.90), 0.55, color(0.62, 0.22, 0.12, 0.42)),
            (CGPoint(x: 0.15, y: 0.40), 0.45, color(0.42, 0.10, 0.30, 0.38)),
        ])
    case "violet":
        return Palette(top: color(0.05, 0.03, 0.09), bottom: color(0.01, 0.01, 0.03), glows: [
            (CGPoint(x: 0.25, y: 0.95), 0.60, color(0.40, 0.18, 0.70, 0.45)),
            (CGPoint(x: 0.88, y: 0.55), 0.45, color(0.85, 0.30, 0.55, 0.30)),
            (CGPoint(x: 0.55, y: 0.10), 0.35, color(0.15, 0.25, 0.70, 0.25)),
        ])
    default: // indigo
        return Palette(top: color(0.03, 0.04, 0.09), bottom: color(0.01, 0.01, 0.03), glows: [
            (CGPoint(x: 0.12, y: 0.90), 0.60, color(0.16, 0.24, 0.72, 0.45)),
            (CGPoint(x: 0.90, y: 0.70), 0.50, color(0.45, 0.20, 0.70, 0.35)),
            (CGPoint(x: 0.60, y: 0.05), 0.30, color(0.10, 0.45, 0.65, 0.20)),
        ])
    }
}

func drawWallpaper(_ ctx: CGContext, size: CGSize, palette: Palette) {
    let linear = CGGradient(colorsSpace: sRGB, colors: [palette.top, palette.bottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(linear, start: CGPoint(x: 0, y: size.height), end: CGPoint(x: 0, y: 0), options: [])
    for (center, radius, glow) in palette.glows {
        let clear = glow.copy(alpha: 0)!
        let mid = glow.copy(alpha: glow.alpha * 0.4)!
        let radial = CGGradient(colorsSpace: sRGB, colors: [glow, mid, clear] as CFArray, locations: [0, 0.45, 1])!
        let point = CGPoint(x: center.x * size.width, y: (1 - center.y) * size.height)
        ctx.drawRadialGradient(radial, startCenter: point, startRadius: 0, endCenter: point,
                               endRadius: radius * size.width, options: [])
    }
    // A gentle vignette keeps the edges quiet.
    let vignette = CGGradient(colorsSpace: sRGB, colors: [color(0, 0, 0, 0), color(0, 0, 0, 0.45)] as CFArray,
                              locations: [0.55, 1])!
    let center = CGPoint(x: size.width / 2, y: size.height / 2)
    ctx.drawRadialGradient(vignette, startCenter: center, startRadius: 0, endCenter: center,
                           endRadius: hypot(size.width, size.height) / 2, options: [.drawsAfterEndLocation])
}

// MARK: Menu bar

func drawText(_ ctx: CGContext, _ string: String, at point: CGPoint, size: CGFloat, weight: CGFloat = 0,
              alpha: CGFloat, alignRight: Bool = false) {
    let font = CTFontCreateWithName("SF Pro Text" as CFString, size, nil)
    let traits = [kCTFontWeightTrait: weight] as CFDictionary
    let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontTraitsAttribute: traits] as CFDictionary)
    let weighted = CTFontCreateCopyWithAttributes(font, size, nil, descriptor)
    let attributes = [kCTFontAttributeName: weighted, kCTForegroundColorAttributeName: color(1, 1, 1, alpha)] as CFDictionary
    let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, string as CFString, attributes)!)
    let width = CTLineGetTypographicBounds(line, nil, nil, nil)
    ctx.textPosition = CGPoint(x: alignRight ? point.x - CGFloat(width) : point.x, y: point.y)
    CTLineDraw(line, ctx)
}

func textWidth(_ string: String, size: CGFloat) -> CGFloat {
    let font = CTFontCreateWithName("SF Pro Text" as CFString, size, nil)
    let attributes = [kCTFontAttributeName: font] as CFDictionary
    let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, string as CFString, attributes)!)
    return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
}

/// A faint, generic menu bar. Items that the island would cover are left out rather than drawn cut off.
func drawMenuBar(_ ctx: CGContext, size: CGSize, scale: CGFloat, avoiding island: CGRect) {
    let height = housing.height * scale
    let bar = CGRect(x: 0, y: size.height - height, width: size.width, height: height)
    ctx.setFillColor(color(0, 0, 0, 0.32))
    ctx.fill(bar)
    ctx.setFillColor(color(1, 1, 1, 0.06))
    ctx.fill(CGRect(x: 0, y: bar.minY, width: size.width, height: max(1, scale / 2)))
    let baseline = bar.minY + height * 0.33
    let font = 13 * scale
    let inset = 18 * scale, gap = 20 * scale
    let leftLimit = island.minX - gap, rightLimit = island.maxX + gap
    // Left: a neutral glyph and synthetic menus.
    var x = inset
    guard x + 10 * scale < leftLimit else { return }
    ctx.setFillColor(color(1, 1, 1, 0.55))
    ctx.fillEllipse(in: CGRect(x: x, y: bar.midY - 5 * scale, width: 10 * scale, height: 10 * scale))
    x += 26 * scale
    for (index, item) in ["Eave", "File", "Edit", "View", "Window", "Help"].enumerated() {
        let width = textWidth(item, size: font)
        guard x + width < leftLimit else { break }
        drawText(ctx, item, at: CGPoint(x: x, y: baseline), size: font, weight: index == 0 ? 0.4 : 0, alpha: 0.62)
        x += width + gap
    }
    // Right: the gallery's fixed clock, then generic status shapes, while they stay clear of the island.
    var right = size.width - inset
    for clock in ["Tue Oct 13  10:30 AM", "Tue 10:30 AM", "10:30"] where right - textWidth(clock, size: font) > rightLimit {
        drawText(ctx, clock, at: CGPoint(x: right, y: baseline), size: font, alpha: 0.62, alignRight: true)
        right -= textWidth(clock, size: font) + gap
        break
    }
    ctx.setStrokeColor(color(1, 1, 1, 0.5))
    ctx.setFillColor(color(1, 1, 1, 0.5))
    ctx.setLineWidth(1 * scale)
    if right - 24 * scale > rightLimit {
        let battery = CGRect(x: right - 24 * scale, y: bar.midY - 5.5 * scale, width: 24 * scale, height: 11 * scale)
        ctx.addPath(CGPath(roundedRect: battery, cornerWidth: 3 * scale, cornerHeight: 3 * scale, transform: nil))
        ctx.strokePath()
        ctx.fill(battery.insetBy(dx: 2 * scale, dy: 2 * scale).divided(atDistance: 15 * scale, from: .minXEdge).slice)
        right -= 24 * scale + gap
    }
    if right - 18 * scale > rightLimit {
        for i in 0..<3 {
            let r = CGFloat(3 + i * 3) * scale
            ctx.addArc(center: CGPoint(x: right - 9 * scale, y: bar.midY - 5 * scale), radius: r, startAngle: .pi / 4,
                       endAngle: .pi * 3 / 4, clockwise: false)
            ctx.strokePath()
        }
        right -= 18 * scale + gap
    }
    if right - 16 * scale > rightLimit {
        ctx.addPath(CGPath(roundedRect: CGRect(x: right - 16 * scale, y: bar.midY - 5 * scale, width: 16 * scale,
                                               height: 10 * scale), cornerWidth: 5 * scale, cornerHeight: 5 * scale,
                           transform: nil))
        ctx.strokePath()
    }
}

// MARK: Compose

let options = parse()
guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: options.input) as CFURL, nil),
      let render = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fail("can’t read \(options.input)") }
let canvas = CGSize(width: options.width, height: options.height)
let ctx = CGContext(data: nil, width: options.width, height: options.height, bitsPerComponent: 8,
                    bytesPerRow: options.width * 4, space: sRGB,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
ctx.interpolationQuality = .high
// The wallpaper is drawn small and scaled up: the result is as smooth, without the gradient dithering noise that
// makes PNGs large.
let small = CGSize(width: (canvas.width / 8).rounded(), height: (canvas.height / 8).rounded())
let wallpaper = CGContext(data: nil, width: Int(small.width), height: Int(small.height), bitsPerComponent: 8,
                          bytesPerRow: 0, space: sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
drawWallpaper(wallpaper, size: small, palette: palette(options.palette))
ctx.draw(wallpaper.makeImage()!, in: CGRect(origin: .zero, size: canvas))

let factor = options.pointScale / options.renderScale
let notchSize = CGSize(width: housing.width * options.pointScale, height: housing.height * options.pointScale)
let notchFrame = CGRect(x: (canvas.width - notchSize.width) / 2, y: canvas.height - notchSize.height,
                        width: notchSize.width, height: notchSize.height)

func drawNotch() {
    ctx.setFillColor(color(0, 0, 0))
    ctx.addPath(housingPath(notchFrame, radius: 10 * options.pointScale))
    ctx.fillPath()
}

if options.window {
    // An opaque window: centered in the space under the menu bar, with macOS's rounded corners and shadow.
    let drawn = CGSize(width: (CGFloat(render.width) * factor).rounded(), height: (CGFloat(render.height) * factor).rounded())
    let below = canvas.height - notchSize.height
    guard drawn.width <= canvas.width, drawn.height <= below else {
        fail("\(options.input) (\(Int(drawn.width))×\(Int(drawn.height))) doesn’t fit the canvas")
    }
    let frame = CGRect(x: ((canvas.width - drawn.width) / 2).rounded(), y: ((below - drawn.height) / 2).rounded(),
                       width: drawn.width, height: drawn.height)
    drawMenuBar(ctx, size: canvas, scale: options.pointScale, avoiding: notchFrame)
    drawNotch()
    let point = options.pointScale
    let outline = CGPath(roundedRect: frame, cornerWidth: 16 * point, cornerHeight: 16 * point, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -22 * point), blur: 70 * point, color: color(0, 0, 0, 0.6))
    ctx.addPath(outline)
    ctx.setFillColor(color(0, 0, 0))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(outline)
    ctx.clip()
    ctx.draw(render, in: frame)
    // The window controls. Setup can't be minimized or zoomed, so those two are dimmed, as AppKit draws them.
    let diameter = 12 * point, top = frame.maxY - 18 * point
    let lights = [color(1, 0.37, 0.34), color(0.5, 0.5, 0.5, 0.35), color(0.5, 0.5, 0.5, 0.35)]
    for (index, light) in lights.enumerated() {
        let x = frame.minX + 18 * point + CGFloat(index) * (diameter + 8 * point)
        ctx.setFillColor(light)
        ctx.fillEllipse(in: CGRect(x: x, y: top - diameter / 2, width: diameter, height: diameter))
    }
    ctx.restoreGState()
    // A hairline edge, light on dark windows and dark on light ones, as macOS draws it.
    ctx.addPath(CGPath(roundedRect: frame.insetBy(dx: point / 4, dy: point / 4), cornerWidth: 16 * point,
                       cornerHeight: 16 * point, transform: nil))
    ctx.setStrokeColor(color(1, 1, 1, 0.16))
    ctx.setLineWidth(point / 2)
    ctx.strokePath()
} else {
    let island = keyed(render, renderScale: options.renderScale)
    let drawn = CGSize(width: (CGFloat(island.width) * factor).rounded(), height: (CGFloat(island.height) * factor).rounded())
    guard drawn.width <= canvas.width, drawn.height <= canvas.height else {
        fail("\(options.input) (\(Int(drawn.width))×\(Int(drawn.height))) doesn’t fit the canvas")
    }
    let frame = CGRect(x: ((canvas.width - drawn.width) / 2).rounded(), y: canvas.height - drawn.height,
                       width: drawn.width, height: drawn.height)
    drawMenuBar(ctx, size: canvas, scale: options.pointScale, avoiding: frame)
    // The hardware notch sits behind the island, so the two read as one shape attached to the top edge.
    drawNotch()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18 * options.pointScale / 2), blur: 60 * options.pointScale / 2,
                  color: color(0, 0, 0, 0.7))
    ctx.draw(island, in: frame)
    ctx.restoreGState()
    ctx.draw(island, in: frame)
}

let image = ctx.makeImage()!
func write(_ image: CGImage, to path: String, type: UTType) -> Bool {
    guard let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                            type.identifier as CFString, 1, nil) else { return false }
    let dpi = 72 * options.pointScale
    let properties: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    return CGImageDestinationFinalize(destination)
}
guard write(image, to: options.output, type: .png) else { fail("can’t write \(options.output)") }
print(options.output)
