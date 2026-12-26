import Foundation

/// This fixture contains no real wallpaper paths, videos, or service operations.
enum WallpaperRegression {
    typealias Object = [String: Any]
    typealias Failure = WallpaperSwitch.Failure

    struct TestFailure: Error, CustomStringConvertible {
        var description: String
        init(_ detail: String, line: Int = #line) { description = "Line \(line) — \(detail)" }
    }

    static func check(_ success: Bool, _ line: Int = #line) throws {
        guard success else { throw TestFailure("check failed", line: line) }
    }

    static func expect(_ error: Failure, _ line: Int = #line, _ action: () throws -> Void) throws {
        do {
            try action()
            throw TestFailure("expected \(error)", line: line)
        } catch let actual as Failure where error == actual {}
    }

    static func encode(_ object: Object) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
    }

    static func decode(_ data: Data) throws -> Object {
        guard let object = try PropertyListSerialization.propertyList(from: data, format: nil) as? Object
        else { throw TestFailure("expected property list dictionary") }
        return object
    }

    static func choice(_ id: String) throws -> Object {
        ["Provider": "com.apple.wallpaper.choice.aerials",
         "Configuration": try encode(["assetID": id]), "Files": [String]()]
    }

    static func fixture() throws -> Data {
        let options = try encode(["values": [
            "aerialShuffleFrequency": ["picker": ["_0": ["id": "shuffle_every_12_hours"]]],
            "aerialVariant": ["picker": ["_0": ["id": "automatic"]]]
        ]])
        let fields: Object = ["Choices": [try choice("shuffle-all-aerials")],
                              "Shuffle": "$null", "EncodedOptionValues": options]
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let linked: Object = ["Content": fields, "LastSet": start, "LastUse": start]
        let group: Object = ["Type": "linked", "Linked": linked]
        return try encode(["AllSpacesAndDisplays": group, "SystemDefault": group,
                           "Displays": Object(), "Spaces": Object()])
    }

    static func run(in root: URL) throws {
        let fm = FileManager.default
        let store = root.appendingPathComponent("Store/Index.plist")
        let backups = root.appendingPathComponent("Original")
        let backup = backups.appendingPathComponent("WallpaperSwitch.plist")
        try fm.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: false)
        let before = try fixture()
        try before.write(to: store)
        let first = UUID().uuidString, second = UUID().uuidString
        var callbacks = 0
        var failReload = false
        let wall = WallpaperSwitch(backupDirectory: backups, root: root) {
            callbacks += 1
            if failReload { throw Failure.reloadFailed }
        }

        try check(wall.currentAssetID() == "shuffle-all-aerials")
        try check(!wall.hasBackup)
        try expect(.noBackup) { try wall.restore() }
        try expect(.invalidAsset) { try wall.select(assetID: "missing") }
        try wall.select(assetID: first)
        try check(wall.currentAssetID() == first && wall.hasBackup && callbacks == 1)
        let saved = try Data(contentsOf: store)
        try check(wall.referencedAssetIDs() == [first])
        try check(wall.referencedAssetIDs(includingOriginal: true) == [first, "shuffle-all-aerials"])
        try wall.select(assetID: first)
        try check(callbacks == 2)
        try wall.select(assetID: second)
        try check(wall.currentAssetID() == second)
        try wall.restore(refresh: false)
        try check(!wall.hasBackup && callbacks == 3)
        try check(Data(contentsOf: store) == before)
        try wall.refresh()
        try check(callbacks == 4)

        // Failed first apply, subsequent apply, and restore must all roll back safely.
        failReload = true
        try expect(.reloadFailed) { try wall.select(assetID: first) }
        try check(!wall.hasBackup)
        try check(Data(contentsOf: store) == before)
        failReload = false
        try wall.select(assetID: first)
        let prior = try Data(contentsOf: store)
        failReload = true
        try expect(.reloadFailed) { try wall.select(assetID: second) }
        try check(Data(contentsOf: store) == prior)
        try expect(.reloadFailed) { try wall.restore() }
        try check(Data(contentsOf: store) == prior)
        try check(wall.hasBackup)
        failReload = false
        try wall.restore()
        try check(Data(contentsOf: store) == before)

        // Preserve independent displays and unrelated edits across multiple changes.
        try wall.select(assetID: first)
        var changed = try decode(Data(contentsOf: store))
        changed["UnrelatedSetting"] = "retained"
        changed["Spaces"] = ["room": ["Idle": ["Choices": [try choice(second)]]]]
        try encode(changed).write(to: store)
        try check(wall.referencedAssetIDs() == [first, second])
        try wall.select(assetID: second)
        try wall.restore()
        try check(decode(Data(contentsOf: store))["UnrelatedSetting"] as? String == "retained")
        try check(wall.referencedAssetIDs() == [second, "shuffle-all-aerials"])

        // A manual change stops unattended writes. An explicit selection establishes
        // a fresh restore point. An explicit restore can also target the old point.
        try before.write(to: store)
        try wall.select(assetID: second)
        try saved.write(to: store)
        try expect(.externalChange) { try wall.select(assetID: second) }
        try expect(.externalChange) { try wall.restore() }
        try check(Data(contentsOf: store) == saved)
        try wall.select(assetID: second, allowManualOverride: true)
        try wall.restore()
        try check(Data(contentsOf: store) == saved)
        try before.write(to: store)
        try wall.select(assetID: second)
        try saved.write(to: store)
        try wall.restore(allowManualOverride: true)
        try check(wall.currentAssetID() == "shuffle-all-aerials")

        // A concurrent writer wins. A corrupt backup blocks any further writes.
        let competing = WallpaperSwitch(backupDirectory: backups, root: root) {
            try saved.write(to: store)
        }
        try expect(.concurrentChange) { try competing.select(assetID: second) }
        try check(Data(contentsOf: store) == saved)
        try wall.select(assetID: second, allowManualOverride: true)
        try Data("corrupted".utf8).write(to: backup)
        try expect(.damagedBackup) { try wall.select(assetID: first) }
        try expect(.damagedBackup) { try wall.restore() }
        try check(wall.currentAssetID() == second)
        print("PASS — simulated Aerial selection, schedule restore, edits, rollback and conflict handling")
    }
}
