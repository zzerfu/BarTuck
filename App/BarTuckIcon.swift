import AppKit

/// Shared BarTuck app-icon drawing. Keep in sync with `script/generate_icon.swift`.
///
/// - Canvas is the full icns frame, including the 824/1024 macOS Dock margin at large sizes.
/// - Every size keeps the 824/1024 footprint so the in-app mark and the Dock icon share the
///   same generous margin; only the hairline stroke and the dimmed diagonal are dropped
///   below 65pt, where they would smear.
enum BarTuckIcon {
    static let indigo = NSColor(srgbRed: 0.369, green: 0.416, blue: 0.824, alpha: 1.0)

    static func draw(in canvas: NSRect) {
        let size = min(canvas.width, canvas.height)
        guard size > 0 else { return }

        let layout = Layout.make(for: size)
        let originX = canvas.minX + layout.origin
        let originY = canvas.minY + layout.origin
        let bodyRect = NSRect(x: originX, y: originY, width: layout.body, height: layout.body)

        let bodyPath = NSBezierPath(roundedRect: bodyRect, xRadius: layout.corner, yRadius: layout.corner)
        indigo.setFill()
        bodyPath.fill()

        if layout.strokeWidth > 0 {
            let inset = layout.strokeWidth / 2.0
            let strokeRect = bodyRect.insetBy(dx: inset, dy: inset)
            let strokeRadius = max(0, layout.corner - inset)
            let strokePath = NSBezierPath(roundedRect: strokeRect, xRadius: strokeRadius, yRadius: strokeRadius)
            strokePath.lineWidth = layout.strokeWidth
            NSColor.white.withAlphaComponent(0.14).setStroke()
            strokePath.stroke()
        }

        let startX = originX + layout.pad
        let startY = originY + layout.pad
        for row in 0..<2 {
            for column in 0..<2 {
                let cellRect = NSRect(
                    x: startX + CGFloat(column) * (layout.cell + layout.gap),
                    y: startY + CGFloat(row) * (layout.cell + layout.gap),
                    width: layout.cell,
                    height: layout.cell
                )
                let cellPath = NSBezierPath(
                    roundedRect: cellRect,
                    xRadius: layout.cellRadius,
                    yRadius: layout.cellRadius
                )
                let isSolid = !layout.dimOffAxis || row == column
                NSColor.white.withAlphaComponent(isSolid ? 1.0 : 0.65).setFill()
                cellPath.fill()
            }
        }
    }

    private struct Layout {
        let origin: CGFloat
        let body: CGFloat
        let corner: CGFloat
        let strokeWidth: CGFloat
        let cell: CGFloat
        let gap: CGFloat
        let pad: CGFloat
        let cellRadius: CGFloat
        let dimOffAxis: Bool

        static func make(for size: CGFloat) -> Layout {
            // One proportional layout for every size: the four cells sit inside the body with
            // the same margin as the generated .icns, instead of filling it edge to edge.
            let body = size * (824.0 / 1024.0)
            let cell = body * 0.22
            let gap = body * 0.085
            let isLarge = size > 64.5
            return Layout(
                origin: (size - body) / 2.0,
                body: body,
                corner: body * 0.225,
                strokeWidth: isLarge ? max(1.0, body * 0.012) : 0,
                cell: cell,
                gap: gap,
                pad: (body - (cell * 2.0 + gap)) / 2.0,
                cellRadius: max(1.0, body * 0.055),
                dimOffAxis: isLarge
            )
        }
    }
}
