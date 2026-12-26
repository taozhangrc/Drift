import AVFoundation
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Only an opaque filename is persisted. No link to a user's original image
/// or movie is needed once the import completes.
struct DesktopImageStore: Sendable {
    private let root: URL
    init(root: URL) { self.root = Self.normalized(root) }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static let extensions = Set([
        "jpg", "jpeg", "jpe", "png", "heic", "heif", "tif", "tiff", "webp",
        "avif", "bmp", "gif", "jp2", "jxl"
    ])

    private static func normalized(_ url: URL) -> URL {
        // These macOS aliases are commonly returned by file panels and temporaryDirectory.
        let u = url.standardizedFileURL
        if u.isFileURL && (u.path.hasPrefix("/var/") || u.path.hasPrefix("/tmp/")) {
            return URL(fileURLWithPath: "/private" + u.path)
        }
        return u
    }

    private var directory: URL { root.appendingPathComponent("DesktopImages", isDirectory: true) }

    private func validName(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 2 && UUID(uuidString: String(parts[0]))?.uuidString == String(parts[0])
            && Self.extensions.contains(parts[1].lowercased())
    }

    /// Walk a new path one component at a time. Never create children through
    /// a symlink. All mutations use the resulting directory descriptor.
    private func directoryFD(create: Bool) throws -> Int32 {
        let error = Failure("无法安全访问桌面图片目录，请检查目录权限或符号链接。")
        guard root.isFileURL, root.path.hasPrefix("/"), root.path != "/" else { throw error }
        let flags = O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC
        var fd = open("/", flags)
        guard fd >= 0 else { throw error }
        for component in directory.pathComponents.dropFirst() {
            var next = openat(fd, component, flags)
            if next < 0 && errno == ENOENT && create {
                if mkdirat(fd, component, 0o700) == 0 || errno == EEXIST {
                    next = openat(fd, component, flags)
                }
            }
            close(fd)
            guard next >= 0 else { throw error }
            fd = next
        }
        return fd
    }

    private func regular(_ fd: Int32, _ name: String) -> Bool {
        var info = stat()
        return fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 &&
            info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 && info.st_uid == getuid() && info.st_size > 0
    }

    func url(_ name: String) -> URL? {
        guard validName(name), let fd = try? directoryFD(create: false) else { return nil }
        defer { close(fd) }
        return regular(fd, name) ? directory.appendingPathComponent(name) : nil
    }

    func remove(_ name: String) {
        guard validName(name), let fd = try? directoryFD(create: false) else { return }
        defer { close(fd) }
        if regular(fd, name) { _ = unlinkat(fd, name, 0) }
    }

    private static func readHandle(_ source: URL) throws -> FileHandle {
        let error = Failure("请选择本机上的普通文件，不支持符号链接。")
        guard source.isFileURL else { throw error }
        let fd = open(source.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw error }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else {
            close(fd)
            throw error
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    /// Decode a small sample of the primary image, ignoring any embedded EXIF
    /// preview. Keep every byte of the original file, including color profiles.
    private static func validate(_ url: URL, ext: String) throws {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 128,
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier), type.conforms(to: .image),
              let expected = UTType(filenameExtension: ext.lowercased()),
              type == expected || type.conforms(to: expected) || expected.conforms(to: type),
              CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) != nil,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw Failure("无法解码图片，或扩展名与图片内容不符。")
        }
    }

    func copy(from source: URL) async throws -> String {
        try Task.checkCancellation()
        let source = Self.normalized(source)
        let ext = source.pathExtension
        guard Self.extensions.contains(ext.lowercased()) else {
            throw Failure("请选择 PNG、JPEG、HEIC、TIFF、WebP 等图片。")
        }
        let input = try Self.readHandle(source)
        defer { try? input.close() }
        let fd = try directoryFD(create: true)
        defer { close(fd) }
        let name = UUID().uuidString + "." + ext
        let temporary = "." + name + ".part"
        let writer = openat(fd, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard writer >= 0 else { throw Failure("无法创建临时图片。") }
        defer { _ = unlinkat(fd, temporary, 0) }
        let output = FileHandle(fileDescriptor: writer, closeOnDealloc: true)
        while let chunk = try input.read(upToCount: 1_048_576), !chunk.isEmpty {
            try Task.checkCancellation()
            try output.write(contentsOf: chunk)
        }
        try output.close()
        try Task.checkCancellation()
        try Self.validate(directory.appendingPathComponent(temporary), ext: ext)
        try Task.checkCancellation()
        guard regular(fd, temporary), renameatx_np(fd, temporary, fd, name, UInt32(RENAME_EXCL)) == 0 else {
            throw Failure("无法保存桌面图片，已有图片未更改。")
        }
        return name
    }

    func capture(movie: URL, at seconds: Double) async throws -> String {
        try Task.checkCancellation()
        guard seconds.isFinite else { throw Failure("请选择有效的视频时间。") }
        let movie = Self.normalized(movie)
        let handle = try Self.readHandle(movie)
        try handle.close()
        let asset = AVURLAsset(url: movie, options: [
            AVURLAssetPreferPreciseDurationAndTimingKey: true,
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
        ])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw Failure("找不到可用的视频轨道。")
        }
        let (range, canSeek, segments) = try await track.load(.timeRange, .canProvideSampleCursors, .segments)
        guard range.start.isNumeric, range.end.isNumeric, range.duration > .zero else {
            throw Failure("无法读取视频时长。")
        }
        // Resolve the last displayed sample by presentation time, including B-frames
        // and variable frame rates. The end of a track is an exclusive boundary.
        let scale = max(range.end.timescale, 60_000)
        let requested = CMTime(seconds: min(max(seconds, 0), range.end.seconds), preferredTimescale: scale)
        let target = max(range.start, min(requested, range.end - CMTime(value: 1, timescale: scale)))
        var time = target
        // A cursor uses the media timeline, while the player and image generator
        // use the edited movie timeline. MP4/MOV edit lists frequently offset PTS.
        if canSeek, let mapping = segments.first(where: {
            !$0.isEmpty && $0.timeMapping.target.containsTime(target)
        })?.timeMapping {
            let rawTime = CMTimeMapTimeFromRangeToRange(target, fromRange: mapping.target, toRange: mapping.source)
            if let cursor = track.makeSampleCursor(presentationTimeStamp: rawTime) {
                let sample = CMTimeMapTimeFromRangeToRange(cursor.presentationTimeStamp,
                                                           fromRange: mapping.source, toRange: mapping.target)
                if sample.isNumeric, sample >= mapping.target.start, sample <= target { time = sample }
            }
        }
        try Task.checkCancellation()
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = .zero
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let frame = try await generator.image(at: time).image
        try Task.checkCancellation()

        // ImageIO streams the lossless PNG to a private file, without a second
        // in-memory copy of the full-resolution frame.
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("AerialMix-frame-" + UUID().uuidString)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        let png = scratch.appendingPathComponent("frame.png")
        guard let destination = CGImageDestinationCreateWithURL(png as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw Failure("无法创建截图。") }
        CGImageDestinationAddImage(destination, frame, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure("无法写入 PNG 截图。") }
        try Task.checkCancellation()
        return try await copy(from: png)
    }
}
