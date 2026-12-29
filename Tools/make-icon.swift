// Draws the Upinel RTSP Lite icon and writes Resources/AppIcon.icns.
// Run from the project folder:  swift Tools/make-icon.swift
import AppKit

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)

    // Standard macOS icon plate: 824pt rounded square on a 1024pt canvas.
    let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: NSColor(srgbRed: 0.16, green: 0.20, blue: 0.28, alpha: 1),
               ending: NSColor(srgbRed: 0.04, green: 0.06, blue: 0.10, alpha: 1))!.draw(in: plate, angle: -90)

    // Lens ring.
    NSColor.white.setStroke()
    let ring = NSBezierPath(ovalIn: NSRect(x: 292, y: 292, width: 440, height: 440))
    ring.lineWidth = 44
    ring.stroke()

    // Play triangle, nudged right so it looks centred.
    NSColor.white.setFill()
    let play = NSBezierPath()
    play.move(to: NSPoint(x: 462, y: 412))
    play.line(to: NSPoint(x: 462, y: 612))
    play.line(to: NSPoint(x: 630, y: 512))
    play.close()
    play.lineJoinStyle = .round
    play.lineWidth = 28
    play.fill()
    play.stroke()

    // Live dot.
    NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: 716, y: 716, width: 92, height: 92)).fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let iconset = fm.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
try fm.createDirectory(atPath: "Resources", withIntermediateDirectories: true)
try draw(1024).write(to: URL(fileURLWithPath: "Resources/AppIcon.png"))
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try tool.run()
tool.waitUntilExit()
try? fm.removeItem(at: iconset)
print(tool.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns" : "iconutil failed")
