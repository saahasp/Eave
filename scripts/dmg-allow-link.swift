// Gives the release disk image's "Allow Eave" link its own icon: a blue rounded square with a white check, drawn
// here so no system artwork is copied. Used by scripts/release.sh.
//
// Usage: swift scripts/dmg-allow-link.swift <file.webloc>
import AppKit

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("Usage: dmg-allow-link.swift <file.webloc>\n".utf8))
    exit(2)
}
let path = CommandLine.arguments[1]

let icon = NSImage(size: NSSize(width: 512, height: 512), flipped: false) { rect in
    let tile = NSBezierPath(roundedRect: rect.insetBy(dx: 40, dy: 40), xRadius: 96, yRadius: 96)
    let colors = [NSColor(srgbRed: 0.30, green: 0.56, blue: 1, alpha: 1),
                  NSColor(srgbRed: 0.12, green: 0.36, blue: 0.92, alpha: 1)]
    NSGradient(colors: colors)?.draw(in: tile, angle: -90)
    let check = NSBezierPath()
    check.move(to: NSPoint(x: 160, y: 262))
    check.line(to: NSPoint(x: 228, y: 190))
    check.line(to: NSPoint(x: 356, y: 330))
    check.lineWidth = 46
    check.lineCapStyle = .round
    check.lineJoinStyle = .round
    NSColor.white.setStroke()
    check.stroke()
    return true
}
guard NSWorkspace.shared.setIcon(icon, forFile: path) else {
    FileHandle.standardError.write(Data("Could not set the icon on \(path).\n".utf8))
    exit(1)
}
