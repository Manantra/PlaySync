import AppKit

let svg = URL(fileURLWithPath: "assets/playsync.svg")
guard let image = NSImage(contentsOf: svg) else {
    fatalError("Could not read assets/playsync.svg")
}
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let folder = output.deletingLastPathComponent().appendingPathComponent("PlaySync.iconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: folder) }
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = size * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
        NSGraphicsContext.restoreGraphicsState()
        if px == 1024 { try rep.representation(using: .png, properties: [:])!.write(to: output.deletingLastPathComponent().appendingPathComponent("PlaySync.png")) }
        let suffix = scale == 2 ? "@2x" : ""
        try rep.representation(using: .png, properties: [:])!.write(
            to: folder.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", folder.path, "-o", output.path]
try tool.run()
tool.waitUntilExit()
if tool.terminationStatus != 0 { exit(tool.terminationStatus) }
