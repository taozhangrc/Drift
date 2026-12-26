import SwiftUI
import AppKit

@main
@MainActor
final class AerialApplication: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private var model: AppModel!
    private var statusItem: NSStatusItem?

    static func main() {
        let app = NSApplication.shared
        let delegate = AerialApplication()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        model = AppModel()
        model.statusChanged = { [weak self] in self?.updateMenuBar() }
        let rect = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 850)
        let size = NSSize(width: min(1120, rect.width - 58), height: min(816, rect.height - 44))
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
        window = win
        win.title = "Drift"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.titlebarSeparatorStyle = .none
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.minSize = NSSize(width: 795, height: 570)
        let root = NSHostingView(rootView: Gallery(model: model))
        root.sizingOptions = []
        win.contentView = root
        win.center()
        menuBar()
        updateMenuBar()
        let center = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            center.addObserver(self, selector: #selector(resume), name: event, object: nil)
        }
        for event in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            center.addObserver(self, selector: #selector(suspend), name: event, object: nil)
        }
        center.addObserver(self, selector: #selector(sessionActive), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(sessionInactive), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        let dc = DistributedNotificationCenter.default()
        dc.addObserver(self, selector: #selector(saverStart), name: Notification.Name("com.apple.screensaver.didstart"), object: nil)
        dc.addObserver(self, selector: #selector(saverStop), name: Notification.Name("com.apple.screensaver.didstop"), object: nil)
        dc.addObserver(self, selector: #selector(locked), name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        dc.addObserver(self, selector: #selector(unlocked), name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        win.setFrameAutosaveName("Drift.Main")
        show()
    }

    @objc private func saverStart() { model?.saverChanged(true) }
    @objc private func saverStop() { model?.saverChanged(false) }
    @objc private func sessionActive() { model?.inactivityChanged(false) }
    @objc private func sessionInactive() { model?.inactivityChanged(true) }
    @objc private func suspend() { model?.sleepChanged(true) }
    @objc private func locked() { model?.lockChanged(true) }
    @objc private func resume() { model?.sleepChanged(false) }
    @objc private func unlocked() { model?.lockChanged(false) }

    @objc private func show() {
        guard let window else { return }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        model?.reload()
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if model.busy { sender.miniaturize(nil); return false }
        if model.keepsRunning {
            sender.orderOut(nil)
            NSApp.setActivationPolicy(.accessory)
            return false
        }
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !model.keepsRunning }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model?.busy == true {
            show()
            model?.say("正在处理视频或墙纸，请等待完成或先取消导入。")
            return .terminateCancel
        }
        return .terminateNow
    }
    @objc private func browse() { show(); model.browse() }
    @objc private func options() { show(); model.showOptions = true }
    @objc private func advance() { model.advance() }
    @objc private func pause() { model.pause(); show() }
    @objc private func disableImage() { model.useDesktopMode(.system) }
    @objc private func openSettings() { openWallpapers() }

    private func action(_ name: String, _ selector: Selector, _ key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: name, action: selector, keyEquivalent: key)
        item.target = self
        return item
    }

    private func updateMenuBar() {
        guard model.keepsRunning else {
            if let item = statusItem { NSStatusBar.system.removeStatusItem(item); statusItem = nil }
            if !window.isVisible && !window.isMiniaturized && NSApp.activationPolicy() == .accessory { show() }
            return
        }
        if statusItem == nil {
            statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            let image = Bundle.main.url(forResource: "DriftTemplate", withExtension: "svg")
                .flatMap { NSImage(contentsOf: $0) } ?? NSImage(systemSymbolName: "wind", accessibilityDescription: "Drift")
            image?.size = NSSize(width: 18, height: 18)
            image?.isTemplate = true
            image?.accessibilityDescription = "Drift"
            statusItem?.button?.image = image
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let info = NSMenuItem(title: "Drift · " + model.status, action: nil, keyEquivalent: "")
        info.isEnabled = false
        menu.addItem(info)
        menu.addItem(.separator())
        menu.addItem(action("打开 Drift", #selector(show)))
        if model.rotation.enabled {
            let next = action("立即切换", #selector(advance))
            next.isEnabled = !model.busy
            menu.addItem(next)
            let stop = action("暂停轮换", #selector(pause))
            stop.isEnabled = !model.busy
            menu.addItem(stop)
        }
        if model.desktop.mode != .system {
            let stop = action("使用系统定格画面", #selector(disableImage))
            stop.isEnabled = !model.busy
            menu.addItem(stop)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 Drift", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem?.menu = menu
    }

    private func menuBar() {
        let menu = NSMenu()
        func append(_ title: String) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let list = NSMenu(title: title)
            item.submenu = list
            menu.addItem(item)
            return list
        }
        let app = append("Drift")
        app.addItem(withTitle: "关于 Drift", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(action("轮换设置…", #selector(options), ","))
        app.addItem(action("系统墙纸设置…", #selector(openSettings)))
        app.addItem(.separator())
        app.addItem(withTitle: "隐藏 Drift", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "退出 Drift", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = append("文件")
        file.addItem(action("导入视频…", #selector(browse), "o"))
        file.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = append("编辑")
        for (title, selector, key) in [("撤销", "undo:", "z"), ("剪切", "cut:", "x"), ("拷贝", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        let win = append("窗口")
        win.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        win.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        win.addItem(action("显示 Drift", #selector(show)))
        NSApp.windowsMenu = win
        NSApp.mainMenu = menu
    }
}
