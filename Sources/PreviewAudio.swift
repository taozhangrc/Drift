import AVFoundation
import Foundation

/// The audio sidecar lives only in the local library. Neither the prepared HEVC
/// movie nor the original source is modified, including when repairing an import.
enum PreviewAudio {
    private struct AudioError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static func local(_ url: URL) throws -> AVURLAsset {
        guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw AudioError(L("audio.read"))
        }
        return AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            AVURLAssetPreferPreciseDurationAndTimingKey: true
        ])
    }

    private static func audioTrack(in asset: AVAsset) async throws -> AVAssetTrack? {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return nil }
        var fallback: AVAssetTrack?
        for track in tracks {
            try Task.checkCancellation()
            if try await track.load(.isDecodable) {
                if try await track.load(.isEnabled) { return track }
                if fallback == nil { fallback = track }
            }
        }
        guard let fallback else { throw AudioError(L("audio.decode")) }
        return fallback
    }

    private static func newTrack(_ type: AVMediaType, in composition: AVMutableComposition) throws -> AVMutableCompositionTrack {
        guard let track = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw AudioError(L("audio.track")) }
        return track
    }

    static func extract(from source: URL, to destination: URL) async throws -> Bool {
        try Task.checkCancellation()
        let fs = FileManager.default
        guard destination.isFileURL, destination.standardizedFileURL != source.standardizedFileURL,
              !fs.fileExists(atPath: destination.path) else { throw AudioError(L("audio.exists")) }
        let asset = try local(source)
        guard let audio = try await audioTrack(in: asset) else { return false }
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw AudioError(L("audio.original"))
        }
        let picture = try await video.load(.timeRange)
        let range = try await audio.load(.timeRange).intersection(picture)
        guard range.isValid, range.duration.seconds.isFinite, range.duration > .zero else { return false }

        // VideoImport makes the first video frame time zero. Anchor the audio to
        // that same origin, preserving leading silence and cutting audio preroll.
        let timeline = AVMutableComposition()
        let sound = try newTrack(.audio, in: timeline)
        try sound.insertTimeRange(range, of: audio, at: range.start - picture.start)
        guard let session = AVAssetExportSession(asset: timeline, presetName: AVAssetExportPresetAppleM4A) else {
            throw AudioError(L("audio.prepare"))
        }
        let folder = destination.deletingLastPathComponent().appendingPathComponent(".sound-" + UUID().uuidString)
        try fs.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fs.removeItem(at: folder) }
        let temporary = folder.appendingPathComponent("audio.m4a")
        try Task.checkCancellation()
        try await session.export(to: temporary, as: .m4a)
        try Task.checkCancellation()
        guard let result = try await audioTrack(in: local(temporary)),
              try await result.load(.timeRange).duration > .zero else { throw AudioError(L("audio.save")) }
        try Task.checkCancellation()
        try fs.moveItem(at: temporary, to: destination)
        return true
    }

    static func asset(movie: URL, sound: URL?) async throws -> AVAsset {
        try Task.checkCancellation()
        let film = try local(movie)
        guard let sound else { return film }
        let soundtrack = try local(sound)
        guard let video = try await film.loadTracks(withMediaType: .video).first,
              let audio = try await audioTrack(in: soundtrack) else {
            throw AudioError(L("audio.incomplete"))
        }
        let (picture, transform) = try await video.load(.timeRange, .preferredTransform)
        let window = CMTimeRange(start: .zero, duration: picture.duration)
        let range = try await audio.load(.timeRange).intersection(window)
        guard range.isValid, range.duration > .zero else { throw AudioError(L("audio.timing")) }
        try Task.checkCancellation()
        // One player and one timeline keep pause, seek, and replay synchronized.
        let timeline = AVMutableComposition()
        let visual = try newTrack(.video, in: timeline)
        visual.preferredTransform = transform
        try visual.insertTimeRange(picture, of: video, at: .zero)
        let track = try newTrack(.audio, in: timeline)
        try track.insertTimeRange(range, of: audio, at: range.start)
        return timeline
    }
}
