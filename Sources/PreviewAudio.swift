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
            throw AudioError("无法读取本地媒体文件。")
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
        guard let fallback else { throw AudioError("此视频的音轨无法在这台 Mac 上解码。") }
        return fallback
    }

    private static func newTrack(_ type: AVMediaType, in composition: AVMutableComposition) throws -> AVMutableCompositionTrack {
        guard let track = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw AudioError("无法为预览创建媒体轨道。") }
        return track
    }

    static func extract(from source: URL, to destination: URL) async throws -> Bool {
        try Task.checkCancellation()
        let fs = FileManager.default
        guard destination.isFileURL, destination.standardizedFileURL != source.standardizedFileURL,
              !fs.fileExists(atPath: destination.path) else { throw AudioError("目标音轨已存在，未覆盖原文件。") }
        let asset = try local(source)
        guard let audio = try await audioTrack(in: asset) else { return false }
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw AudioError("请选择包含视频的原文件。")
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
            throw AudioError("无法准备预览音轨。")
        }
        let folder = destination.deletingLastPathComponent().appendingPathComponent(".sound-" + UUID().uuidString)
        try fs.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fs.removeItem(at: folder) }
        let temporary = folder.appendingPathComponent("audio.m4a")
        try Task.checkCancellation()
        try await session.export(to: temporary, as: .m4a)
        try Task.checkCancellation()
        guard let result = try await audioTrack(in: local(temporary)),
              try await result.load(.timeRange).duration > .zero else { throw AudioError("未能保存预览音轨。") }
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
            throw AudioError("预览文件不完整，请重新关联原视频。")
        }
        let (picture, transform) = try await video.load(.timeRange, .preferredTransform)
        let window = CMTimeRange(start: .zero, duration: picture.duration)
        let range = try await audio.load(.timeRange).intersection(window)
        guard range.isValid, range.duration > .zero else { throw AudioError("原声与视频的时间范围不匹配。") }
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
