import AppKit
import ImageIO
import QuartzCore

/// A desktop-only layer. No writes to the user's wallpaper or screensaver.
@MainActor
final class DesktopBackdrop: NSObject {
    private var panels: [BackdropWindow] = []
    private var url: URL?
    private var image: CGImage?
    private var requestedPixels: [CGSize] = []
    private var work: Task<Void, Never>?
    private var revision = 0
    private var failure: ((String) -> Void)?

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(displaysChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(spaceChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    func show(_ url: URL?, onError: @escaping (String) -> Void) {
        guard let url else { hide(); return }
        if self.url == url {
            failure = onError
            return
        }
        hide()
        self.url = url
        failure = onError
        displaysChanged()
    }

    func hide() {
        revision &+= 1
        work?.cancel()
        work = nil
        url = nil
        image = nil
        failure = nil
        requestedPixels = []
        removeWindows()
    }

    private func fail(_ message: String) {
        let handler = failure
        hide()
        handler?(message)
    }

    @objc private func spaceChanged() {
        guard url != nil else { return }
        for panel in panels { panel.orderFront(nil) }
    }

    @objc private func displaysChanged() {
        guard let url else { return }
        let screens = NSScreen.screens
        let pixels = screens.map { screen in
            CGSize(width: screen.frame.width * screen.backingScaleFactor,
                   height: screen.frame.height * screen.backingScaleFactor)
        }
        if pixels == requestedPixels, image != nil {
            present(on: screens)
            return
        }
        if pixels == requestedPixels, work != nil { return }
        requestedPixels = pixels
        revision &+= 1
        let token = revision
        work?.cancel()
        work = nil
        removeWindows()
        image = nil
        guard !screens.isEmpty else { return }

        work = Task.detached(priority: .userInitiated) { [weak self] in
            let result = autoreleasepool { BackdropDecoder.image(url, for: pixels) }
            guard !Task.isCancelled else { return }
            await self?.finish(result, token: token)
        }
    }

    private func finish(_ result: CGImage?, token: Int) {
        guard revision == token, url != nil else { return }
        work = nil
        guard let result else {
            fail("无法读取解锁后的桌面图片。请重新选择可用的本地图片。")
            return
        }
        image = result
        present(on: NSScreen.screens)
    }

    private func removeWindows() {
        for panel in panels {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        panels.removeAll()
    }

    private func present(on screens: [NSScreen]) {
        guard let image else { return }
        let desktop = Int(CGWindowLevelForKey(.desktopWindow))
        guard desktop + 1 < Int(CGWindowLevelForKey(.desktopIconWindow)) else {
            fail("当前系统没有可用的桌面图层，已保留系统墙纸。")
            return
        }
        removeWindows()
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
            window.backgroundColor = .black
            window.isOpaque = true
            window.setAccessibilityElement(false)
            let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
            // Supply the backing layer explicitly before attaching the view to the window.
            let surface = CALayer()
            surface.frame = view.bounds
            surface.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            surface.contentsGravity = .resizeAspectFill
            surface.contentsScale = screen.backingScaleFactor
            surface.masksToBounds = true
            surface.contents = image
            view.layer = surface
            view.wantsLayer = true
            window.contentView = view
            window.setFrame(screen.frame, display: false)
            panels.append(window)
            window.orderFront(nil)
        }
    }
}

@MainActor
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
