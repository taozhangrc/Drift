import Foundation
import CoreGraphics
import Darwin

/// macOS can pair one Aerial with both surfaces, or use a photo for Desktop and an Aerial for Idle.
/// Keep the original file as a single recovery point across all scheduled changes.
struct WallpaperSwitch {
    enum Failure: LocalizedError, Equatable {
        case invalidAsset, invalidImage, unsupported, externalChange, noBackup, damagedBackup, reloadFailed, concurrentChange

        var errorDescription: String? {
            switch self {
            case .invalidAsset: return L("wallpaper.invalidAsset")
            case .invalidImage: return L("wallpaper.invalidImage")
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

    init(backupDirectory: URL, forLockTransition: Bool = false) {
        self.init(backupDirectory: backupDirectory, root: AerialCatalog.defaultRoot,
                  reload: { try Self.reloadServices(catalogChanged: !forLockTransition) })
    }

    init(backupDirectory: URL, root: URL, reload: @escaping () throws -> Void) {
        self.index = root.appendingPathComponent("Store/Index.plist")
        self.liveMovies = root.standardizedFileURL.path == AerialCatalog.defaultRoot.standardizedFileURL.path
            ? root.appendingPathComponent("aerials/videos") : nil
        self.backup = backupDirectory.appendingPathComponent("WallpaperSwitch.plist")
        self.reload = reload
    }

    var hasBackup: Bool { fm.fileExists(atPath: backup.path) }

    func currentAssetID() throws -> String? {
        let object = try layout(readIndex())
        return assetID(in: object, group: groups[0])
    }

    func currentDesktopImage() throws -> URL? {
        selection(in: try layout(readIndex()), group: groups[0])?.image
    }

    /// The overlay belongs only on a linked Aerial selected through Drift.
    func managedLinkedID() throws -> String? {
        guard let snapshot = try readSnapshot() else { return nil }
        let store = try decode(readIndex())
        guard matches(store, snapshot: snapshot),
              let pair = selection(in: store, group: groups[0]), pair.image == nil,
              UUID(uuidString: pair.id) != nil,
              (store["Spaces"] as? Object)?.isEmpty != false,
              (store["Displays"] as? Object)?.isEmpty != false else { return nil }
        return pair.id
    }

    /// Only request playback for a complete, unchanged pair created by Drift.
    /// A user's new desktop or screen saver choice always takes precedence.
    func canPlayOnLock(libraryRoot: URL) -> Bool {
        guard let current = try? layout(readIndex()) else { return false }
        return canPlayOnLock(current, libraryRoot: libraryRoot)
    }

    private func canPlayOnLock(_ current: Object, libraryRoot: URL) -> Bool {
        struct SavedSettings: Decodable { let desktop: DesktopPlan; let smoothDesktop: Bool? }
        guard let snapshot = try? readSnapshot(),
              matches(current, snapshot: snapshot),
              let pair = selection(in: current, group: groups[0]), let image = pair.image,
              UUID(uuidString: pair.id) != nil,
              let data = try? Data(contentsOf: libraryRoot.appendingPathComponent("Library.json")),
              let settings = try? JSONDecoder().decode(SavedSettings.self, from: data), settings.smoothDesktop != true,
              let name = settings.desktop.image(for: pair.id), name == image.lastPathComponent,
              UUID(uuidString: image.deletingPathExtension().lastPathComponent) != nil,
              image == libraryRoot.appendingPathComponent("DesktopImages").appendingPathComponent(name).standardizedFileURL
        else { return false }

        let movie = index.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("aerials/videos/\(pair.id).mov")
        return [image, movie].allSatisfy { url in
            guard let attributes = try? fm.attributesOfItem(atPath: url.path) else { return false }
            return attributes[.type] as? FileAttributeType == .typeRegular &&
                (attributes[.size] as? NSNumber)?.int64Value ?? 0 > 0
        }
    }

    static func sessionLocked() -> Bool? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session["kCGSSessionOnConsoleKey"] as? Bool == true,
              (session["kCGSSessionUserIDKey"] as? NSNumber)?.uint32Value == getuid() else { return nil }
        return session["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    private var lockRecord: URL { backup.deletingLastPathComponent().appendingPathComponent("LockTransition.plist") }

    var hasPendingUnlock: Bool { fm.fileExists(atPath: lockRecord.path) }

    /// Direct locking presents the desktop provider. Temporarily attach the same
    /// Aerial to both surfaces, leaving the normal restore point untouched.
    /// The record is written first so a new process can finish after an interruption.
    @discardableResult
    func transitionForLock(_ locked: Bool, libraryRoot: URL,
                           applyImage: ((URL) throws -> Void)? = nil,
                           stillCurrent: () -> Bool = { true }) throws -> Bool {
        guard locked || hasPendingUnlock, hasBackup, stillCurrent() else { return false }
        let fd = open(backup.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else { throw Failure.damagedBackup }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure.concurrentChange }
        let before = try readIndex()
        var store = try layout(before)
        if locked {
            guard canPlayOnLock(store, libraryRoot: libraryRoot),
                  let pair = selection(in: store, group: groups[0]), pair.image != nil else { return false }
            let normal = (try decode(before)[groups[0]] as? Object)?["Type"] as? String == "idle"
                ? try encode(store) : before
            for key in groups where selection(in: store, group: key) != nil {
                guard selection(in: store, group: key) == pair else { return false }
                try update(&store, group: key, id: pair.id, image: nil, date: Date())
            }
            let after = try encode(store)
            guard stillCurrent() else { return false }
            let record = Snapshot(original: normal, applied: after)
            try PropertyListEncoder().encode(record).write(to: lockRecord, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lockRecord.path)
            do {
                guard stillCurrent() else { try fm.removeItem(at: lockRecord); return false }
                try activate(after, replacing: before, stillCurrent: stillCurrent)
            } catch {
                if (try? readIndex()) == before { try? fm.removeItem(at: lockRecord) }
                throw error
            }
        } else {
            guard hasPendingUnlock else { return false }
            let record = try PropertyListDecoder().decode(Snapshot.self, from: Data(contentsOf: lockRecord))
            let prior = try decode(record.original)
            guard let baseline = try readSnapshot(), matches(prior, snapshot: baseline),
                  let pair = selection(in: prior, group: groups[0]), let image = pair.image,
                  selection(in: store, group: groups[0]) == Selection(id: pair.id, image: nil),
                  matches(store, snapshot: record) else {
                // The user has set another background or already restored the pair.
                try fm.removeItem(at: lockRecord)
                return false
            }
            guard fm.fileExists(atPath: image.path) else { throw Failure.invalidImage }
            for key in groups where selection(in: prior, group: key) == pair {
                guard var current = store[key] as? Object, let old = prior[key] as? Object
                else { throw Failure.unsupported }
                for field in ["Type", "Linked", "Desktop", "Idle"] { current[field] = old[field] }
                store[key] = current
            }
            let after = NSDictionary(dictionary: store).isEqual(to: prior) ? record.original : try encode(store)
            guard stillCurrent() else { return false }
            if let applyImage, (store["Spaces"] as? Object)?.isEmpty == true,
               (store["Displays"] as? Object)?.isEmpty == true,
               groups.allSatisfy({ selection(in: prior, group: $0) == pair }) {
                // The system crossfades the photo without restarting the renderer.
                // It writes the per-Space layout asynchronously after the call.
                guard try readIndex() == before else { throw Failure.concurrentChange }
                do {
                    try applyImage(image)
                    for _ in 0..<24 {
                        let current = try layout(readIndex())
                        if matches(current, expected: prior) {
                            try fm.removeItem(at: lockRecord)
                            return true
                        }
                        guard stillCurrent() else { return false }
                        Thread.sleep(forTimeInterval: 0.025)
                    }
                } catch {
                    // A failed native call can fall back only on an unchanged store.
                    guard try readIndex() == before else { throw error }
                }
                guard stillCurrent(), try readIndex() == before else { throw Failure.concurrentChange }
            }
            try activate(after, replacing: before, stillCurrent: stillCurrent)
            try fm.removeItem(at: lockRecord)
        }
        return true
    }

    /// macOS retains the file URL. A restored layout or another Space may still need the file.
    func referencesDesktopImage(_ url: URL) throws -> Bool {
        func contains(_ object: Any) throws -> Bool {
            if let fields = object as? Object {
                if fields["Provider"] as? String == Self.imageProvider {
                    guard let image = imageURL(in: fields) else { throw Failure.unsupported }
                    if image.standardizedFileURL == url.standardizedFileURL ||
                        image.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() { return true }
                    if let a = try? fm.attributesOfItem(atPath: image.path),
                       let b = try? fm.attributesOfItem(atPath: url.path),
                       let inode = a[.systemFileNumber] as? NSNumber,
                       let device = a[.systemNumber] as? NSNumber,
                       inode == b[.systemFileNumber] as? NSNumber,
                       device == b[.systemNumber] as? NSNumber { return true }
                }
                for value in fields.values where try contains(value) { return true }
            } else if let array = object as? [Any] {
                for value in array where try contains(value) { return true }
            }
            return false
        }
        if try contains(decode(readIndex())) { return true }
        if let backup = try readSnapshot() { return try contains(decode(backup.original)) }
        return false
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

    func select(assetID: String, desktopImage: URL? = nil, allowManualOverride: Bool = false,
                expectedCurrentID: String? = nil, commit: () throws -> Void = {}) throws {
        let before = try readIndex()
        var store = try layout(before)
        guard let active = selection(in: store, group: groups[0]) else { throw Failure.unsupported }
        if let expectedCurrentID, expectedCurrentID != active.id { throw Failure.externalChange }
        // An existing system shuffle can be retained when only the desktop changes.
        let shuffle = assetID.hasPrefix("shuffle-") && active.id == assetID
        guard UUID(uuidString: assetID) != nil || shuffle else { throw Failure.invalidAsset }
        if let image = desktopImage {
            guard image.isFileURL, let attrs = try? fm.attributesOfItem(atPath: image.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  (attrs[.size] as? NSNumber)?.int64Value ?? 0 > 0 else { throw Failure.invalidImage }
        }
        if let liveMovies, !shuffle {
            let movie = liveMovies.appendingPathComponent(assetID + ".mov")
            guard let values = try? movie.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, (values.fileSize ?? 0) > 0 else { throw Failure.invalidAsset }
        }
        let previous = try readSnapshot()
        var original = previous?.original ?? before
        if let previous, !matches(store, snapshot: previous) {
            guard allowManualOverride else { throw Failure.externalChange }
            original = before
        }

        // Do not flatten independent per-space, per-monitor or screen saver layouts.
        let now = Date()
        for key in groups where self.assetID(in: store, group: key) != nil {
            try update(&store, group: key, id: assetID, image: desktopImage, date: now)
        }
        let after = try encode(store)
        let snapshot = Snapshot(original: original, applied: after)
        try save(snapshot)
        do {
            try activate(after, replacing: before, commit: commit)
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

    func restore(allowManualOverride: Bool = false, refresh: Bool = true,
                 commit: () throws -> Void = {}) throws {
        guard let snapshot = try readSnapshot() else { throw Failure.noBackup }
        let before = try readIndex()
        var store = try layout(before)
        let original = try decode(snapshot.original)
        if before != snapshot.original {
            guard allowManualOverride || matches(store, snapshot: snapshot) else { throw Failure.externalChange }
            // Restore both native surfaces together without touching other Spaces or displays.
            for key in groups where assetID(in: original, group: key) != nil {
                guard let prior = original[key] as? Object, var current = store[key] as? Object,
                      selection(in: store, group: key) != nil else { throw Failure.unsupported }
                let priorKey = prior["Type"] as? String == "linked" ? "Linked" : "Idle"
                let currentKey = current["Type"] as? String == "linked" ? "Linked" : "Idle"
                guard var priorVideo = prior[priorKey] as? Object, var fields = priorVideo["Content"] as? Object,
                      let live = current[currentKey] as? Object, let liveFields = live["Content"] as? Object
                else { throw Failure.unsupported }
                // Preserve changes to unrelated display options, but recover Apple's shuffle interval.
                if let old = fields["EncodedOptionValues"] as? Data,
                   let new = liveFields["EncodedOptionValues"] as? Data, old != new,
                   let originalOptions = try? decode(old),
                   let originalValues = originalOptions["values"] as? Object,
                   var options = try? decode(new), var values = options["values"] as? Object {
                    values["aerialShuffleFrequency"] = originalValues["aerialShuffleFrequency"]
                    options["values"] = values
                    fields["EncodedOptionValues"] = NSDictionary(dictionary: options).isEqual(to: originalOptions)
                        ? old : try encode(options)
                }
                priorVideo["Content"] = fields
                for name in ["Type", "Linked", "Idle", "Desktop"] { current[name] = prior[name] }
                current[priorKey] = priorVideo
                store[key] = current
            }
            let after = NSDictionary(dictionary: store).isEqual(to: original)
                ? snapshot.original : try encode(store)
            try activate(after, replacing: before, refresh: refresh, commit: commit)
        } else {
            try commit()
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

    private static let imageProvider = "com.apple.wallpaper.choice.image"
    private struct Selection: Equatable {
        let id: String
        let image: URL?
    }

    /// NSWorkspace keeps the Aerial as the default and stores its photo in
    /// the active Space. Only fold the single-display layout produced for the
    /// exact saved pair. Never discard independent Spaces or monitor settings.
    private func layout(_ bytes: Data) throws -> Object {
        var store = try decode(bytes)
        guard let all = store[groups[0]] as? Object, all["Type"] as? String == "idle",
              Set(all.keys) == ["Type", "Idle"],
              let displays = store["Displays"] as? Object,
              let spaces = store["Spaces"] as? Object, spaces.count == 1,
              let space = spaces[""] as? Object, Set(space.keys) == ["Default", "Displays"],
              let monitors = space["Displays"] as? Object, monitors.count == 1,
              let monitor = monitors.keys.first, UUID(uuidString: monitor) != nil,
              let saved = try readSnapshot(), let applied = try? decode(saved.applied),
              let pair = selection(in: applied, group: groups[0]), pair.image != nil,
              selection(in: applied, group: groups[1]) == pair,
              selection(in: space, group: "Default") == pair,
              selection(in: monitors, group: monitor) == pair,
              let system = selection(in: store, group: groups[1]),
              system == pair || system == Selection(id: pair.id, image: nil),
              let entry = space["Default"] as? Object,
              let idle = all["Idle"] as? Object else { return store }
        // On the next direct lock macOS may mirror the same pair into
        // SystemDefault and Displays before delivering the lock event.
        guard displays.isEmpty || (displays.count == 1 && selection(in: displays, group: monitor) == pair)
        else { return store }
        var combined = entry
        combined["Idle"] = idle
        guard selection(in: ["pair": combined], group: "pair") == pair else { return store }
        store[groups[0]] = combined
        if system.image == nil { store[groups[1]] = applied[groups[1]] }
        store["Spaces"] = Object()
        store["Displays"] = Object()
        return store
    }

    private func choice(_ entry: Any?) -> Object? {
        guard let entry = entry as? Object, let content = entry["Content"] as? Object,
              let choices = content["Choices"] as? [Object], choices.count == 1 else { return nil }
        return choices.first
    }

    private func imageURL(in choice: Object) -> URL? {
        guard choice["Provider"] as? String == Self.imageProvider,
              let bytes = choice["Configuration"] as? Data, let data = try? decode(bytes),
              data["type"] as? String == "imageFile", let url = data["url"] as? Object,
              let relative = url["relative"] as? String, let image = URL(string: relative),
              image.isFileURL, image.host?.isEmpty != false else { return nil }
        return image.standardizedFileURL
    }

    private func selection(in store: Object, group key: String) -> Selection? {
        guard let group = store[key] as? Object, let type = group["Type"] as? String else { return nil }
        var image: URL?
        if type == "individual" {
            guard let desktop = choice(group["Desktop"]), let url = imageURL(in: desktop) else { return nil }
            image = url
        } else if type != "linked" { return nil }
        guard let entry = choice(group[type == "linked" ? "Linked" : "Idle"]),
              entry["Provider"] as? String == "com.apple.wallpaper.choice.aerials",
              let data = entry["Configuration"] as? Data,
              let id = (try? decode(data))?["assetID"] as? String else { return nil }
        return Selection(id: id, image: image)
    }

    private func assetID(in store: Object, group key: String) -> String? {
        selection(in: store, group: key)?.id
    }

    private func update(_ store: inout Object, group key: String, id: String, image: URL?, date: Date) throws {
        guard var group = store[key] as? Object,
              var video = group[group["Type"] as? String == "linked" ? "Linked" : "Idle"] as? Object,
              var content = video["Content"] as? Object, var entry = choice(video),
              let data = entry["Configuration"] as? Data else { throw Failure.unsupported }
        var configuration = try decode(data)
        configuration["assetID"] = id
        entry["Configuration"] = try encode(configuration)
        content["Choices"] = [entry]
        video["Content"] = content
        video["LastSet"] = date
        video["LastUse"] = date
        if let image {
            group["Type"] = "individual"
            group["Linked"] = nil
            group["Idle"] = video
            if selection(in: store, group: key)?.image != image.standardizedFileURL {
                group["Desktop"] = try photo(image, options: content["EncodedOptionValues"] as? Data, date: date)
            }
        } else {
            group["Type"] = "linked"
            group["Desktop"] = nil
            group["Idle"] = nil
            group["Linked"] = video
        }
        store[key] = group
    }

    private func photo(_ image: URL, options: Data?, date: Date) throws -> Object {
        // This is the file URL representation emitted by NSWorkspace.setDesktopImageURL on macOS 27.
        let configuration = try encode(["type": "imageFile", "url": ["relative": image.standardizedFileURL.absoluteString]])
        let entry: Object = ["Provider": Self.imageProvider, "Files": [String](), "Configuration": configuration]
        var values: Object = ["placement": ["picker": ["_0": ["id": "Crop"]]]]
        if let options, let original = try? decode(options)["values"] as? Object {
            values["color"] = original["color"]
        }
        let content: Object = ["Choices": [entry], "Shuffle": "$null",
                               "EncodedOptionValues": try encode(["values": values])]
        return ["Content": content, "LastSet": date, "LastUse": date]
    }

    private func matches(_ current: Object, snapshot: Snapshot) -> Bool {
        guard let applied = try? decode(snapshot.applied) else { return false }
        return matches(current, expected: applied)
    }

    private func matches(_ current: Object, expected: Object) -> Bool {
        groups.allSatisfy { key in
            guard let target = selection(in: expected, group: key) else { return true }
            return selection(in: current, group: key) == target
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

    private func replaceIndex(_ bytes: Data, whenCurrent expected: Data, stillCurrent: () -> Bool = { true }) throws {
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
        guard try readIndex() == expected, stillCurrent() else { throw Failure.concurrentChange }
        if rename(temp.path, index.path) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func activate(_ after: Data, replacing before: Data, refresh: Bool = true,
                          stillCurrent: () -> Bool = { true }, commit: () throws -> Void = {}) throws {
        try replaceIndex(after, whenCurrent: before, stillCurrent: stillCurrent)
        do {
            if refresh { try reload() }
            let current = try decode(readIndex())
            let expected = try decode(after)
            guard matches(current, expected: expected) else { throw Failure.concurrentChange }
            try commit()
        } catch {
            if let latest = try? readIndex(), latest == after {
                try replaceIndex(before, whenCurrent: after)
                if refresh { try? reload() }
            }
            throw error
        }
    }

    private static func reloadServices(catalogChanged: Bool) throws {
        // The extension caches entries.json. Limit SIGTERM to the two named processes
        // owned by this user. macOS launches replacements. Never quit System Settings.
        let services = catalogChanged ? ["WallpaperAerialsExtension", "WallpaperAgent"] : ["WallpaperAgent"]
        for name in services {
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
