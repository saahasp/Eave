// Draws the release disk image's background: a dark gradient, an arrow from the app to Applications and a
// one-line instruction. Used by scripts/release.sh, which combines the 1x and 2x renders into one TIFF.
//
// Usage: swift scripts/dmg-background.swift <output.png> <scale> [version]
// The canvas is 640 × 400 points. The icons sit at (170, 190) and (470, 190), measured from the top left, as
// set in release.sh's Finder layout.
import AppKit

let arguments = CommandLine.arguments
guard arguments.count >= 3, let scale = Double(arguments[2]), scale >= 1 else {
    FileHandle.standardError.write(Data("Usage: dmg-background.swift <output.png> <scale> [version]\n".utf8))
    exit(2)
}
let output = URL(fileURLWithPath: arguments[1])
let version = arguments.count > 3 ? arguments[3] : nil

let size = CGSize(width: 640, height: 400)
let pixels = (width: Int(size.width * scale), height: Int(size.height * scale))
guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels.width, pixelsHigh: pixels.height,
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: rep) else {
    FileHandle.standardError.write(Data("Could not create a bitmap context.\n".utf8))
    exit(1)
}
rep.size = size

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
let cg = context.cgContext
cg.scaleBy(x: scale, y: scale)

// Background: near-black with a faint cool glow behind the icons. AppKit's origin is the bottom left.
let colors = [NSColor(srgbRed: 0.075, green: 0.082, blue: 0.106, alpha: 1).cgColor,
              NSColor(srgbRed: 0.035, green: 0.039, blue: 0.051, alpha: 1).cgColor] as CFArray
if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1]) {
    cg.drawLinearGradient(gradient, start: CGPoint(x: 0, y: size.height), end: CGPoint(x: 0, y: 0), options: [])
}
let glow = [NSColor(srgbRed: 0.33, green: 0.47, blue: 1, alpha: 0.10).cgColor,
            NSColor(srgbRed: 0.33, green: 0.47, blue: 1, alpha: 0).cgColor] as CFArray
if let radial = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: glow, locations: [0, 1]) {
    let center = CGPoint(x: size.width / 2, y: size.height - 190)
    cg.drawRadialGradient(radial, startCenter: center, startRadius: 0, endCenter: center, endRadius: 300, options: [])
}

// Arrow between the two icon positions (y = 190 from the top).
let arrowY = size.height - 190
let arrow = NSBezierPath()
arrow.move(to: CGPoint(x: 262, y: arrowY))
arrow.line(to: CGPoint(x: 372, y: arrowY))
arrow.lineWidth = 3
arrow.lineCapStyle = .round
NSColor(white: 1, alpha: 0.35).setStroke()
arrow.stroke()
let head = NSBezierPath()
head.move(to: CGPoint(x: 360, y: arrowY + 11))
head.line(to: CGPoint(x: 376, y: arrowY))
head.line(to: CGPoint(x: 360, y: arrowY - 11))
head.lineWidth = 3
head.lineCapStyle = .round
head.lineJoinStyle = .round
head.stroke()

func draw(_ text: String, font: NSFont, color: NSColor, centerY: CGFloat) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
    let string = NSAttributedString(string: text, attributes: attributes)
    let height = string.size().height
    string.draw(in: CGRect(x: 0, y: centerY - height / 2, width: size.width, height: height))
}

draw("Eave", font: .systemFont(ofSize: 22, weight: .semibold), color: NSColor(white: 1, alpha: 0.92),
     centerY: size.height - 52)
draw("Drag Eave to Applications to install", font: .systemFont(ofSize: 13, weight: .regular),
     color: NSColor(white: 1, alpha: 0.6), centerY: 92)
draw(version.map { "Version \($0) · First launch: System Settings → Privacy & Security → Open Anyway" }
        ?? "First launch: System Settings → Privacy & Security → Open Anyway",
     font: .systemFont(ofSize: 11, weight: .regular), color: NSColor(white: 1, alpha: 0.38), centerY: 46)

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else {
    FileHandle.standardError.write(Data("Could not encode the PNG.\n".utf8))
    exit(1)
}
do {
    try png.write(to: output)
} catch {
    FileHandle.standardError.write(Data("Could not write \(output.path): \(error)\n".utf8))
    exit(1)
}
