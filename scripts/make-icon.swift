// Draws the Eave app icon: a graphite tile with a black notch hanging from its top edge, lit from beneath by a
// cyan-to-violet glow, like light under the eave of a roof. Pure CoreGraphics, no external images.
//
// Usage: swift scripts/make-icon.swift [output-dir]   (default: Resources, writes Eave.icns there)
//        swift scripts/make-icon.swift --png <size> <output.png>
//
// Layout follows the macOS icon grid: on a 1024-pixel canvas the tile is 824 pixels square, inset 100 pixels, with a
// continuous-curvature outline and a soft drop shadow inside the margin. Sizes of 32 pixels and below
// are drawn with a larger notch, a heavier rim and no fine detail so the mark stays legible at 16 pixels.
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: sRGB, components: [CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255,
                                           CGFloat(hex & 0xFF) / 255, alpha])!
}

func gradient(_ stops: [(CGColor, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: sRGB, colors: stops.map(\.0) as CFArray, locations: stops.map(\.1))!
}

/// The continuous-curvature rounded square macOS uses for app icons (SwiftUI's continuous corner style).
func squircle(_ rect: CGRect) -> CGPath {
    RoundedRectangle(cornerRadius: rect.width * 0.225, style: .continuous).path(in: rect).cgPath
}

/// The notch: flush with `top`, rounded lower corners, and small outward flares where it meets the top edge, like
/// the camera housing on a MacBook display. Coordinates are y-up.
func notchPath(centerX: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat, radius: CGFloat,
               flare: CGFloat) -> CGPath {
    let left = centerX - width / 2, right = centerX + width / 2, bottom = top - height
    let path = CGMutablePath()
    // Start above the top edge so the shape is clipped cleanly by the tile.
    path.move(to: CGPoint(x: left - flare, y: top + height))
    path.addLine(to: CGPoint(x: left - flare, y: top))
    path.addQuadCurve(to: CGPoint(x: left, y: top - flare), control: CGPoint(x: left, y: top))
    path.addLine(to: CGPoint(x: left, y: bottom + radius))
    path.addArc(tangent1End: CGPoint(x: left, y: bottom), tangent2End: CGPoint(x: left + radius, y: bottom),
                radius: radius)
    path.addLine(to: CGPoint(x: right - radius, y: bottom))
    path.addArc(tangent1End: CGPoint(x: right, y: bottom), tangent2End: CGPoint(x: right, y: bottom + radius),
                radius: radius)
    path.addLine(to: CGPoint(x: right, y: top - flare))
    path.addQuadCurve(to: CGPoint(x: right + flare, y: top), control: CGPoint(x: right, y: top))
    path.addLine(to: CGPoint(x: right + flare, y: top + height))
    path.closeSubpath()
    return path
}

func drawIcon(pixels: Int) -> CGImage {
    let size = CGFloat(pixels)
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    // Work in 1024-unit design space.
    let u = size / 1024
    ctx.scaleBy(x: u, y: u)
    let small = pixels <= 32

    // Tile on the macOS grid: 824 square inset 100 (slightly larger at tiny sizes for legibility).
    let inset: CGFloat = small ? 64 : 100
    let tileRect = CGRect(x: inset, y: inset, width: 1024 - 2 * inset, height: 1024 - 2 * inset)
    let tile = squircle(tileRect)

    // Drop shadow.
    if !small {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.38))
        ctx.addPath(tile)
        ctx.setFillColor(rgb(0x16181D))
        ctx.fillPath()
        ctx.restoreGState()
    }

    ctx.saveGState()
    ctx.addPath(tile)
    ctx.clip()

    // Graphite body: cool, slightly lighter at the top.
    ctx.drawLinearGradient(gradient(small
                                    ? [(rgb(0x5C6272), 0), (rgb(0x3A3E49), 0.55), (rgb(0x23262D), 1)]
                                    : [(rgb(0x383C46), 0), (rgb(0x25282F), 0.45), (rgb(0x15171B), 1)]),
                           start: CGPoint(x: 512, y: tileRect.maxY), end: CGPoint(x: 512, y: tileRect.minY),
                           options: [])

    // Notch geometry.
    let notchWidth: CGFloat = small ? 460 : 470
    let notchHeight: CGFloat = small ? 270 : 196
    let notchRadius: CGFloat = small ? 120 : 92
    let flare: CGFloat = small ? 0 : 26
    let top = tileRect.maxY
    let notchBottom = top - notchHeight

    // Light spill beneath the notch: a wide violet wash and a tighter cyan core.
    func glow(center: CGPoint, radius: CGFloat, scaleY: CGFloat, color: UInt32, alpha: CGFloat) {
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.scaleBy(x: 1, y: scaleY)
        ctx.drawRadialGradient(gradient([(rgb(color, alpha), 0), (rgb(color, alpha * 0.45), 0.42),
                                         (rgb(color, 0), 1)]),
                               startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: radius, options: [])
        ctx.restoreGState()
    }
    glow(center: CGPoint(x: 512, y: notchBottom), radius: small ? 480 : 540, scaleY: 0.78,
         color: 0x7064FF, alpha: small ? 0.35 : 0.26)
    glow(center: CGPoint(x: 512, y: notchBottom), radius: small ? 300 : 280, scaleY: 0.55,
         color: 0x38D6F5, alpha: small ? 0.45 : 0.5)

    // A faint horizon line across the lower body, like the edge of a lit surface.
    if !small {
        ctx.saveGState()
        let horizon = CGRect(x: tileRect.minX, y: tileRect.minY, width: tileRect.width, height: 300)
        ctx.clip(to: horizon)
        ctx.drawLinearGradient(gradient([(rgb(0x000000, 0), 0), (rgb(0x000000, 0.28), 1)]),
                               start: CGPoint(x: 512, y: horizon.maxY), end: CGPoint(x: 512, y: horizon.minY),
                               options: [])
        ctx.restoreGState()
    }

    let notch = notchPath(centerX: 512, top: top, width: notchWidth, height: notchHeight, radius: notchRadius,
                          flare: flare)

    // Rim light: the notch outline stroked with the accent gradient, with a soft bloom. It is drawn in its own layer
    // and faded out toward the top edge, so the light reads as coming from under the notch.
    let rimWidth: CGFloat = small ? 44 : 22
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    if !small {
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 48, color: rgb(0x58B4FF, 0.8))
        ctx.addPath(notch)
        ctx.setFillColor(rgb(0x000000))
        ctx.fillPath()
        ctx.restoreGState()
    }
    ctx.saveGState()
    ctx.addPath(notch)
    ctx.setLineWidth(rimWidth * 2)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(gradient([(rgb(0x3FE0F7), 0), (rgb(0x6C8BFF), 0.5), (rgb(0x9B6BFF), 1)]),
                           start: CGPoint(x: 512 - notchWidth / 2, y: 0),
                           end: CGPoint(x: 512 + notchWidth / 2, y: 0), options: [])
    ctx.restoreGState()
    ctx.setBlendMode(.destinationIn)
    ctx.drawLinearGradient(gradient([(rgb(0x000000, 1), 0), (rgb(0x000000, 1), small ? 0.6 : 0.42),
                                     (rgb(0x000000, 0), 1)]),
                           start: CGPoint(x: 512, y: notchBottom), end: CGPoint(x: 512, y: top - (small ? 0 : 20)),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.endTransparencyLayer()

    // The notch itself: true black with a hint of depth.
    ctx.saveGState()
    ctx.addPath(notch)
    ctx.clip()
    ctx.drawLinearGradient(gradient([(rgb(0x000000), 0), (rgb(0x000000), 0.6), (rgb(0x0A0B0F), 1)]),
                           start: CGPoint(x: 512, y: top), end: CGPoint(x: 512, y: notchBottom), options: [])
    if !small {
        // A camera lens, barely there.
        let lens = CGRect(x: 512 + notchWidth * 0.2 - 15, y: top - notchHeight * 0.42 - 15, width: 30, height: 30)
        ctx.drawRadialGradient(gradient([(rgb(0x2A3550), 0), (rgb(0x10141F), 0.6), (rgb(0x050608), 1)]),
                               startCenter: CGPoint(x: lens.midX - 4, y: lens.midY + 4), startRadius: 0,
                               endCenter: CGPoint(x: lens.midX, y: lens.midY), endRadius: 15, options: [])
    }
    ctx.restoreGState()

    // A hot, thin edge where the black meets the light.
    if !small {
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.addPath(notch)
        ctx.setLineWidth(7)
        ctx.setStrokeColor(rgb(0xE6F6FF, 0.55))
        ctx.strokePath()
        ctx.setBlendMode(.destinationIn)
        ctx.drawLinearGradient(gradient([(rgb(0x000000, 1), 0), (rgb(0x000000, 1), 0.3), (rgb(0x000000, 0), 0.8)]),
                               start: CGPoint(x: 512, y: notchBottom), end: CGPoint(x: 512, y: top),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.endTransparencyLayer()
    }

    // Top sheen and a hairline inner edge for depth.
    if !small {
        ctx.saveGState()
        ctx.addPath(tile)
        ctx.setLineWidth(6)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        ctx.drawLinearGradient(gradient([(rgb(0xFFFFFF, 0.16), 0), (rgb(0xFFFFFF, 0.03), 0.5),
                                         (rgb(0xFFFFFF, 0.06), 1)]),
                               start: CGPoint(x: 512, y: tileRect.maxY), end: CGPoint(x: 512, y: tileRect.minY),
                               options: [])
        ctx.restoreGState()
    }
    ctx.restoreGState()
    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { fatalError("Could not create \(url.path)") }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("Could not write \(url.path)") }
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "--png" {
    guard arguments.count == 3, let pixels = Int(arguments[1]) else {
        FileHandle.standardError.write(Data("Usage: make-icon.swift --png <size> <output.png>\n".utf8))
        exit(2)
    }
    writePNG(drawIcon(pixels: pixels), to: URL(fileURLWithPath: arguments[2]))
    exit(0)
}

let outputDirectory = URL(fileURLWithPath: arguments.first ?? "Resources")
let work = FileManager.default.temporaryDirectory.appendingPathComponent("eave-icon-\(UUID().uuidString)")
let iconset = work.appendingPathComponent("Eave.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: work) }

for points in [16, 32, 128, 256, 512] {
    writePNG(drawIcon(pixels: points), to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    writePNG(drawIcon(pixels: points * 2), to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", outputDirectory.appendingPathComponent("Eave.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { exit(iconutil.terminationStatus) }
print(outputDirectory.appendingPathComponent("Eave.icns").path)
