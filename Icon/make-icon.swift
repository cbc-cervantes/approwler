// Dibuja el ícono y genera AppIcon.icns. Uso: swift Icon/make-icon.swift
import AppKit

let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: rgb, components: [CGFloat(hex >> 16 & 255) / 255, CGFloat(hex >> 8 & 255) / 255,
                                          CGFloat(hex & 255) / 255, alpha])!
}
func gradient(_ a: Int, _ b: Int) -> CGGradient {
    CGGradient(colorsSpace: rgb, colors: [color(a), color(b)] as CFArray, locations: [0, 1])!
}

func draw(_ pixels: Int) -> Data {
    let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    c.scaleBy(x: scale, y: scale)
    func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
        CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
    func fill(_ path: CGPath, _ g: CGGradient) {
        c.saveGState(); c.addPath(path); c.clip()
        let b = path.boundingBox
        c.drawLinearGradient(g, start: CGPoint(x: b.midX, y: b.maxY), end: CGPoint(x: b.midX, y: b.minY), options: [])
        c.restoreGState()
    }

    // Fondo
    let tile = rounded(CGRect(x: 100, y: 100, width: 824, height: 824), 186)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 24 * scale, color: color(0x000000, 0.35))
    c.addPath(tile); c.setFillColor(color(0x1B0A33)); c.fillPath()
    c.restoreGState()
    fill(tile, gradient(0x2B0F52, 0x0B0318))

    // Cinco garras que también son las barras de un ecualizador
    for (i, half) in ([150, 255, 330, 215, 120] as [CGFloat]).enumerated() {
        let x = 512 + CGFloat(i - 2) * 122
        let top = CGPoint(x: x + half * 0.22, y: 512 + half)
        let bottom = CGPoint(x: x - half * 0.22, y: 512 - half)
        let claw = CGMutablePath()
        claw.move(to: top)
        claw.addQuadCurve(to: bottom, control: CGPoint(x: x + 64, y: 512))
        claw.addQuadCurve(to: top, control: CGPoint(x: x - 64, y: 512))
        claw.closeSubpath()
        c.saveGState()
        c.setShadow(offset: .zero, blur: 40 * scale, color: color(0x9A35FF))
        c.addPath(claw); c.setFillColor(color(0x9A35FF)); c.fillPath()
        c.restoreGState()
        fill(claw, gradient(0xF6E3FF, 0x8A2BF0))
    }
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", folder.appendingPathComponent("AppIcon.icns").path]
try tool.run()
tool.waitUntilExit()
try? FileManager.default.removeItem(at: set)
exit(tool.terminationStatus)
