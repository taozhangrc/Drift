import AppKit
import IOKit.ps
import IOKit.pwr_mgt
import os

/// Only macOS plays video. This agent owns the desktop photo and never edits
/// the wallpaper store or reloads the wallpaper service.
@main @MainActor
final class DriftDesktop: NSObject, NSApplicationDelegate {
    private struct Settings: Decodable {
        let desktop: DesktopPlan?
        let smoothDesktop: Bool?
        let lockDisplayMinutes: Int?
    }

    private let logger = Logger(subsystem: "io.github.taozhangrc.Drift", category: "Desktop")
    private let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/AerialMix")
    private lazy var wallpaper = WallpaperSwitch(backupDirectory: root.appendingPathComponent("Original"))
    private let backdrop = DesktopBackdrop()
    private var watches: [DispatchSourceFileSystemObject] = []
    private var refreshTask: Task<Void, Never>?
    private var locked = false
    private var saver = false
    private var awake = true
    private var active = true
    private var displayAssertion: IOPMAssertionID?
    private var powerMonitor: CFRunLoopSource?
    private var suspended: Bool { locked || saver || !awake || !active }

    static func main() {
        let app = NSApplication.shared
        let delegate = DriftDesktop()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    private static func sessionLocked() -> Bool? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session["kCGSSessionOnConsoleKey"] as? Bool == true,
              (session["kCGSSessionUserIDKey"] as? NSNumber)?.uint32Value == getuid() else { return nil }
        return session["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        let state = Self.sessionLocked()
        locked = state == true
        active = state != nil
        let dc = DistributedNotificationCenter.default()
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked",
                     "com.apple.screensaver.didstart", "com.apple.screensaver.didstop"] {
            dc.addObserver(self, selector: #selector(session(_:)), name: Notification.Name(name),
                           object: nil, suspensionBehavior: .deliverImmediately)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(self, selector: #selector(session(_:)), name: name, object: nil)
        }
        // Directory-level watches survive atomic replacement of both files.
        watch(root)
        watch(AerialCatalog.defaultRoot.appendingPathComponent("Store"))
        updatePhoto()
    }

    private func watch(_ directory: URL) {
        let fd = open(directory.path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in
            guard let self, !self.suspended, self.refreshTask == nil else { return }
            self.scheduleRefresh(milliseconds: 120)
        }
        watches.append(source)
        source.resume()
    }

    private func scheduleRefresh(milliseconds delay: Int) {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            self?.refreshTask = nil
            self?.updatePhoto()
        }
    }

    private func settings() -> Settings? {
        guard let bytes = try? Data(contentsOf: root.appendingPathComponent("Library.json")),
              let settings = try? JSONDecoder().decode(Settings.self, from: bytes),
              settings.smoothDesktop == true else { return nil }
        return settings
    }

    private func updatePhoto() {
        guard !suspended, Self.sessionLocked() == false,
              let plan = settings()?.desktop, let id = try? wallpaper.managedLinkedID(),
              let name = plan.image(for: id), let url = DesktopImageStore(root: root).url(name)
        else { backdrop.clear(); return }
        backdrop.present(url)
    }

    @objc private func session(_ note: Notification) {
        let wasSuspended = suspended
        switch note.name {
        case Notification.Name("com.apple.screenIsLocked"):
            guard !locked else { return }
            locked = true
            logger.notice("Locked, hiding the desktop photo")
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                self?.beginDisplayHold()
            }
        case Notification.Name("com.apple.screenIsUnlocked"):
            locked = false
            logger.notice("Unlocked, releasing display hold")
        case Notification.Name("com.apple.screensaver.didstart"): saver = true
        case Notification.Name("com.apple.screensaver.didstop"): saver = false
        case NSWorkspace.screensDidSleepNotification: awake = false
        case NSWorkspace.screensDidWakeNotification: awake = true
        case NSWorkspace.sessionDidResignActiveNotification: active = false
        case NSWorkspace.sessionDidBecomeActiveNotification:
            active = true
            locked = Self.sessionLocked() == true
        default: return
        }
        if !locked || !awake || !active { endDisplayHold() }
        if suspended {
            refreshTask?.cancel()
            refreshTask = nil
            backdrop.conceal()
        } else if wasSuspended {
            // Wait for the Aerial to slow down before showing the saved photo.
            scheduleRefresh(milliseconds: 650)
        }
    }

    private func beginDisplayHold() {
        guard locked && awake && active, Self.sessionLocked() == true,
              displayAssertion == nil, let settings = settings() else { return }
        let hold = LockDisplayTime(minutes: settings.lockDisplayMinutes)
        guard let timeout = hold.timeout, (try? wallpaper.managedLinkedID()) != nil else { return }
        if hold == .acPower {
            guard DriftDesktop.onACPower else { return }
            let context = Unmanaged.passUnretained(self).toOpaque()
            guard let source = IOPSNotificationCreateRunLoopSource({ context in
                guard let context else { return }
                let owner = Unmanaged<DriftDesktop>.fromOpaque(context).takeUnretainedValue()
                DispatchQueue.main.async { if !DriftDesktop.onACPower { owner.endDisplayHold() } }
            }, context)?.takeRetainedValue() else { return }
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            powerMonitor = source
        }
        var id = IOPMAssertionID()
        let result = IOPMAssertionCreateWithDescription(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            "Drift – Lock Screen video" as CFString, nil, nil, nil,
            timeout, kIOPMAssertionTimeoutActionTurnOff as CFString, &id)
        guard result == kIOReturnSuccess else { endDisplayHold(); return }
        displayAssertion = id
        logger.notice("Display hold requested for lock playback")
    }

    private static var onACPower: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return source as String == kIOPSACPowerValue
    }

    private func endDisplayHold() {
        if let id = displayAssertion { IOPMAssertionRelease(id); displayAssertion = nil }
        if let source = powerMonitor { CFRunLoopSourceInvalidate(source); powerMonitor = nil }
    }

    func applicationWillTerminate(_ notification: Notification) { endDisplayHold() }
}
