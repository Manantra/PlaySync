// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit

let width = 620, height = 354
let path = URL(fileURLWithPath: CommandLine.arguments[1])
func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func render(scale: Int) throws {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale,
                                  pixelsHigh: height * scale, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let canvas = NSRect(x: 0, y: 0, width: width, height: height)
    NSGradient(starting: color(0xF5F7FC), ending: color(0xE2E8F7))!.draw(in: canvas, angle: -36)

    func text(_ value: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight, ink: UInt32) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color(ink), .paragraphStyle: paragraph
        ]
        (value as NSString).draw(in: NSRect(x: 20, y: CGFloat(height) - y - size * 1.6,
                                           width: CGFloat(width - 40), height: size * 1.6),
                                 withAttributes: attrs)
    }

    // Coordinates follow Finder's top-left icon positioning.
    func tile(_ x: CGFloat) {
        let rect = NSRect(x: x - 82, y: CGFloat(height) - 260, width: 164, height: 160)
        let shape = NSBezierPath(roundedRect: rect, xRadius: 23, yRadius: 23)
        color(0xFFFFFF, alpha: 0.53).setFill()
        shape.fill()
        color(0x95A5CF, alpha: 0.24).setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }
    text("PlaySync", y: 22, size: 31, weight: .semibold, ink: 0x182746)
    text("Discord Rich Presence for PlayStation", y: 65, size: 14, weight: .medium, ink: 0x465577)
    tile(158)
    tile(462)

    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 267, y: CGFloat(height) - 174))
    arrow.line(to: NSPoint(x: 352, y: CGFloat(height) - 174))
    arrow.line(to: NSPoint(x: 333, y: CGFloat(height) - 155))
    arrow.move(to: NSPoint(x: 352, y: CGFloat(height) - 174))
    arrow.line(to: NSPoint(x: 333, y: CGFloat(height) - 193))
    arrow.lineWidth = 5
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    color(0x6373C9).setStroke()
    arrow.stroke()

    text("Drag PlaySync to Applications", y: 270, size: 17, weight: .semibold, ink: 0x182746)
    text("macOS 13+  •  Quit PlaySync before updating", y: 303, size: 12, weight: .regular, ink: 0x52617E)
    NSGraphicsContext.restoreGraphicsState()
    let destination = path.deletingPathExtension().appendingPathExtension("\(scale)x.png")
    try bitmap.representation(using: .png, properties: [:])!.write(to: destination)
}

try render(scale: 1)
try render(scale: 2)
