import AppKit
import ImageIO
import QuartzCore
import os

/// One decoded image, shared by all desktops. Window order alone changes on
/// lock and unlock. No video player, display link, polling or animation timer.
@MainActor
final class DesktopBackdrop: NSObject {
    private let logger = Logger(subsystem: "io.github.taozhangrc.Drift", category: "Desktop")
    private var panels: [BackdropWindow] = []
    private var url: URL?
    private var sizes: [CGSize] = []
    private var visible = false

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(displayChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(spaceChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    func clear() {
        conceal()
        for panel in panels { panel.close() }
        panels.removeAll()
        url = nil
        sizes = []
    }

    func conceal() {
        guard visible else { return }
        visible = false
        for window in panels { window.orderOut(nil) }
    }

    @objc private func spaceChanged() {
        if visible { for window in panels { window.orderFront(nil) } }
    }

    @objc private func displayChanged() {
        if visible, let url { present(url) }
    }

    func present(_ target: URL) {
        let screens = NSScreen.screens
        let pixels = screens.map { CGSize(width: $0.frame.width * $0.backingScaleFactor,
                                          height: $0.frame.height * $0.backingScaleFactor) }
        let desktop = Int(CGWindowLevelForKey(.desktopWindow))
        guard !screens.isEmpty, desktop + 1 < Int(CGWindowLevelForKey(.desktopIconWindow))
        else { clear(); return }
        if target != url || pixels != sizes || panels.count != screens.count {
            guard let image = autoreleasepool(invoking: { BackdropDecoder.image(target, for: pixels) }) else {
                clear()
                logger.error("Failed to load desktop photo")
                return
            }
            clear()
            url = target
            sizes = pixels
            let storage = PhotoSurface.make(image)
            for screen in screens {
                let window = BackdropWindow(contentRect: screen.frame, styleMask: .borderless,
                                            backing: .buffered, defer: true)
                window.level = NSWindow.Level(rawValue: desktop + 1)
                window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle,
                                             .fullScreenNone, .fullScreenDisallowsTiling]
                window.animationBehavior = .none
                window.ignoresMouseEvents = true
                window.isMovable = false
                window.isReleasedWhenClosed = false
                window.isRestorable = false
                window.isExcludedFromWindowsMenu = true
                window.hasShadow = false
                window.canHide = false
                window.hidesOnDeactivate = false
                window.backgroundColor = .clear
                window.isOpaque = false
                window.setAccessibilityElement(false)
                let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
                let surface = CALayer()
                surface.frame = view.bounds
                surface.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
                surface.contentsGravity = .resizeAspectFill
                surface.contentsScale = screen.backingScaleFactor
                surface.masksToBounds = true
                if let storage { surface.contents = storage }
                else { surface.contents = image }
                view.layer = surface
                view.wantsLayer = true
                window.contentView = view
                panels.append(window)
            }
            logger.notice("Loaded desktop photo, \(image.width) x \(image.height), shared surface: \(storage != nil)")
        }
        for (window, screen) in zip(panels, screens) {
            if window.frame != screen.frame { window.setFrame(screen.frame, display: false) }
            guard !visible else { continue }
            let fade = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            window.alphaValue = fade ? 0 : 1
            window.orderFront(nil)
            if fade {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.27
                    context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    window.animator().alphaValue = 1
                }
            }
        }
        if !visible { logger.notice("Presented desktop photo") }
        visible = true
    }
}
private final class BackdropWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private enum BackdropDecoder {
    static func image(_ url: URL, for displays: [CGSize]) -> CGImage? {
        guard !Task.isCancelled, url.isFileURL,
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let source = CGImageSourceCreateWithURL(url as CFURL,
                  [kCGImageSourceShouldCache: false] as CFDictionary),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (info[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let h = (info[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              w > 0, h > 0, w.isFinite, h.isFinite else { return nil }
        let sideways = (5...8).contains((info[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1)
        let (width, height) = sideways ? (h, w) : (w, h)
        // Share one raster across displays. Bound panoramic and portrait images too.
        let scale = displays.map { max($0.width / width, $0.height / height) }.max() ?? 1
        let limited = min(1, scale, sqrt(24_000_000 / (width * height)))
        let edge = max(1, min(8192, Int(ceil(limited * max(width, height)))))
        if Double(edge) >= max(width, height),
           ((info[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) == 1 {
            return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache:false, kCGImageSourceShouldCacheImmediately:false] as CFDictionary)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: edge
        ]
        guard !Task.isCancelled else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
