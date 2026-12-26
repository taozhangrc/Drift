import AppKit
import XPC
import os

/// The job is launched on demand. All event processing and disk access occur
/// on one queue, with only AppKit calls dispatched to the main thread.
@main
final class DriftLock: @unchecked Sendable {
    private let queue = DispatchQueue(label: "DriftLock", qos: .userInitiated)
    private let logger = Logger(subsystem: "io.github.taozhangrc.Drift", category: "LockPlayback")
    private let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/AerialMix")
    private lazy var wallpaper = WallpaperSwitch(backupDirectory: root.appendingPathComponent("Original"), forLockTransition: true)
    private var generation = 0

    private func update(locked: Bool, token: Int, attempt: Int = 0) {
        guard token == generation else { return }
        let current = { WallpaperSwitch.sessionLocked() == locked }
        do {
            if current() {
                let changed = try wallpaper.transitionForLock(locked, libraryRoot: root, applyImage: { url in
                    try DispatchQueue.main.sync {
                        guard current(), NSScreen.screens.count == 1, let screen = NSScreen.main else {
                            throw WallpaperSwitch.Failure.unsupported
                        }
                        try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [
                            .imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue, .allowClipping: true
                        ])
                    }
                }, stillCurrent: current)
                if changed {
                    if locked { logger.notice("Selected linked Aerial") }
                    else { logger.notice("Restored desktop image") }
                } else if locked {
                    logger.notice("No matching pair to switch")
                }
                return
            }
        } catch WallpaperSwitch.Failure.concurrentChange {
            // The wallpaper daemon may also be updating its last-use time.
        } catch WallpaperSwitch.Failure.reloadFailed {
            // Rapid unlock can arrive while the renderer is starting up.
        } catch {
            logger.error("Could not apply wallpaper transition")
            return
        }
        let delays = [0.04, 0.09, 0.18, 0.36]
        guard attempt < delays.count else { return }
        queue.asyncAfter(deadline: .now() + delays[attempt]) { [self] in
            update(locked: locked, token: token, attempt: attempt + 1)
        }
    }

    private func listen() {
        xpc_set_event_stream_handler("com.apple.notifyd.matching", queue) { [self] event in
            guard let name = xpc_dictionary_get_string(event, XPC_EVENT_KEY_NAME) else { return }
            let label = String(cString: name)
            guard label == "lock" || label == "unlock" else { return }
            generation += 1
            let token = generation
            update(locked: label == "lock", token: token)
            queue.asyncAfter(deadline: .now() + 1.2) { [self] in
                if token == generation { exit(0) }
            }
        }
        queue.asyncAfter(deadline: .now() + 4) { [self] in if generation == 0 { exit(0) } }
    }

    @MainActor static func main() {
        DriftLock().listen()
        RunLoop.main.run()
    }
}
