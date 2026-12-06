import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

private final class MenuBarVeilPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@MainActor
private final class VeilSliceView: NSView {
    private var onClick: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(image: CGImage, scale: CGFloat, onClick: (() -> Void)?) {
        self.onClick = onClick
        wantsLayer = true
        layer?.contentsGravity = .resize
        layer?.contentsScale = scale
        layer?.contents = image
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }
}

/// Seamless menu-bar veil panels rendered from a live capture of the clean menu bar strip.
@MainActor
final class MenuBarVeilController {
    struct CapturedStrip: Sendable {
        let image: CGImage
        let topLeftFrame: CGRect
        let displayID: UInt32
        let scale: CGFloat
        let isDarkAppearance: Bool
    }

    var cachedEmptyStrip: CapturedStrip?

    var isActive: Bool {
        panel.isVisible
    }

    private let panel: MenuBarVeilPanel
    private let sliceView = VeilSliceView(frame: .zero)

    init() {
        panel = Self.makePanel(contentView: sliceView)
    }

    private static func makePanel(contentView: NSView) -> MenuBarVeilPanel {
        let panel = MenuBarVeilPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView.autoresizingMask = [.width, .height]
        panel.contentView = contentView
        return panel
    }

    func invalidateCache() {
        cachedEmptyStrip = nil
    }

    func captureEmptyStrip(
        on screen: NSScreen,
        leftX: CGFloat,
        rightX: CGFloat,
        menuBarHeight: CGFloat
    ) async -> CapturedStrip? {
        guard CGPreflightScreenCaptureAccess(),
              rightX - leftX >= 8,
              menuBarHeight >= 16 else {
            return nil
        }

        let targetDisplayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let scale = max(1.0, screen.backingScaleFactor)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let isDark = (NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing())
            .bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        let captured: (image: CGImage, topLeftFrame: CGRect, displayID: UInt32)? =
            await MenuBarItemService.shared.withDeadline(600) {
                do {
                    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                    guard let display = content.displays.first(where: { display in
                        if let targetDisplayID { return display.displayID == targetDisplayID }
                        return true
                    }) ?? content.displays.first else {
                        return nil
                    }

                    let captureX = max(0, leftX - display.frame.minX)
                    let captureWidth = min(CGFloat(display.width) - captureX, rightX - (display.frame.minX + captureX))
                    guard captureWidth >= 8 else { return nil }

                    let excluded = content.windows.filter {
                        $0.owningApplication?.processID == ownPID && $0.windowLayer != 25
                    }
                    let filter = SCContentFilter(display: display, excludingWindows: excluded)

                    let config = SCStreamConfiguration()
                    config.sourceRect = CGRect(x: captureX, y: 0, width: captureWidth, height: menuBarHeight)
                    config.width = max(1, Int((captureWidth * scale).rounded()))
                    config.height = max(1, Int((menuBarHeight * scale).rounded()))
                    config.showsCursor = false

                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    let topLeftFrame = CGRect(
                        x: display.frame.minX + captureX,
                        y: display.frame.minY,
                        width: captureWidth,
                        height: menuBarHeight
                    )
                    return (image, topLeftFrame, display.displayID)
                } catch {
                    return nil
                }
            }

        guard let captured else { return nil }
        let strip = CapturedStrip(
            image: captured.image,
            topLeftFrame: captured.topLeftFrame,
            displayID: captured.displayID,
            scale: scale,
            isDarkAppearance: isDark
        )
        cachedEmptyStrip = strip
        return strip
    }

    func showFull(
        coverMinX: CGFloat,
        coverMaxX: CGFloat,
        using strip: CapturedStrip,
        ignoresMouseEvents: Bool = true,
        onClick: (() -> Void)? = nil
    ) {
        showSlice(
            panel: panel,
            sliceView: sliceView,
            coverMinX: coverMinX,
            coverMaxX: coverMaxX,
            using: strip,
            ignoresMouseEvents: ignoresMouseEvents,
            onClick: onClick
        )
    }

    func hide() {
        panel.orderOut(nil)
    }

    private func showSlice(
        panel: MenuBarVeilPanel,
        sliceView: VeilSliceView,
        coverMinX: CGFloat,
        coverMaxX: CGFloat,
        using strip: CapturedStrip,
        ignoresMouseEvents: Bool,
        onClick: (() -> Void)?
    ) {
        let clampedMinX = max(strip.topLeftFrame.minX, min(coverMinX, strip.topLeftFrame.maxX))
        let clampedMaxX = min(strip.topLeftFrame.maxX, max(coverMaxX, clampedMinX))
        let width = clampedMaxX - clampedMinX
        guard width >= 1 else {
            panel.orderOut(nil)
            return
        }

        let imageBounds = CGRect(x: 0, y: 0, width: strip.image.width, height: strip.image.height)
        let rawCrop = CGRect(
            x: (clampedMinX - strip.topLeftFrame.minX) * strip.scale,
            y: 0,
            width: width * strip.scale,
            height: CGFloat(strip.image.height)
        ).integral.intersection(imageBounds)

        guard !rawCrop.isNull,
              rawCrop.width >= 1,
              rawCrop.height >= 1,
              let cropped = strip.image.cropping(to: rawCrop) else {
            panel.orderOut(nil)
            return
        }

        sliceView.update(image: cropped, scale: strip.scale, onClick: onClick)
        panel.ignoresMouseEvents = ignoresMouseEvents

        let topLeftRect = CGRect(
            x: clampedMinX,
            y: strip.topLeftFrame.minY,
            width: width,
            height: strip.topLeftFrame.height
        )
        panel.setFrame(Self.topLeftToAppKit(topLeftRect), display: true)
        panel.orderFrontRegardless()
    }

    private static func topLeftToAppKit(_ rect: CGRect) -> NSRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(
            x: rect.minX,
            y: primaryHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }
}
