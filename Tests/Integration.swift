import AVFoundation
import Foundation
import ImageIO

/// All media, the linked selection, and both catalog entries are synthetic.
enum Integration {
    private static let fm = FileManager.default

    private static func check(_ condition: @autoclosure () throws -> Bool, _ description: String,
                              line: Int = #line) throws {
        if try !condition() { throw MixError("Line \(line) · \(description)") }
    }

    private static func mustReject<T>(_ description: String, _ action: () throws -> T) throws {
        do { _ = try action() } catch { return }
        throw MixError("Expected rejection · " + description)
    }

    private static func metadata(_ dir: URL) throws -> [String: [Int64]] {
        var snapshot: [String: [Int64]] = [:]
        for url in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            where url.pathExtension == "mov" {
            var s = stat()
            guard lstat(url.path, &s) == 0 else { throw MixError("Cannot inspect a local movie.") }
            snapshot[url.lastPathComponent] = [Int64(bitPattern: s.st_ino), s.st_size,
                                               Int64(s.st_mtimespec.tv_sec), Int64(s.st_mtimespec.tv_nsec)]
        }
        return snapshot
    }

    private static func makeTestClip(at url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360
        ])
        let attributes = CVPixelBufferCreationAttributes(pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA),
                                                         size: .init(width: 640, height: 360))
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: attributes)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        for i in 0..<24 {
            var buffer = try CVMutablePixelBuffer(attributes)
            buffer.accessUnsafeMutableRawPlaneBytes { planes in
                let color = UInt32(0xff_22_44_10) + UInt32(i) * 8
                _ = planes[0].bytes.initializeMemory(as: UInt32.self, repeating: color)
            }
            try await receiver.append(CVReadOnlyPixelBuffer(buffer), with: CMTime(value: Int64(i), timescale: 24))
        }
        receiver.finish()
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? MixError("Sample generation failed.") }
    }

    private static func checkPrepared(_ clip: Clip) async throws {
        let asset = AVURLAsset(url: clip.movie)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        try check(tracks.count == 1, "Missing video track")
        let (format, rate, duration) = try await tracks[0].load(.formatDescriptions, .nominalFrameRate, .timeRange)
        try check(format.first?.mediaSubType == .hevc, "Expected HEVC")
        try check(rate == 60 && abs(duration.duration.seconds - 1) < 0.02, "Timing changed")
        let audio = try await asset.loadTracks(withMediaType: .audio)
        try check(audio.isEmpty, "Unexpected audio")
        let bytes = try Data(contentsOf: clip.movie)
        for key in ["tscl", "tsas"] {
            try check(bytes.range(of: Data(key.utf8)) != nil, "Missing temporal group " + key)
        }
        guard let png = CGImageSourceCreateWithURL(clip.thumbnail as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(png, 0, nil) else { throw MixError("Unreadable preview") }
        try check(image.width == 960 && image.height == 540, "Unexpected preview size")
    }

    private static func lockTransitions(root: URL, library: Library, id: String, picture: String) throws {
        let index = root.appendingPathComponent("Store/Index.plist")
        let backup = library.backup.appendingPathComponent("WallpaperSwitch.plist")
        let split = try Data(contentsOf: index)
        let saved = try Data(contentsOf: backup)
        defer { try? split.write(to: index, options: .atomic) }
        let wall = WallpaperSwitch(backupDirectory: library.backup, root: root, reload: {})
        try check(try !wall.transitionForLock(true, libraryRoot: library.root, stillCurrent: { false }) &&
                  Data(contentsOf: index) == split, "Stale lock event changed the desktop")
        try check(try wall.transitionForLock(true, libraryRoot: library.root), "Lock did not link the Aerial")
        let linked = try Data(contentsOf: index)
        try check(try linked != split && wall.currentAssetID() == id && wall.currentDesktopImage() == nil &&
                  Data(contentsOf: backup) == saved, "Lock changed the selected video or original recovery point")
        try check(try !wall.transitionForLock(true, libraryRoot: library.root) &&
                  Data(contentsOf: index) == linked, "Repeated lock was not idempotent")
        try check(try !wall.transitionForLock(false, libraryRoot: library.root, stillCurrent: { false }) &&
                  Data(contentsOf: index) == linked, "Stale unlock event changed the Aerial")

        let relaunched = WallpaperSwitch(backupDirectory: library.backup, root: root, reload: {})
        try check(try relaunched.transitionForLock(false, libraryRoot: library.root), "Cold unlock failed")
        try check(try relaunched.currentAssetID() == id && relaunched.currentDesktopImage()?.lastPathComponent == picture &&
                  Data(contentsOf: index) == split && Data(contentsOf: backup) == saved, "Unlock lost the original pair")
        try check(try !relaunched.transitionForLock(false, libraryRoot: library.root) &&
                  Data(contentsOf: index) == split, "Repeated unlock was not idempotent")
        let failing = WallpaperSwitch(backupDirectory: library.backup, root: root) {
            throw WallpaperSwitch.Failure.reloadFailed
        }
        try mustReject("Failed renderer refresh on lock") {
            try failing.transitionForLock(true, libraryRoot: library.root)
        }
        try check(try !wall.hasPendingUnlock && Data(contentsOf: index) == split,
                  "Failed lock left an unfinished switch")
        try check(try wall.transitionForLock(true, libraryRoot: library.root), "Fallback fixture lock failed")
        try mustReject("Failed renderer refresh on unlock") {
            try failing.transitionForLock(false, libraryRoot: library.root)
        }
        try check(try wall.hasPendingUnlock && wall.currentDesktopImage() == nil && wall.currentAssetID() == id,
                  "Failed unlock lost the ability to retry")
        var attempted = false
        let recovered = try relaunched.transitionForLock(false, libraryRoot: library.root, applyImage: { _ in
            attempted = true
            throw WallpaperSwitch.Failure.unsupported
        })
        try check(try attempted && recovered && !wall.hasPendingUnlock && Data(contentsOf: index) == split &&
                  Data(contentsOf: backup) == saved, "Failed native image call did not restore the previous desktop")
        print("PASS · failed lock rollback, failed unlock retry and native image fallback")

        try check(try relaunched.transitionForLock(true, libraryRoot: library.root), "Second lock failed")
        let manual = try WallpaperRegression.fixture()
        try manual.write(to: index, options: .atomic)
        try check(try !relaunched.transitionForLock(false, libraryRoot: library.root) &&
                  Data(contentsOf: index) == manual && Data(contentsOf: backup) == saved,
                  "Unlock overwrote an independent wallpaper change or the original backup")
        print("PASS · simulated lock, cold unlock, stale events, idempotence and manual override")

        // NSWorkspace may record the desktop picture only inside the current Space.
        // Reproduce that layout without invoking NSWorkspace or a real wallpaper service.
        typealias Object = WallpaperRegression.Object
        var baseline = try WallpaperRegression.decode(split)
        guard let pair = baseline["AllSpacesAndDisplays"] as? Object, let idle = pair["Idle"] as? Object,
              let other = try library.load().desktop?.images.values.first(where: { $0 != picture }),
              let otherURL = DesktopImageStore(root: library.root).url(other) else {
            throw MixError("Missing independent desktop fixtures")
        }
        baseline["Spaces"] = Object()
        baseline["Displays"] = Object()
        let cleanSplit = try WallpaperRegression.encode(baseline)
        try cleanSplit.write(to: index, options: .atomic)
        try check(try Data(contentsOf: index) == cleanSplit && wall.canPlayOnLock(libraryRoot: library.root) &&
                  wall.transitionForLock(true, libraryRoot: library.root), "Initial workspace lock failed")
        let displayID = UUID().uuidString
        let linkedBase = try WallpaperRegression.decode(Data(contentsOf: index))
        func workspaceLayout(_ display: Object, extraSpace: Bool = false) throws -> Data {
            var layout = linkedBase
            layout["AllSpacesAndDisplays"] = ["Type": "idle", "Idle": idle] as Object
            let space: Object = ["Default": pair, "Displays": [displayID: display]]
            var spaces = ["": space]
            if extraSpace { spaces[UUID().uuidString] = space }
            layout["Spaces"] = spaces
            layout["Displays"] = Object()
            return try WallpaperRegression.encode(layout)
        }
        var calls = 0
        for cycle in 1...2 {
            let locked = try WallpaperRegression.decode(Data(contentsOf: index))
            for group in ["AllSpacesAndDisplays", "SystemDefault"] {
                try check((locked[group] as? Object)?["Type"] as? String == "linked", "Aerial was not linked")
            }
            try check(["Spaces", "Displays"].allSatisfy { (locked[$0] as? Object ?? [:]).isEmpty },
                      "Lock left stale per-space settings")
            let expected = try workspaceLayout(pair)
            let changed = try relaunched.transitionForLock(false, libraryRoot: library.root, applyImage: { url in
                try check(url.lastPathComponent == picture, "Wrong picture sent to NSWorkspace")
                calls += 1
                try expected.write(to: index, options: .atomic)
            })
            try check(try changed && calls == cycle && wall.currentAssetID() == id &&
                      wall.currentDesktopImage()?.lastPathComponent == picture &&
                      wall.canPlayOnLock(libraryRoot: library.root), "Per-space desktop was not recognized")
            if cycle == 1 {
                var mirrored = try WallpaperRegression.decode(expected)
                mirrored["SystemDefault"] = pair
                mirrored["Displays"] = [displayID: pair]
                try WallpaperRegression.encode(mirrored).write(to: index, options: .atomic)
                try check(try wall.canPlayOnLock(libraryRoot: library.root) &&
                          wall.transitionForLock(true, libraryRoot: library.root), "Mirrored display relock failed")
            }
        }
        var mismatch = pair
        let config = try WallpaperRegression.encode(["type": "imageFile", "url": ["relative": otherURL.absoluteString]])
        let choice: Object = ["Provider": "com.apple.wallpaper.choice.image", "Configuration": config, "Files": [String]()]
        mismatch["Desktop"] = ["Content": ["Choices": [choice]]]
        var externalDisplay = try WallpaperRegression.decode(workspaceLayout(pair))
        externalDisplay["SystemDefault"] = pair
        externalDisplay["Displays"] = [displayID: mismatch]
        for edited in [try workspaceLayout(pair, extraSpace: true), try workspaceLayout(mismatch),
                       try WallpaperRegression.encode(externalDisplay)] {
            try edited.write(to: index, options: .atomic)
            try check(try !wall.canPlayOnLock(libraryRoot: library.root) &&
                      !wall.transitionForLock(true, libraryRoot: library.root) && Data(contentsOf: index) == edited,
                      "Lock overwrote an extra Space or a different display picture")
        }
        try check(try Data(contentsOf: backup) == saved, "Per-space lock rewrote the original backup")
        print("PASS · simulated NSWorkspace unlock, per-space relock and external layout protection")
    }

    private static func desktopChanges(_ initial: CollectionFile, engine: Engine, root: URL,
                                       clip: Clip, apple: [String]) async throws -> CollectionFile {
        let library = engine.library
        let wall = engine.wallpaper
        let index = root.appendingPathComponent("Store/Index.plist")
        let images = DesktopImageStore(root: library.root)
        let first = try await images.copy(from: clip.thumbnail)
        let second = try await images.copy(from: clip.thumbnail)
        let fixed = try await images.copy(from: clip.thumbnail)
        let linked = try Data(contentsOf: index)
        var plan = DesktopPlan()
        plan.assign(first, to: apple[1])
        var file = try engine.setDesktop(initial, plan: plan, currentID: clip.id)
        try check(try Data(contentsOf: index) == linked, "Inactive video edit changed the wallpaper")
        plan.assign(second, to: clip.id)
        try mustReject("Stale active video") { try engine.setDesktop(file, plan: plan, currentID: apple[0]) }
        try check(try library.load().desktop == file.desktop, "Stale edit changed the plan")
        file = try engine.setDesktop(file, plan: plan, currentID: clip.id)
        let split = try Data(contentsOf: index)
        try check(split != linked, "Desktop not split from the Aerial")
        let restarted = WallpaperSwitch(backupDirectory: library.backup, root: root, reload: {})
        let reopened = Engine(library: Library(root: library.root), catalog: engine.catalog, wallpaper: restarted)
        file = try reopened.library.load()
        try check(file.desktop == plan, "Desktop plan did not survive restart")
        try check(try restarted.currentAssetID() == clip.id && restarted.currentDesktopImage()?.lastPathComponent == second,
                  "Native settings did not survive restart")
        func canPlay() -> Bool { restarted.canPlayOnLock(libraryRoot: library.root) }
        try check(canPlay(), "Matching per-video desktop blocked lock playback after restart")
        do {
            // Switching modes updates native timestamps. Preserve this fixture byte-for-byte.
            let saved = try [index, library.backup.appendingPathComponent("WallpaperSwitch.plist"),
                             library.root.appendingPathComponent("Library.json")].map { ($0, try Data(contentsOf: $0)) }
            defer { for (url, bytes) in saved { try? bytes.write(to: url, options: .atomic) } }
            var smooth = try engine.setSmoothDesktop(file, enabled: true, currentID: clip.id)
            let native = try Data(contentsOf: index)
            try check(try smooth.smoothDesktop == true && library.load().smoothDesktop == true &&
                      wall.managedLinkedID() == clip.id && wall.currentDesktopImage() == nil && !canPlay(),
                      "Smooth desktop did not retain a linked Aerial")
            var edited = plan
            edited.assign(second, to: nil) // Keep the original image while changing the per-video picture.
            edited.assign(first, to: clip.id)
            var shared = edited
            shared.mode = .fixed
            for variant in [edited, shared, plan] {
                smooth = try engine.setDesktop(smooth, plan: variant, currentID: clip.id)
                try check(try library.load().desktop == variant && Data(contentsOf: index) == native,
                          "Smooth picture edit rewrote the linked wallpaper")
            }
            for id in [apple[1], clip.id] {
                smooth = try engine.choose(smooth, id: id, forRotation: false, explicit: true)
                try check(try wall.managedLinkedID() == id && wall.currentDesktopImage() == nil && !canPlay(),
                          "Smooth selection lost the native link")
            }
            let restored = try engine.setSmoothDesktop(smooth, enabled: false, currentID: clip.id)
            try check(try restored.smoothDesktop != true && restored.rotation == file.rotation &&
                      wall.currentAssetID() == clip.id && wall.currentDesktopImage()?.lastPathComponent == second &&
                      canPlay(), "Leaving smooth mode lost the original desktop, video or schedule")
            print("PASS · smooth picture edits, linked selection and native split restoration")
        }
        try lockTransitions(root: root, library: library, id: clip.id, picture: second)
        guard let picture = images.url(second), let other = images.url(first) else { throw MixError("Missing pictures") }
        for resource in [picture, root.appendingPathComponent("aerials/videos/\(clip.id).mov"),
                         library.backup.appendingPathComponent("WallpaperSwitch.plist")] {
            let parked = resource.appendingPathExtension("paused")
            try fm.moveItem(at: resource, to: parked)
            let allowed = canPlay()
            try fm.moveItem(at: parked, to: resource)
            try check(!allowed, "Lock playback allowed without " + resource.lastPathComponent)
        }
        var alternate = file
        alternate.desktop?.mode = .system
        try library.save(alternate)
        try check(!canPlay(), "Disabled picture plan allowed lock playback")
        alternate.desktop?.assign(first, to: clip.id)
        alternate.desktop?.assign(second, to: apple[1])
        try library.save(alternate)
        try check(!canPlay(), "Picture differs from saved plan")
        let external = WallpaperSwitch(backupDirectory: root.appendingPathComponent("External"), root: root, reload: {})
        try external.select(assetID: clip.id, desktopImage: other)
        try check(!canPlay(), "Manual image change bypassed the saved recovery record")
        try external.select(assetID: apple[1], desktopImage: picture)
        try check(!canPlay(), "Manual idle video change bypassed the saved recovery record")
        try library.save(file)
        try external.select(assetID: clip.id, desktopImage: clip.thumbnail)
        try check(!external.canPlayOnLock(libraryRoot: library.root), "Picture outside the image store accepted")
        try external.restore()
        try check(canPlay(), "Restoring fixture resources did not re-enable playback")
        file = try reopened.setDesktop(file, plan: plan, currentID: clip.id)
        try check(try Data(contentsOf: index) == split, "Unchanged picture was reapplied")

        var missing = plan
        missing.assign(UUID().uuidString + ".png", to: clip.id)
        try mustReject("Unavailable active picture") { try engine.setDesktop(file, plan: missing, currentID: clip.id) }
        var broken = file
        broken.desktop = missing
        try mustReject("Selecting a missing picture") {
            try engine.choose(broken, id: clip.id, forRotation: false, explicit: true)
        }
        try check(try Data(contentsOf: index) == split && library.load().desktop == plan, "Failed edit changed state")

        file = try reopened.choose(file, id: apple[1], forRotation: false, explicit: true)
        try check(try wall.currentDesktopImage()?.lastPathComponent == first, "Wrong per-video picture")
        file = try reopened.choose(file, id: apple[0], forRotation: false, explicit: true)
        try check(try wall.currentDesktopImage() == nil && wall.currentAssetID() == apple[0],
                  "A video without a picture must relink the desktop")
        try check(!canPlay(), "Linked Aerial unexpectedly allowed lock playback")
        try check(try !wall.transitionForLock(true, libraryRoot: library.root), "An unpaired Aerial was relinked")
        reopened.discardIfUnused(second)
        try check(images.url(second) != nil, "Lost another video's saved picture")
        plan.assign(fixed, to: nil)
        file = try engine.setDesktop(file, plan: plan, currentID: apple[0])
        try check(canPlay(), "Matching fixed desktop blocked lock playback for an Apple Aerial")
        file = try reopened.choose(file, id: clip.id, forRotation: false, explicit: true)
        try check(try wall.currentDesktopImage()?.lastPathComponent == fixed, "Fixed image did not follow selection")
        plan.mode = .system
        file = try engine.setDesktop(file, plan: plan, currentID: clip.id)
        try check(try wall.currentDesktopImage() == nil && images.url(fixed) != nil, "Disable lost the saved image")
        plan.mode = .perVideo
        file = try engine.setDesktop(file, plan: plan, currentID: clip.id)
        try check(try wall.currentDesktopImage()?.lastPathComponent == second, "Re-enabling per-video failed")
        plan.assign(nil, to: clip.id)
        file = try engine.setDesktop(file, plan: plan, currentID: clip.id)
        try check(try wall.currentDesktopImage() == nil && images.url(second) == nil, "Reset retained active image")
        plan.assign(nil, to: nil)
        file = try engine.setDesktop(file, plan: plan, currentID: clip.id)
        try check(images.url(fixed) == nil && images.url(first) != nil, "Removed incorrect file")
        print("PASS · persistent native desktop, inactive edits, picture modes, missing images and reset")
        return file
    }

    private static func imageProtection(_ temp: URL, clip: Clip, apple: String) async throws {
        let library = Library(root: temp.appendingPathComponent("Pictures"))
        let images = DesktopImageStore(root: library.root)
        let name = try await images.copy(from: clip.thumbnail)
        guard let image = images.url(name) else { throw MixError("Missing fixture picture") }
        let root = temp.appendingPathComponent("Protected")
        let index = root.appendingPathComponent("Store/Index.plist")
        try fm.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
        let linked = try WallpaperRegression.fixture()
        try linked.write(to: index)
        let seed = WallpaperSwitch(backupDirectory: root.appendingPathComponent("Seed"), root: root, reload: {})
        try seed.select(assetID: apple, desktopImage: image)
        let split = try Data(contentsOf: index)
        let wall = WallpaperSwitch(backupDirectory: library.backup, root: root, reload: {})
        let engine = Engine(library: library, catalog: AerialCatalog(root: root), wallpaper: wall)
        try wall.select(assetID: apple)
        try check(try wall.currentDesktopImage() == nil, "Expected a linked Aerial")
        engine.discardIfUnused(name)
        try check(images.url(name) != nil, "Deleted an image referenced by the original backup")
        try wall.restore()
        engine.discardIfUnused(name)
        try check(images.url(name) != nil, "Deleted an image referenced by the desktop")

        var external = try WallpaperRegression.decode(linked)
        guard let group = try WallpaperRegression.decode(split)["AllSpacesAndDisplays"] as? [String: Any] else {
            throw MixError("Missing split desktop group")
        }
        external["Displays"] = ["another-display": group]
        try WallpaperRegression.encode(external).write(to: index, options: .atomic)
        // An orphaned recording has no media directory. This tests removal without
        // using the system Trash or touching any real library.
        let orphan = Recording(id: UUID().uuidString, title: "Unused", fingerprint: "", added: Date())
        var old = CollectionFile()
        old.items = [orphan]
        var plan = DesktopPlan()
        plan.assign(name, to: orphan.id)
        old.desktop = plan
        try library.save(old)
        let removed = try engine.remove(old, id: orphan.id)
        try check(removed.desktop?.names.isEmpty == true && images.url(name) != nil,
                  "Recording removal lost an image shown on another display")
        try linked.write(to: index, options: .atomic)
        engine.discardIfUnused(name)
        try check(images.url(name) == nil, "Unreferenced image survived cleanup")
        print("PASS · original backup, current desktop and independent display protect images")

        // A nonempty directory at the JSON destination simulates a failed library
        // commit even when the test process has elevated filesystem permissions.
        let blocked = Library(root: temp.appendingPathComponent("Blocked"))
        try fm.createDirectory(at: blocked.root.appendingPathComponent("Library.json/guard"),
                               withIntermediateDirectories: true)
        var refreshes = 0
        let testWall = WallpaperSwitch(backupDirectory: blocked.backup, root: root, reload: { refreshes += 1 })
        let failing = Engine(library: blocked, catalog: AerialCatalog(root: root), wallpaper: testWall)
        let blockedImages = DesktopImageStore(root: blocked.root)
        let candidate = try await blockedImages.copy(from: clip.thumbnail)
        var pending = DesktopPlan()
        pending.assign(candidate, to: nil)
        try mustReject("Library write while changing the current picture") {
            try failing.setDesktop(CollectionFile(), plan: pending, currentID: "shuffle-all-aerials")
        }
        try check(try refreshes >= 2 && !testWall.hasBackup && Data(contentsOf: index) == linked,
                  "Failed picture commit did not roll back the native shuffle")
        let previous = refreshes
        try mustReject("Library write during video selection") {
            try failing.choose(CollectionFile(), id: apple, forRotation: false, explicit: true)
        }
        try check(try refreshes >= previous + 2 && !testWall.hasBackup && Data(contentsOf: index) == linked,
                  "Failed video commit did not roll back the native shuffle")
        failing.discardIfUnused(candidate)
        try check(blockedImages.url(candidate) != nil, "Unreadable library allowed unsafe deletion")
        print("PASS · failed picture and video commits roll back native shuffle and backup")
    }

    static func run(in temp: URL) async throws {
        let root = temp.appendingPathComponent("Wallpaper")
        let fixtureIndex = root.appendingPathComponent("Store/Index.plist")
        let fixtureManifest = root.appendingPathComponent("aerials/manifest/entries.json")
        let movies = root.appendingPathComponent("aerials/videos")
        for dir in ["Store", "aerials/manifest", "aerials/videos", "aerials/thumbnails"] {
            try fm.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        let originalIndex = try WallpaperRegression.fixture()
        try originalIndex.write(to: fixtureIndex)
        let ids = [UUID().uuidString, UUID().uuidString]
        let assets = ids.map { ["id": $0, "url-4K-SDR-240FPS": "https://sylvan.apple.com/\($0).mov"] }
        let manifest: [String: Any] = ["version": 1, "categories": [], "assets": assets]
        let fixtureBase = try JSONSerialization.data(withJSONObject: manifest)
        try fixtureBase.write(to: fixtureManifest)

        let input = temp.appendingPathComponent("测试短片.mp4")
        try await makeTestClip(at: input)
        let inputBytes = try Data(contentsOf: input)
        for id in ids {
            try inputBytes.write(to: movies.appendingPathComponent(id + ".mov"), options: .withoutOverwriting)
        }
        let originalFixtureMovies = try metadata(movies)
        let library = Library(root: temp.appendingPathComponent("Library"))
        let catalog = AerialCatalog(root: root)
        try check(try !catalog.sync([]), "Empty library changed the fixture")
        var refreshCount = 0
        let wallpaper = WallpaperSwitch(backupDirectory: library.backup, root: root,
                                        reload: { refreshCount += 1 })
        let engine = Engine(library: library, catalog: catalog, wallpaper: wallpaper)
        let apple = try catalog.downloaded().map(\.id)
        try check(apple == ids, "Synthetic Aerial IDs missing")
        try check(try wallpaper.currentAssetID() == "shuffle-all-aerials", "Linked Aerial choice missing")
        var plan = DesktopPlan()
        plan.assign("first.png", to: apple[0])
        try check(plan.image(for: apple[0]) == "first.png" && plan.image(for: apple[1]) == nil, "Wrong per-video image")
        plan.assign("universal.png", to: nil)
        try check(plan.image(for: apple[0]) == "universal.png" && plan.image(for: apple[1]) == "universal.png", "Fixed image failed")
        try check(plan.image(for: nil) == nil, "Non-Aerial desktop covered")
        plan.mode = .perVideo
        try check(plan.image(for: apple[0]) == "first.png", "Switching mode lost per-video image")
        plan.assign(nil, to: apple[0])
        try check(plan.mode == .system && plan.fixed == "universal.png", "Reset removed the other mode")
        plan.mode = .fixed
        plan.assign(nil, to: nil)
        try check(plan.mode == .system && plan.names.isEmpty, "Reset failed")
        print("PASS · per-video, fixed, mode switching, native reset and manual change")
        let recording = try await library.prepare(input, existing: [], progress: { _ in })
        let clip = library.video(recording)
        try check(clip.title == input.deletingPathExtension().lastPathComponent, "Custom title changed during import")
        try await checkPrepared(clip)
        var file = CollectionFile()
        file.items = [recording]
        try library.save(file)
        var duplicateRejected = false
        do { _ = try await library.prepare(input, existing: [recording], progress: { _ in }) }
        catch let error as MixError { duplicateRejected = error.message == L("library.duplicate") }
        try check(duplicateRejected, "Duplicate imported")
        try check(try fm.contentsOfDirectory(atPath: library.videos.path).count == 1, "Duplicate files written")
        print("PASS · synthetic H.264 import, HEVC temporal groups, preview, duplicate protection")

        file = try engine.publish(file)
        let published = try Data(contentsOf: fixtureManifest)
        try check(published.range(of: Data(recording.id.utf8)) != nil, "ID missing from manifest")
        try check(try catalog.downloaded().map(\.id).sorted() == apple.sorted(), "Apple library changed")
        try check(try Data(contentsOf: fixtureIndex) == originalIndex, "Import changed wallpaper")
        let installed = movies.appendingPathComponent(recording.id + ".mov")
        try check(try Data(contentsOf: installed) == Data(contentsOf: clip.movie), "Published movie differs")
        try check(try library.load().published, "Publication not persisted")
        file = try engine.choose(file, id: clip.id, forRotation: false, explicit: true)
        try check(try wallpaper.currentAssetID() == clip.id && !file.rotation.enabled, "Single selection failed")
        try mustReject("Remove active video") { try engine.remove(file, id: clip.id) }
        try mustReject("Remove Apple video") { try engine.remove(file, id: apple[0]) }
        print("PASS · publish, choose single, protect active and Apple clips")

        try await imageProtection(temp, clip: clip, apple: apple[0])
        file = try await desktopChanges(file, engine: engine, root: root, clip: clip, apple: apple)
        let imageStore = DesktopImageStore(root: library.root)
        let userImage = try await imageStore.copy(from: clip.thumbnail)
        var active = file.desktop ?? DesktopPlan()
        active.assign(userImage, to: clip.id)
        file = try engine.setDesktop(file, plan: active, currentID: clip.id)
        var one = Rotation()
        one.excluded = Set(apple)
        try mustReject("Rotation with one eligible item") {
            try one.draw(apple: apple, personal: [clip.id], current: clip.id)
        }
        file.rotation.excluded = Set(apple.dropFirst())
        file.rotation.minutes = 720
        for i in 0..<4 {
            let previous = try wallpaper.currentAssetID()
            let id = try file.rotation.draw(apple: apple, personal: [clip.id], current: previous)
            let now = Date(timeIntervalSince1970: 1_800_000_000 + 43_200 * Double(i))
            file = try engine.choose(file, id: id, forRotation: true, explicit: i == 0, at: now)
            try check(id == (i.isMultiple(of: 2) ? apple[0] : clip.id), "Unexpected source or excluded clip")
            try check(try wallpaper.currentAssetID() == id, "Wallpaper selection not applied")
            try check(try wallpaper.currentDesktopImage()?.lastPathComponent == (id == clip.id ? userImage : nil),
                      "Scheduled selection did not apply the correct desktop picture")
            try check(try library.load().rotation.due == now.addingTimeInterval(43_200), "12-hour timing failed")
        }
        // Simulate an independent change in System Settings, then a scheduled tick.
        let applied = try Data(contentsOf: fixtureIndex)
        try originalIndex.write(to: fixtureIndex, options: .atomic)
        try mustReject("Overwriting manual selection") {
            try engine.choose(file, id: apple[0], forRotation: true, explicit: false)
        }
        try check(try Data(contentsOf: fixtureIndex) == originalIndex, "Manual selection overwritten")
        try applied.write(to: fixtureIndex, options: .atomic)
        print("PASS · alternating groups, exclusions, 12-hour persistence, manual override")

        active.assign(userImage, to: nil)
        file = try engine.setDesktop(file, plan: active, currentID: clip.id)
        try check(try library.load().desktop == active, "Desktop plan persistence")
        let failingWallpaper = WallpaperSwitch(backupDirectory: library.backup, root: root) {
            throw WallpaperSwitch.Failure.reloadFailed
        }
        let brokenRestore = Engine(library: library, catalog: catalog, wallpaper: failingWallpaper)
        let beforeRestore = try Data(contentsOf: fixtureIndex)
        try mustReject("Restore with unavailable wallpaper service") { try brokenRestore.restore(file) }
        try check(try wallpaper.hasBackup && Data(contentsOf: fixtureIndex) == beforeRestore &&
                  library.load().desktop == active && library.load().published && fm.fileExists(atPath: installed.path),
                  "Failed restore lost the live pair or the recovery point")
        print("PASS · failed restore preserves desktop, Aerial, catalog and recovery point for retry")
        file = try engine.restore(file)
        try check(file.desktop?.mode == .system && imageStore.url(userImage) != nil, "Restore should disable but keep image")
        try check(!file.published && !file.rotation.enabled && !wallpaper.hasBackup, "Restore state incorrect")
        try check(try Data(contentsOf: fixtureIndex) == originalIndex, "Index not restored byte-for-byte")
        try check(try Data(contentsOf: fixtureManifest) == fixtureBase, "Manifest not restored byte-for-byte")
        try check(try metadata(movies) == originalFixtureMovies, "Apple fixture files changed")
        try check(try Data(contentsOf: input) == inputBytes && fm.fileExists(atPath: clip.movie.path), "Original lost")
        try check(refreshCount > 0, "Mock wallpaper refresh was never called")
        for id in ids {
            try check(try Data(contentsOf: movies.appendingPathComponent(id + ".mov")) == inputBytes,
                      "Aerial fixture contents changed")
        }
        print("PASS · exact rollback and preservation of synthetic Aerial files")
    }
}
