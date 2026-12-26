import Foundation
import Darwin

/// The wallpaper extension reads a per-user manifest, or the built-in one
/// when its version is higher. App-owned videos are always independent copies.
struct AerialCatalog: Sendable {
    struct Video: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
        let movie: URL
        let thumbnail: URL
    }

    static let categoryID = "E1CDCD0F-CE1F-4311-9B9D-A45284920FB8"
    static let defaultRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/com.apple.wallpaper")
    private static let subgroup = "F263A8E5-6E59-4053-86C1-D9E5246220C2"
    private static let systemManifest = URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions/WallpaperAerialsExtension.appex/Contents/Resources/entries.json")
    private static let prefix = "https://aerialmix.invalid/"
    private static let movieKey = "url-4K-SDR-240FPS"
    private static let lock = NSLock()
    private typealias Item = [String: Any]
    private let aerials: URL
    private let state: URL
    private let builtIn: URL?
    private var manifest: URL { aerials.appendingPathComponent("manifest/entries.json") }
    private var videos: URL { aerials.appendingPathComponent("videos") }
    private var previews: URL { aerials.appendingPathComponent("thumbnails") }
    private var recovery: URL { state.appendingPathComponent("Entries.backup.plist") }

    init(root: URL = AerialCatalog.defaultRoot, state: URL? = nil, bundledManifest: URL? = nil) {
        let live = root.standardizedFileURL.path == Self.defaultRoot.standardizedFileURL.path
        aerials = root.appendingPathComponent("aerials")
        self.state = state ?? (live ? root.deletingLastPathComponent().appendingPathComponent("AerialMix/Catalog")
                                    : root.appendingPathComponent(".AerialMixCatalog"))
        builtIn = bundledManifest ?? (live ? Self.systemManifest : nil)
    }

    private struct Failure: LocalizedError {
        let message: String
        init(_ text: String) { message = text }
        var errorDescription: String? { message }
    }

    private func parse(_ data: Data) throws -> Item {
        guard let result = try JSONSerialization.jsonObject(with: data) as? Item,
              let assets = result["assets"] as? [Item], !assets.isEmpty,
              result["categories"] is [Item], result["version"] is Int else {
            throw Failure(L("catalog.unsupported"))
        }
        return result
    }

    private func path(for id: String, video: Bool) -> URL {
        (video ? videos : previews).appendingPathComponent(id + (video ? ".mov" : ".png"))
    }

    private func stringAttribute(_ path: URL, _ key: String) -> String? {
        var bytes = [UInt8](repeating: 0, count: 4096)
        let n = getxattr(path.path, key, &bytes, bytes.count, 0, XATTR_NOFOLLOW)
        return n > 0 ? String(bytes: bytes.prefix(n), encoding: .utf8) : nil
    }

    /// Prefer the same source URLs as the downloaded media. Avoid prompting a
    /// redownload if a macOS update changes a particular asset's URL.
    private func effective(_ source: Item) throws -> Item {
        guard let builtIn, FileManager.default.fileExists(atPath: builtIn.path) else { return source }
        let bundled = try parse(Data(contentsOf: builtIn))
        guard (bundled["version"] as? Int ?? 0) > (source["version"] as? Int ?? 0) else { return source }
        var result = source.merging(bundled) { _, new in new }
        for key in ["assets", "categories"] {
            var items = bundled[key] as? [Item] ?? []
            var positions = [String: Int]()
            for (i, item) in items.enumerated() {
                if let id = item["id"] as? String { positions[id] = i }
            }
            for item in source[key] as? [Item] ?? [] {
                guard let id = item["id"] as? String, let i = positions[id] else {
                    items.append(item)
                    continue
                }
                if key == "assets", UUID(uuidString: id) != nil,
                   let url = item[Self.movieKey] as? String, url != items[i][Self.movieKey] as? String,
                   stringAttribute(path(for: id, video: true), "SourceURL") == url {
                    items[i] = item
                }
            }
            result[key] = items
        }
        return result
    }

    func downloaded() throws -> [Video] {
        let doc = try effective(parse(Data(contentsOf: manifest)))
        let strings = aerials.appendingPathComponent("manifest/TVIdleScreenStrings.bundle/Contents/Resources/Localizable.nocache.loctable")
        let table = (try? Data(contentsOf: strings)).flatMap {
            try? PropertyListSerialization.propertyList(from: $0, format: nil) as? Item
        }
        // The Aerials bundle uses language codes on some macOS releases
        // and regional codes on others. Its keys are independent of Drift's.
        let english = ["en", "en_US", "en-US", "en_GB", "en-GB"]
        let chinese = ["zh_CN", "zh-Hans", "zh_Hans", "zh-Hans-CN", "zh", "zh_TW", "zh_HK"]
        let languages = L10n.isChinese ? chinese + english : english
        let tables = languages.compactMap { table?[$0] as? Item }
        func appleTitle(_ item: Item) -> String {
            if let key = item["localizedNameKey"] as? String {
                for titles in tables {
                    guard let title = titles[key] as? String, title != key,
                          !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    return title
                }
            }
            if let label = item["accessibilityLabel"] as? String,
               !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return label }
            return L("catalog.untitled")
        }
        var seen = Set<String>()
        return (doc["assets"] as? [Item] ?? []).compactMap { item in
            guard let id = item["id"] as? String, UUID(uuidString: id) != nil,
                  let url = item[Self.movieKey] as? String,
                  let host = URL(string: url)?.host?.lowercased(), host.hasSuffix(".apple.com"),
                  seen.insert(id).inserted else { return nil }
            let movie = path(for: id, video: true)
            guard let values = try? movie.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, (values.fileSize ?? 0) > 0 else { return nil }
            return Video(id: id, title: appleTitle(item), movie: movie, thumbnail: path(for: id, video: false))
        }
    }

    @discardableResult
    func sync(_ custom: [Video]) throws -> Bool {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        return try synchronize(custom)
    }

    private struct Snapshot: Codable {
        var original: Data
        var published: Data
    }

    private struct Media {
        let source: URL
        let destination: URL
        let tag: String
    }

    private func isOwned(_ tag: String, file: URL) -> Bool {
        guard tag.hasPrefix(Self.prefix) else { return false }
        let leaf = file.lastPathComponent
        if leaf == Self.subgroup + ".png" {
            let parts = tag.dropFirst(Self.prefix.count).split(separator: "/")
            return parts.count == 2 && UUID(uuidString: String(parts[0])) != nil && parts[1] == leaf
        }
        return tag == Self.prefix + leaf && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil
    }

    /// If an unrelated program edited the manifest after us, merge on top of
    /// that revision instead of blindly putting a stale backup back in place.
    private func original(_ data: Data, backup: Data?) throws -> Data {
        var doc = try parse(data)
        if let backup {
            let snapshot = try PropertyListDecoder().decode(Snapshot.self, from: backup)
            if snapshot.published == data {
                _ = try parse(snapshot.original)
                return snapshot.original
            }
        }
        var removed = false
        let conflict = Failure(L("catalog.categoryConflict"))
        let categories = try (doc["categories"] as? [Item] ?? []).filter { item in
            if item["id"] as? String != Self.categoryID { return true }
            let target = path(for: Self.subgroup, video: false)
            guard let preview = item["previewImage"] as? String, isOwned(preview, file: target) else { throw conflict }
            removed = true
            return false
        }
        let assets = try (doc["assets"] as? [Item] ?? []).filter { item in
            guard (item["categories"] as? [String])?.contains(Self.categoryID) == true else { return true }
            guard let id = item["id"] as? String, UUID(uuidString: id) != nil,
                  item[Self.movieKey] as? String == Self.prefix + id + ".mov",
                  item["previewImage"] as? String == Self.prefix + id + ".png" else { throw conflict }
            removed = true
            return false
        }
        guard removed else { return data }
        doc["categories"] = categories
        doc["assets"] = assets
        return try encode(doc)
    }

    private func encode(_ doc: Item) throws -> Data {
        try JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    private func compose(_ source: Data, _ custom: [Video]) throws -> (Data, [Media]) {
        guard let first = custom.first else { return (source, []) }
        var doc = try effective(parse(source))
        var categories = doc["categories"] as? [Item] ?? []
        var assets = doc["assets"] as? [Item] ?? []
        let children = categories.flatMap { $0["subcategories"] as? [Item] ?? [] }
        var ids = Set((assets + categories + children).compactMap { ($0["id"] as? String)?.uppercased() })
        let conflict = Failure(L("catalog.videoConflict"))
        guard ids.insert(Self.categoryID).inserted, ids.insert(Self.subgroup).inserted else { throw conflict }

        var media = [Media]()
        for (index, item) in custom.enumerated() {
            guard UUID(uuidString: item.id)?.uuidString == item.id, ids.insert(item.id).inserted else { throw conflict }
            let image = Self.prefix + item.id + ".png", video = Self.prefix + item.id + ".mov"
            let entry: Item = [
                "id": item.id, "shotID": item.id, "accessibilityLabel": item.title, "localizedNameKey": item.title,
                "categories": [Self.categoryID], "subcategories": [Self.subgroup], "includeInShuffle": false,
                "pointsOfInterest": Item(), "preferredOrder": index, "showInTopLevel": true,
                "previewImage": image, Self.movieKey: video
            ]
            assets.append(entry)
            media.append(Media(source: item.movie, destination: path(for: item.id, video: true), tag: video))
            media.append(Media(source: item.thumbnail, destination: path(for: item.id, video: false), tag: image))
        }
        let cover = Self.prefix + first.id + "/" + Self.subgroup + ".png"
        media.append(Media(source: first.thumbnail, destination: path(for: Self.subgroup, video: false), tag: cover))
        let child: Item = [
            "id": Self.subgroup, "localizedNameKey": L("catalog.subgroup"), "localizedDescriptionKey": "Drift",
            "representativeAssetID": first.id, "preferredOrder": 0, "previewImage": cover
        ]
        let group: Item = [
            "id": Self.categoryID, "localizedNameKey": L("catalog.group"), "localizedDescriptionKey": "Drift",
            "preferredOrder": (categories.compactMap { $0["preferredOrder"] as? Int }.max() ?? 0) + 1,
            "representativeAssetID": first.id, "previewImage": cover, "subcategories": [child]
        ]
        categories.append(group)
        doc["categories"] = categories
        doc["assets"] = assets
        return (try encode(doc), media)
    }

    private func tag(_ url: URL, key: String, value: String) throws {
        let bytes = Array(value.utf8)
        let result = bytes.withUnsafeBytes {
            setxattr(url.path, key, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        guard result == 0, stringAttribute(url, key) == value else {
            throw Failure(L("catalog.cacheTag"))
        }
    }

    private func fileSize(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let length = attributes[.size] as? Int, length > 0 else {
            throw Failure(L("catalog.missingMedia"))
        }
        return length
    }

    /// Only files bearing both the private prefix and their own expected
    /// filename can be retired, even if a manifest described other paths.
    private func installed() throws -> [URL: String] {
        var result = [URL: String]()
        for (directory, suffix) in [(videos, "mov"), (previews, "png")] {
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            for file in files where file.pathExtension == suffix {
                guard let value = stringAttribute(file, "SourceURL"), isOwned(value, file: file),
                      (try? fileSize(file)) != nil else { continue }
                result[directory.appendingPathComponent(file.lastPathComponent)] = value
            }
        }
        return result
    }

    private func synchronize(_ items: [Video]) throws -> Bool {
        let fm = FileManager.default
        let unsafe = Failure(L("catalog.changed"))
        for path in [manifest, videos, previews, recovery] where
            path.standardizedFileURL.path != path.resolvingSymlinksInPath().path {
            throw unsafe
        }
        let current = try Data(contentsOf: manifest)
        let prior = fm.fileExists(atPath: recovery.path) ? try Data(contentsOf: recovery) : nil
        let base = try original(current, backup: prior)
        let (next, media) = try compose(base, items)
        if items.isEmpty && prior == nil && current == next { return false }
        for folder in [videos, previews] {
            if !fm.fileExists(atPath: folder.path) {
                try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            }
        }
        var retiring = try installed()
        var copies = [Media]()
        for copy in media {
            let destination = copy.destination
            let length = try fileSize(copy.source)
            if fm.fileExists(atPath: destination.path) {
                guard let previous = retiring[destination] else {
                    throw Failure(L("catalog.fileConflict"))
                }
                if previous == copy.tag, try fileSize(destination) == length {
                    retiring.removeValue(forKey: destination)
                    continue
                }
            }
            copies.append(copy)
        }
        guard current != next || !retiring.isEmpty || !copies.isEmpty else { return false }
        try fm.createDirectory(at: state, withIntermediateDirectories: true)
        let stage = state.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        var rollbackFailed = false
        defer { if !rollbackFailed { try? fm.removeItem(at: stage) } }
        var prepared = [(URL, Media)]()
        for copy in copies {
            let temporary = stage.appendingPathComponent(UUID().uuidString)
            try fm.copyItem(at: copy.source, to: temporary)
            guard try fileSize(temporary) == fileSize(copy.source) else { throw unsafe }
            try tag(temporary, key: "SourceURL", value: copy.tag)
            try tag(temporary, key: "LastETag", value: "\"" + UUID().uuidString + "\"")
            prepared.append((temporary, copy))
        }
        var parked = [(old: URL, temporary: URL)]()
        var added = [Media]()
        var backupChanged = false
        do {
            for (file, tag) in retiring {
                guard stringAttribute(file, "SourceURL") == tag else { throw unsafe }
                let temporary = stage.appendingPathComponent(UUID().uuidString)
                try fm.moveItem(at: file, to: temporary)
                parked.append((file, temporary))
            }
            for (temporary, copy) in prepared {
                try fm.moveItem(at: temporary, to: copy.destination)
                added.append(copy)
            }
            if current != next {
                if !items.isEmpty {
                    let bytes = try PropertyListEncoder().encode(Snapshot(original: base, published: next))
                    try bytes.write(to: recovery, options: .atomic)
                    backupChanged = true
                }
                guard try Data(contentsOf: manifest) == current else { throw unsafe }
                try next.write(to: manifest, options: .atomic)
            }
        } catch {
            for item in added where stringAttribute(item.destination, "SourceURL") == item.tag {
                try? fm.removeItem(at: item.destination)
            }
            for pair in parked {
                do { try fm.moveItem(at: pair.temporary, to: pair.old) }
                catch { rollbackFailed = true }
            }
            if backupChanged {
                if let prior { try? prior.write(to: recovery, options: .atomic) }
                else { try? fm.removeItem(at: recovery) }
            }
            if rollbackFailed { throw Failure(L("catalog.recoveryPath", stage.path)) }
            throw error
        }
        if items.isEmpty && prior != nil { try? fm.removeItem(at: recovery) }
        return true
    }
}
