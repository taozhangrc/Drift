import Foundation
import CryptoKit

struct MixError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Recording: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let fingerprint: String
    let added: Date
    // nil indicates a recording imported before the preview-sound feature.
    var sourceHasAudio: Bool? = nil
}

struct Rotation: Codable, Equatable, Sendable {
    static let intervals = [5, 15, 30, 60, 180, 360, 720, 1440]
    var minutes = 720
    var alternate = true
    var excluded = Set<String>()
    var pending = [String]()
    var enabled = false
    var last: String?
    var due: Date?
    var interval: TimeInterval { TimeInterval(minutes * 60) }

    mutating func pause() {
        enabled = false
        due = nil
    }

    // A separate shuffled queue per source keeps small personal collections visible.
    mutating func draw(apple: [String], personal: [String], current: String?) throws -> String {
        let a = apple.filter { !excluded.contains($0) }
        let p = personal.filter { !excluded.contains($0) }
        let all = a + p
        guard all.count > 1 else { throw MixError(L("library.minimumSelection")) }
        pending.removeAll { !all.contains($0) }
        let choices: [String]
        if alternate && !a.isEmpty && !p.isEmpty {
            choices = current.map { p.contains($0) } == true ? a : p
        } else {
            choices = all
        }
        if !pending.contains(where: { choices.contains($0) && $0 != current }) {
            pending.removeAll { choices.contains($0) }
            pending += choices.shuffled()
        }
        guard let index = pending.firstIndex(where: { choices.contains($0) && $0 != current }) else {
            throw MixError(L("library.noNextVideo"))
        }
        return pending.remove(at: index)
    }

    mutating func applied(_ id: String, at now: Date = Date()) {
        last = id
        enabled = true
        due = now.addingTimeInterval(interval)
    }
}

struct DesktopPlan: Codable, Equatable, Sendable {
    enum Mode: String, Codable, Sendable { case system, perVideo, fixed }
    var mode = Mode.system
    var images = [String: String]()
    var fixed: String?

    var names: Set<String> { Set(images.values).union([fixed].compactMap { $0 }) }
    func image(for activeID: String?) -> String? {
        // Never cover an unrelated desktop when the user switches away from Aerials.
        guard let activeID else { return nil }
        switch mode {
        case .system: return nil
        case .fixed: return fixed
        case .perVideo: return images[activeID]
        }
    }

    mutating func assign(_ name: String?, to id: String?) {
        if let id {
            images[id] = name
            if name != nil { mode = .perVideo }
            else if mode == .perVideo && images.isEmpty { mode = .system }
        } else {
            fixed = name
            if name != nil { mode = .fixed }
            else if mode == .fixed { mode = .system }
        }
    }
}

struct CollectionFile: Codable, Sendable {
    var desktop: DesktopPlan?
    var items = [Recording]()
    var rotation = Rotation()
    var published = false
}

struct Library: Sendable {
    let root: URL
    init(root: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/AerialMix")) { self.root = root }
    private var file: URL { root.appendingPathComponent("Library.json") }
    var videos: URL { root.appendingPathComponent("Videos", isDirectory: true) }
    var backup: URL { root.appendingPathComponent("Original", isDirectory: true) }

    func folder(_ id: String) -> URL { videos.appendingPathComponent(id, isDirectory: true) }
    func video(_ item: Recording) -> AerialCatalog.Video {
        let dir = folder(item.id)
        return .init(id: item.id, title: item.title, movie: dir.appendingPathComponent("video.mov"),
                     thumbnail: dir.appendingPathComponent("preview.png"))
    }
    func load() throws -> CollectionFile {
        guard FileManager.default.fileExists(atPath: file.path) else { return CollectionFile() }
        let data = try JSONDecoder().decode(CollectionFile.self, from: Data(contentsOf: file))
        guard data.items.allSatisfy({ UUID(uuidString: $0.id)?.uuidString == $0.id }),
              Set(data.items.map(\.id)).count == data.items.count,
              Rotation.intervals.contains(data.rotation.minutes) else {
            throw MixError(L("library.invalidFormat"))
        }
        return data
    }
    func save(_ data: CollectionFile) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(data).write(to: file, options: .atomic)
    }

    func audio(_ item: Recording) -> URL {
        folder(item.id).appendingPathComponent("audio.m4a")
    }

    func availableAudio(_ item: Recording) -> URL? {
        let path = audio(item)
        return FileManager.default.isReadableFile(atPath: path.path) ? path : nil
    }

    private func fingerprint(_ url: URL) throws -> String {
        guard url.isFileURL, ["mov", "mp4", "m4v"].contains(url.pathExtension.lowercased()),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw MixError(L("library.unsupportedFile"))
        }
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        var sha = SHA256()
        while let chunk = try reader.read(upToCount: 2_097_152), !chunk.isEmpty {
            try Task.checkCancellation()
            sha.update(data: chunk)
        }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Original files can be renamed or moved. Only an exact content match may
    /// supply a missing soundtrack. Never replace existing audio or a movie.
    func recoverAudio(_ url: URL, for item: Recording) async throws {
        guard try fingerprint(url) == item.fingerprint else {
            throw MixError(L("library.originalMismatch"))
        }
        try await installAudio(url, for: item)
    }

    private func installAudio(_ url: URL, for item: Recording) async throws {
        let dir = folder(item.id)
        guard UUID(uuidString: item.id)?.uuidString == item.id,
              dir.standardizedFileURL.path == dir.resolvingSymlinksInPath().path,
              FileManager.default.isReadableFile(atPath: video(item).movie.path) else {
            throw MixError(L("library.missingCopy"))
        }
        guard availableAudio(item) == nil else { throw MixError(L("library.audioExists")) }
        guard try await PreviewAudio.extract(from: url, to: audio(item)) else {
            throw MixError(L("library.noAudio"))
        }
    }

    func prepare(_ url: URL, existing: [Recording], recoverMissing: Bool = false,
                 progress: @escaping @Sendable (Double) -> Void) async throws -> Recording {
        let key = try fingerprint(url)
        if let previous = existing.first(where: { $0.fingerprint == key }) {
            if recoverMissing, previous.sourceHasAudio != false, availableAudio(previous) == nil {
                try await installAudio(url, for: previous)
                progress(1)
                return previous
            }
            throw MixError(L("library.duplicate"))
        }
        let raw = url.deletingPathExtension().lastPathComponent.components(separatedBy: .controlCharacters)
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        var item = Recording(id: UUID().uuidString, title: raw.isEmpty ? L("library.untitled") : String(raw.prefix(80)),
                             fingerprint: key, added: Date())
        let fm = FileManager.default
        let dir = folder(item.id)
        let staging = root.appendingPathComponent("Preparing-\(item.id)", isDirectory: true)
        try fm.createDirectory(at: videos, withIntermediateDirectories: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        try await VideoImport.prepare(source: url, movie: staging.appendingPathComponent("video.mov"),
                                      thumbnail: staging.appendingPathComponent("preview.png"),
                                      progress: { progress($0 * 0.92) })
        try Task.checkCancellation()
        item.sourceHasAudio = try await PreviewAudio.extract(from: url, to: staging.appendingPathComponent("audio.m4a"))
        try Task.checkCancellation()
        try fm.moveItem(at: staging, to: dir)
        progress(1)
        return item
    }
}
