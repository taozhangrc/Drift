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

        let imageStore = DesktopImageStore(root: library.root)
        let userImage = try await imageStore.copy(from: clip.thumbnail)
        var active = DesktopPlan()
        active.assign(userImage, to: nil)
        file.desktop = active
        try library.save(file)
        try check(try library.load().desktop == active, "Desktop plan persistence")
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
