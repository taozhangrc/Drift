import AVFoundation
import Foundation

struct PreviewAudioTests {
    struct Failure: Error { let message: String }
    static func check(_ ok: Bool, _ message: String) throws {
        guard ok else { throw Failure(message: message) }
    }

    // Decode the mix to mono samples in memory; never create an audio output device.
    static func firstTone(_ asset: AVAsset) async throws -> Double {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        let provider = reader.outputProvider(for: output)
        try reader.start()
        defer { reader.cancelReading() }
        while let sample = try await provider.next() {
            guard let block = sample.withUnsafeSampleBuffer({ $0.dataBuffer }) else { continue }
            let count = CMBlockBufferGetDataLength(block)
            guard count > 0, count.isMultiple(of: 2) else { continue }
            var data = [Int16](repeating: 0, count: count / 2)
            let result = data.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: $0.baseAddress!)
            }
            try check(result == noErr, "Unable to read decoded samples")
            if let index = data.firstIndex(where: { abs(Int($0)) > 150 }) {
                return sample.presentationTimeStamp.seconds + Double(index) / 48000
            }
        }
        throw Failure(message: "No tone decoded")
    }

    static func expectRejection(_ reason: String, _ action: () async throws -> Void) async throws {
        do { try await action() }
        catch is MixError { return }
        throw Failure(message: "Unexpectedly accepted " + reason)
    }

    static func checkLibrary(in dir: URL) async throws {
        let fm = FileManager.default
        let source = dir.appendingPathComponent("delayed.mov")
        let silent = dir.appendingPathComponent("silent.mov")
        let bytes = try Data(contentsOf: source)
        let library = Library(root: dir.appendingPathComponent("Library", isDirectory: true))
        let item = try await library.prepare(source, existing: []) { _ in }
        let quiet = try await library.prepare(silent, existing: [item]) { _ in }
        try check(item.sourceHasAudio == true, "Missing audio flag")
        try check(quiet.sourceHasAudio == false && library.availableAudio(quiet) == nil, "Silent clip acquired audio")
        try check(!fm.fileExists(atPath: library.audio(quiet).path), "Silent sidecar created")
        let clip = library.video(item)
        let movieBytes = try Data(contentsOf: clip.movie)
        let coverBytes = try Data(contentsOf: clip.thumbnail)
        let film = AVURLAsset(url: clip.movie)
        try check(try await film.loadTracks(withMediaType: .audio).isEmpty, "System movie contains audio")
        try check(try await film.loadTracks(withMediaType: .video).count == 1, "System movie missing picture")
        let sound = library.audio(item)
        func checkPreview() async throws {
            try check(library.availableAudio(item) == sound, "Sidecar not discoverable")
            let asset = try await PreviewAudio.asset(movie: clip.movie, sound: library.availableAudio(item))
            try check(abs(try await firstTone(asset) - 0.5) < 0.035, "Imported preview lost audio timing")
        }
        try await checkPreview()
        var collection = CollectionFile()
        collection.items = [item, quiet]
        collection.rotation.pending = [quiet.id, item.id]
        try library.save(collection)
        try check(try library.load().items == collection.items, "Audio flags lost on disk")
        print("PASS · Library.prepare saves preview audio, system movie and silent input stay silent")

        // Recreate an old library on disk with no sourceHasAudio keys or sidecar.
        try fm.removeItem(at: sound)
        collection.items[0].sourceHasAudio = nil
        collection.items[1].sourceHasAudio = nil
        try library.save(collection)
        let old = try library.load()
        let legacy = old.items[0]
        try check(legacy.sourceHasAudio == nil && library.availableAudio(legacy) == nil, "Invalid legacy fixture")
        let renamed = dir.appendingPathComponent("moved-original.mov")
        try fm.copyItem(at: source, to: renamed)
        try await expectRejection("wrong original") {
            try await library.recoverAudio(dir.appendingPathComponent("aac.mov"), for: legacy)
        }
        try await expectRejection("duplicate without recovery enabled") {
            _ = try await library.prepare(renamed, existing: old.items) { _ in }
        }
        try check(!fm.fileExists(atPath: sound.path), "Rejected recovery left an audio file")
        let restored = try await library.prepare(renamed, existing: old.items, recoverMissing: true) { _ in }
        try check(restored == legacy, "Duplicate recovery changed the library entry")
        try await checkPreview()
        let saved = try Data(contentsOf: sound)
        try await expectRejection("second duplicate after recovery") {
            _ = try await library.prepare(source, existing: old.items, recoverMissing: true) { _ in }
        }
        try await expectRejection("overwriting saved audio") {
            try await library.recoverAudio(renamed, for: legacy)
        }
        try check(try Data(contentsOf: sound) == saved, "Existing sidecar changed")
        try fm.removeItem(at: sound)
        try await library.recoverAudio(renamed, for: legacy)
        try await checkPreview()
        print("PASS · wrong original rejected, renamed original restored by duplicate import and manual repair")

        try await expectRejection("repair from a silent original") {
            try await library.recoverAudio(silent, for: old.items[1])
        }
        try await expectRejection("silent duplicate") {
            _ = try await library.prepare(silent, existing: old.items, recoverMissing: true) { _ in }
        }
        try check(library.availableAudio(quiet) == nil, "Silent video gained a sidecar after recovery")
        let after = try library.load()
        try check(after.items == old.items && after.rotation == old.rotation, "Recovery changed library settings")
        let folders = try fm.contentsOfDirectory(atPath: library.videos.path)
        try check(Set(folders) == [item.id, quiet.id], "Unexpected extra video folders")
        try check(try Data(contentsOf: clip.movie) == movieBytes, "Recovery changed the wallpaper")
        try check(try Data(contentsOf: clip.thumbnail) == coverBytes, "Recovery changed the cover")
        try check(try Data(contentsOf: source) == bytes, "Library modified the original")
        print("PASS · no audio invented, originals, thumbnails, videos and rotation preserved")

        // Reject writes through a redirected recording directory.
        try fm.removeItem(at: sound)
        let folder = library.folder(item.id)
        let redirected = dir.appendingPathComponent("redirected", isDirectory: true)
        try fm.moveItem(at: folder, to: redirected)
        try fm.createSymbolicLink(at: folder, withDestinationURL: redirected)
        try await expectRejection("symlinked recording folder") {
            try await library.recoverAudio(source, for: legacy)
        }
        try check(!fm.fileExists(atPath: redirected.appendingPathComponent("audio.m4a").path), "Symlink followed")
        try fm.removeItem(at: folder)
        try fm.moveItem(at: redirected, to: folder)
        let alias = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent(dir.deletingLastPathComponent().lastPathComponent, isDirectory: true)
            .appendingPathComponent(dir.lastPathComponent, isDirectory: true)
            .appendingPathComponent("Library", isDirectory: true)
        try check(alias.resolvingSymlinksInPath().path == library.root.resolvingSymlinksInPath().path, "Fixture alias mismatch")
        try await Library(root: alias).recoverAudio(source, for: legacy)
        try await checkPreview()
        print("PASS · trusted temporary root alias works, redirected recording folder rejected")
    }

    static func run(in dir: URL) async throws {
        let silent = dir.appendingPathComponent("silent.mov")
        let sound = dir.appendingPathComponent("audio.m4a")
        let original = try Data(contentsOf: silent)
        let none = try await PreviewAudio.extract(from: silent, to: sound)
        try check(!none && !FileManager.default.fileExists(atPath: sound.path), "Silent clip produced a sidecar")
        let plain = try await PreviewAudio.asset(movie: silent, sound: nil)
        try check(try await plain.loadTracks(withMediaType: .audio).isEmpty, "Silent movie changed")
        print("PASS · silent video stays silent")

        for name in ["aac", "pcm", "delayed"] {
            let source = dir.appendingPathComponent(name + ".mov")
            let bytes = try Data(contentsOf: source)
            let embedded = try await PreviewAudio.asset(movie: source, sound: nil)
            let start = try await firstTone(embedded)
            try check(abs(start - (name == "delayed" ? 0.5 : 0)) < 0.035, "Bad test source")
            try check(try await PreviewAudio.extract(from: source, to: sound), "Audio not detected")
            let exported = AVURLAsset(url: sound)
            try check(try await exported.loadTracks(withMediaType: .video).isEmpty, "Sidecar contains video")
            let combined = try await PreviewAudio.asset(movie: silent, sound: sound)
            try check(try await combined.loadTracks(withMediaType: .audio).count == 1, "Expected one audio track")
            try check(try await combined.loadTracks(withMediaType: .video).count == 1, "Expected one video track")
            try check(abs(try await combined.load(.duration).seconds - 2) < 0.01, "Video duration changed")
            let previewStart = try await firstTone(combined)
            print("\(name) source=\(start), preview=\(previewStart)")
            try check(abs(previewStart - start) < 0.035, "Preview lost audio timing")
            let prior = try Data(contentsOf: sound)
            do {
                _ = try await PreviewAudio.extract(from: source, to: sound)
                throw Failure(message: "Overwrote an existing sidecar")
            } catch let e as Failure { throw e } catch {}
            try check(try Data(contentsOf: sound) == prior, "Sidecar modified")
            try check(try Data(contentsOf: source) == bytes, "Source modified")
            try FileManager.default.removeItem(at: sound)
        }
        let canceled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await PreviewAudio.extract(from: dir.appendingPathComponent("aac.mov"), to: sound)
        }
        do {
            _ = try await canceled.value
            throw Failure(message: "Cancellation ignored")
        } catch is CancellationError {}
        try check(!FileManager.default.fileExists(atPath: sound.path), "Canceled sidecar remained")
        try check(try Data(contentsOf: silent) == original, "Wallpaper bytes changed")
        let stale = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".sound-") }
        try check(stale.isEmpty, "Temporary folders left behind")
        print("PASS · AAC, PCM, late audio, source preservation, duplicate rejection and cancellation")
        try await checkLibrary(in: dir)
    }
}
