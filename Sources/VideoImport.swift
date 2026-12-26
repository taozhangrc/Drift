import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

/// Offline preparation only. The caller decides when to publish a completed pair.
enum VideoImport {
    private struct ImportError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func prepare(source: URL, movie: URL, thumbnail: URL,
                        progress: @escaping @Sendable (Double) -> Void) async throws {
        try Task.checkCancellation()
        let fs = FileManager.default
        guard source.isFileURL, movie.isFileURL, thumbnail.isFileURL,
              (try source.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
            throw ImportError("请选择本地视频文件。")
        }
        guard movie.standardizedFileURL != thumbnail.standardizedFileURL,
              !fs.fileExists(atPath: movie.path), !fs.fileExists(atPath: thumbnail.path) else {
            throw ImportError("目标文件已经存在，未覆盖原文件。")
        }
        let staging = movie.deletingLastPathComponent().appendingPathComponent(".encode-\(UUID().uuidString)")
        try fs.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fs.removeItem(at: staging) }
        let video = staging.appendingPathComponent("wallpaper.mov")
        let cover = staging.appendingPathComponent("preview.png")
        let asset = AVURLAsset(url: source, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            AVURLAssetPreferPreciseDurationAndTimingKey: true
        ])
        progress(0)
        guard let track = try await asset.loadTracks(withMediaType: .video).first,
              try await track.load(.isDecodable) else {
            throw ImportError("没有可解码的视频轨道。请使用可在 QuickTime 中播放的本地视频。")
        }
        let (range, size, orientation) = try await track.load(.timeRange, .naturalSize, .preferredTransform)
        let bounds = CGRect(origin: .zero, size: size).applying(orientation)
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0,
              range.start.seconds.isFinite, range.duration.seconds.isFinite, range.duration.seconds > 0 else {
            throw ImportError("无法读取有效画面或视频时长。")
        }
        // Scale the upright frame uniformly, then crop around its center.
        let hd = bounds.width < 2560 || bounds.height < 1440
        let target = hd ? CGSize(width: 1920, height: 1080) : CGSize(width: 3840, height: 2160)
        // Leave room for a second encoding generation on high-bitrate sources.
        // Keep the original storage budget for lightweight recordings.
        let sourceRate = try await track.load(.estimatedDataRate)
        let floorRate = hd ? 8_000_000 : 20_000_000
        let ceiling = hd ? 20_000_000 : 50_000_000
        let bitRate = sourceRate.isFinite ? Int(min(Float(ceiling), max(Float(floorRate), sourceRate))) : floorRate
        if let available = try? staging.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           range.duration.seconds * Double(bitRate) / 8 + 150_000_000 > Double(available) {
            throw ImportError("可用空间不足以导入完整视频。请释放空间或先截取较短片段。")
        }
        let scale = max(target.width / bounds.width, target.height / bounds.height)
        let fit = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                     tx: target.width / 2 - bounds.midX * scale,
                                     ty: target.height / 2 - bounds.midY * scale)
        var layer = AVVideoCompositionLayerInstruction.Configuration(assetTrack: track)
        layer.setTransform(orientation.concatenating(fit), at: .zero)
        let instruction = AVVideoCompositionInstruction(configuration: .init(
            layerInstructions: [AVVideoCompositionLayerInstruction(configuration: layer)],
            timeRange: CMTimeRange(start: .zero, end: range.end)))
        let composition = AVVideoComposition(configuration: .init(
            colorPrimaries: AVVideoColorPrimaries_ITU_R_709_2,
            colorTransferFunction: AVVideoTransferFunction_ITU_R_709_2,
            colorYCbCrMatrix: AVVideoYCbCrMatrix_ITU_R_709_2,
            frameDuration: CMTime(value: 1, timescale: 60),
            instructions: [instruction], renderSize: target))

        try await transcode(asset: asset, track: track, range: range, composition: composition,
                            bitRate: bitRate, to: video, progress: progress)
        try Task.checkCancellation()
        guard try hasTemporalGroups(video) else {
            throw ImportError("视频缺少锁屏渐停所需的 HEVC 时间分层，已取消导入。")
        }
        progress(0.97)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        generator.maximumSize = CGSize(width: 960, height: 540)
        let image = try await generator.image(at: CMTime(seconds: min(1, range.duration.seconds / 4),
                                                          preferredTimescale: 600)).image
        guard let png = CGImageDestinationCreateWithURL(cover as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ImportError("无法创建墙纸缩略图。")
        }
        CGImageDestinationAddImage(png, image, nil)
        guard CGImageDestinationFinalize(png) else { throw ImportError("写入墙纸缩略图失败。") }
        try Task.checkCancellation()
        try fs.moveItem(at: video, to: movie)
        do { try fs.moveItem(at: cover, to: thumbnail) } catch {
            try? fs.removeItem(at: movie)
            throw error
        }
        progress(1)
    }

    private static func transcode(asset: AVAsset, track: AVAssetTrack, range: CMTimeRange,
                                  composition: AVVideoComposition, bitRate: Int, to url: URL,
                                  progress: @escaping @Sendable (Double) -> Void) async throws {
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range
        let frames = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        ])
        frames.videoComposition = composition
        let provider = reader.outputProvider(for: frames)

        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        // A 15 Hz base layer inside a 60 Hz stream is required for the lock-screen slowdown.
        // AVVideoAverageNonDroppableFrameRateKey alone does not produce TSA sample groups.
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: Int(composition.renderSize.width),
            AVVideoHeightKey: Int(composition.renderSize.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel,
                AVVideoAverageBitRateKey: bitRate,
                AVVideoExpectedSourceFrameRateKey: 60,
                AVVideoMaxKeyFrameIntervalKey: 120,
                kVTCompressionPropertyKey_BaseLayerFrameRate as String: 15
            ] as [String: Any],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw ImportError("这台 Mac 无法使用 HEVC Main 10 编码器。")
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
        try Task.checkCancellation()
        defer {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
        }
        try writer.start()
        writer.startSession(atSourceTime: range.start)
        try reader.start()
        // The compositor can coalesce repeated frames. Reuse the decoded pixel buffer
        // up to the next presentation timestamp so the encoder sees a fixed cadence.
        var current: CVReadOnlyPixelBuffer?
        var tick: Int64 = 0
        var last = -1.0
        while true {
            try Task.checkCancellation()
            let frame = try await provider.next()
            let cut = min(frame?.presentationTimeStamp ?? range.end, range.end)
            if let current {
                var time = range.start + CMTime(value: tick, timescale: 60)
                while time < cut {
                    try Task.checkCancellation()
                    try await receiver.append(current, with: time)
                    let fraction = (time - range.start).seconds / range.duration.seconds
                    if fraction > last + 0.005 {
                        progress(min(0.95, max(0, fraction * 0.95)))
                        last = fraction
                    }
                    tick += 1
                    time = range.start + CMTime(value: tick, timescale: 60)
                }
            }
            guard let frame else { break }
            if case let .pixelBuffer(buffer) = frame.content { current = buffer }
        }
        guard reader.status == .completed, last >= 0 else {
            throw reader.error ?? ImportError("无法完整读取视频。")
        }
        writer.endSession(atSourceTime: range.end)
        receiver.finish()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? ImportError("无法完成 HEVC 视频编码。")
        }
    }

    /// Search only the movie's metadata. Never load the compressed video itself into memory.
    private static func hasTemporalGroups(_ url: URL) throws -> Bool {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let end = try file.seekToEnd()
        var offset: UInt64 = 0
        while offset + 8 <= end {
            try file.seek(toOffset: offset)
            guard let header = try file.read(upToCount: 8), header.count == 8 else { return false }
            var length = header.prefix(4).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            var headerSize: UInt64 = 8
            if length == 1 {
                guard let size = try file.read(upToCount: 8), size.count == 8 else { return false }
                length = size.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                headerSize = 16
            }
            guard length >= headerSize, length <= end - offset else { return false }
            if header.suffix(4) == Data("moov".utf8) {
                let data = try file.read(upToCount: Int(min(length - headerSize, 1_048_576))) ?? Data()
                let prefix = Data("sgpd".utf8) + Data([1, 0, 0, 0])
                return ["tscl", "tsas"].allSatisfy { data.range(of: prefix + Data($0.utf8)) != nil }
            }
            offset += length
        }
        return false
    }
}
