import AppKit

/// Las garras del ícono en versión de un solo color, para la barra de menús.
enum MenuIcon {
    static let playing = draw(alpha: 1)
    static let idle = draw(alpha: 0.5)

    private static func draw(alpha: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.withAlphaComponent(alpha).setFill()
            // Mismas proporciones que Icon/make-icon.swift, un poco más gruesas para leerse en chico.
            for (i, half) in ([3.8, 6.3, 8.2, 5.4, 3.1] as [CGFloat]).enumerated() {
                let x = 9 + CGFloat(i - 2) * 3.2
                let top = NSPoint(x: x + half * 0.22, y: 9 + half)
                let bottom = NSPoint(x: x - half * 0.22, y: 9 - half)
                let claw = NSBezierPath()
                claw.move(to: top)
                claw.curve(to: bottom, controlPoint: NSPoint(x: x + 2.2, y: 9))
                claw.curve(to: top, controlPoint: NSPoint(x: x - 2.2, y: 9))
                claw.fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
