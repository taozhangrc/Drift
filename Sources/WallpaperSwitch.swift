import Foundation
import Darwin

/// macOS 27's linked Aerial selection is a binary plist within the wallpaper store.
/// Keep the original file as a single recovery point across all scheduled changes.
struct WallpaperSwitch {
    enum Failure: LocalizedError, Equatable {
        case invalidAsset, unsupported, externalChange, noBackup, damagedBackup, reloadFailed, concurrentChange

        var errorDescription: String? {
            switch self {
            case .invalidAsset: return L("wallpaper.invalidAsset")
            case .unsupported: return L("wallpaper.unsupported")
            case .externalChange: return L("wallpaper.externalChange")
            case .noBackup: return L("wallpaper.noBackup")
            case .damagedBackup: return L("wallpaper.damagedBackup")
            case .reloadFailed: return L("wallpaper.reloadFailed")
            case .concurrentChange: return L("wallpaper.concurrentChange")
            }
        }
    }

    private typealias Object = [String: Any]
    private struct Snapshot: Codable {
        let original: Data
        let applied: Data
    }

    private let index: URL
    private let liveMovies: URL?
    private let backup: URL
    private let reload: () throws -> Void
    private let groups = ["AllSpacesAndDisplays", "SystemDefault"]
    private let fm = FileManager.default

    init(backupDirectory: URL) {
        self.init(backupDirectory: backupDirectory, root: AerialCatalog.defaultRoot, reload: Self.reloadServices)
    }

    init(backupDirectory: URL, root: URL, reload: @escaping () throws -> Void) {
        self.index = root.appendingPathComponent("Store/Index.plist")
        self.liveMovies = root.standardizedFileURL.path == AerialCatalog.defaultRoot.standardizedFileURL.path
            ? root.appendingPathComponent("aerials/videos") : nil
        self.backup = backupDirectory.appendingPathComponent("WallpaperSwitch.plist")
        self.reload = reload
    }

    var storeDirectory: URL { index.deletingLastPathComponent() }
    var hasBackup: Bool { fm.fileExists(atPath: backup.path) }

    func currentAssetID() throws -> String? {
        let object = try decode(readIndex())
        return assetID(in: object, group: groups[0])
    }

    /// A desktop or lock screen selected outside this app can still reference a
    /// clip, even if the global linked mode is off. Check them before removal.
    func referencedAssetIDs(includingOriginal: Bool = false) throws -> Set<String> {
        var ids = Set<String>()
        func collect(_ value: Any) throws {
            if let object = value as? Object {
                if object["Provider"] as? String == "com.apple.wallpaper.choice.aerials",
                   let data = object["Configuration"] as? Data,
                   let id = try decode(data)["assetID"] as? String {
                    ids.insert(id)
                }
                for child in object.values { try collect(child) }
            } else if let array = value as? [Any] {
                for child in array { try collect(child) }
            }
        }
        try collect(decode(readIndex()))
        if includingOriginal, let snapshot = try readSnapshot() {
            try collect(decode(snapshot.original))
        }
        return ids
    }

    func refresh() throws { try reload() }

    func select(assetID: String, allowManualOverride: Bool = false) throws {
        guard UUID(uuidString: assetID) != nil else { throw Failure.invalidAsset }
        if let liveMovies {
            let movie = liveMovies.appendingPathComponent(assetID + ".mov")
            guard let values = try? movie.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, (values.fileSize ?? 0) > 0 else { throw Failure.invalidAsset }
        }
        let before = try readIndex()
        var store = try decode(before)
        let previous = try readSnapshot()
        var original = previous?.original ?? before
        if let previous, !matches(store, snapshot: previous) {
            guard allowManualOverride else { throw Failure.externalChange }
            original = before
        }

        // Do not flatten independent per-space, per-monitor or screen saver layouts.
        guard self.assetID(in: store, group: groups[0]) != nil else { throw Failure.unsupported }
        let now = Date()
        for key in groups where self.assetID(in: store, group: key) != nil {
            try update(&store, group: key, id: assetID, date: now)
        }
        let after = try encode(store)
        let snapshot = Snapshot(original: original, applied: after)
        try save(snapshot)
        do {
            try activate(after, replacing: before)
        } catch {
            // An externally changed store must never be replaced unconditionally.
            // If the OS kept the requested selection, keep its original backup too.
            if let latest = try? readIndex(), latest == before {
                if let previous { try save(previous) }
                else { try fm.removeItem(at: backup) }
            }
            throw error
        }
    }

    func restore(allowManualOverride: Bool = false, refresh: Bool = true) throws {
        guard let snapshot = try readSnapshot() else { throw Failure.noBackup }
        let before = try readIndex()
        var store = try decode(before)
        let original = try decode(snapshot.original)
        if before != snapshot.original {
            guard allowManualOverride || matches(store, snapshot: snapshot) else { throw Failure.externalChange }
            // WallpaperAgent can update dates, metadata, and unrelated settings.
            // Restore only our linked choices, retaining later unrelated changes.
            for key in groups where assetID(in: original, group: key) != nil {
                guard let prior = original[key] as? Object, let linked = prior["Linked"] as? Object,
                      let content = linked["Content"] as? Object, let choices = content["Choices"] as? [Object],
                      var group = store[key] as? Object, group["Type"] as? String == "linked",
                      var current = group["Linked"] as? Object, var fields = current["Content"] as? Object
                else { throw Failure.unsupported }
                fields["Choices"] = choices
                fields["Shuffle"] = content["Shuffle"]
                // Restore the original shuffle interval when going back to Apple's rotation.
                if let old = content["EncodedOptionValues"] as? Data,
                   let new = fields["EncodedOptionValues"] as? Data, old != new,
                   let originalOptions = try? decode(old),
                   let originalValues = originalOptions["values"] as? Object,
                   var options = try? decode(new), var values = options["values"] as? Object {
                    values["aerialShuffleFrequency"] = originalValues["aerialShuffleFrequency"]
                    options["values"] = values
                    fields["EncodedOptionValues"] = NSDictionary(dictionary: options).isEqual(to: originalOptions)
                        ? old : try encode(options)
                } else {
                    fields["EncodedOptionValues"] = content["EncodedOptionValues"]
                }
                current["Content"] = fields
                current["LastSet"] = linked["LastSet"]
                current["LastUse"] = linked["LastUse"]
                group["Linked"] = current
                store[key] = group
            }
            let after = NSDictionary(dictionary: store).isEqual(to: original)
                ? snapshot.original : try encode(store)
            try activate(after, replacing: before, refresh: refresh)
        }
        try fm.removeItem(at: backup)
    }

    private func decode(_ data: Data) throws -> Object {
        guard let result = try PropertyListSerialization.propertyList(from: data, format: nil) as? Object
        else { throw Failure.unsupported }
        return result
    }

    private func encode(_ object: Object) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
    }

    private func assetID(in store: Object, group key: String) -> String? {
        guard let group = store[key] as? Object, group["Type"] as? String == "linked",
              let linked = group["Linked"] as? Object, let content = linked["Content"] as? Object,
              let choices = content["Choices"] as? [Object], choices.count == 1,
              choices[0]["Provider"] as? String == "com.apple.wallpaper.choice.aerials",
              let data = choices[0]["Configuration"] as? Data,
              let configuration = try? decode(data)
        else { return nil }
        return configuration["assetID"] as? String
    }

    private func update(_ store: inout Object, group key: String, id: String, date: Date) throws {
        guard var group = store[key] as? Object,
              var linked = group["Linked"] as? Object,
              var content = linked["Content"] as? Object,
              var choices = content["Choices"] as? [Object], choices.count == 1,
              let data = choices[0]["Configuration"] as? Data else { throw Failure.unsupported }
        var configuration = try decode(data)
        configuration["assetID"] = id
        choices[0]["Configuration"] = try encode(configuration)
        content["Choices"] = choices
        linked["Content"] = content
        linked["LastSet"] = date
        linked["LastUse"] = date
        group["Linked"] = linked
        store[key] = group
    }

    private func matches(_ current: Object, snapshot: Snapshot) -> Bool {
        guard let applied = try? decode(snapshot.applied) else { return false }
        return groups.allSatisfy { key in
            guard let expected = assetID(in: applied, group: key) else { return true }
            return assetID(in: current, group: key) == expected
        }
    }

    private func readSnapshot() throws -> Snapshot? {
        guard hasBackup else { return nil }
        do {
            let attributes = try fm.attributesOfItem(atPath: backup.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw Failure.damagedBackup }
            let snapshot = try PropertyListDecoder().decode(Snapshot.self, from: Data(contentsOf: backup))
            guard assetID(in: try decode(snapshot.original), group: groups[0]) != nil,
                  assetID(in: try decode(snapshot.applied), group: groups[0]) != nil
            else { throw Failure.damagedBackup }
            return snapshot
        } catch { throw Failure.damagedBackup }
    }

    private func save(_ snapshot: Snapshot) throws {
        try fm.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try PropertyListEncoder().encode(snapshot).write(to: backup, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
    }

    private func readIndex() throws -> Data {
        let attrs = try fm.attributesOfItem(atPath: index.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular else { throw Failure.unsupported }
        return try Data(contentsOf: index)
    }

    private func replaceIndex(_ bytes: Data, whenCurrent expected: Data) throws {
        // Staging on the same volume preserves permissions and the store's extended attributes.
        let temp = index.deletingLastPathComponent().appendingPathComponent(".aerialmix-\(UUID().uuidString)")
        try fm.copyItem(at: index, to: temp)
        defer { try? fm.removeItem(at: temp) }
        let file = try FileHandle(forWritingTo: temp)
        do {
            try file.truncate(atOffset: 0)
            try file.write(contentsOf: bytes)
            try file.synchronize()
            try file.close()
        } catch {
            try? file.close()
            throw error
        }
        guard try readIndex() == expected else { throw Failure.concurrentChange }
        if rename(temp.path, index.path) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func activate(_ after: Data, replacing before: Data, refresh: Bool = true) throws {
        try replaceIndex(after, whenCurrent: before)
        do {
            if refresh { try reload() }
            let current = try decode(readIndex())
            let expected = try decode(after)
            guard assetID(in: current, group: groups[0]) == assetID(in: expected, group: groups[0])
            else { throw Failure.concurrentChange }
        } catch {
            if let latest = try? readIndex(), latest == after {
                try replaceIndex(before, whenCurrent: after)
                if refresh { try? reload() }
            }
            throw error
        }
    }

    private static func reloadServices() throws {
        // The extension caches entries.json. Limit SIGTERM to the two named processes
        // owned by this user. macOS launches replacements. Never quit System Settings.
        for name in ["WallpaperAerialsExtension", "WallpaperAgent"] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            p.arguments = ["-TERM", "-x", "-U", String(getuid()), name]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            guard p.terminationReason == .exit,
                  p.terminationStatus == 0 || (name == "WallpaperAerialsExtension" && p.terminationStatus == 1)
            else { throw Failure.reloadFailed }
        }
    }
}
