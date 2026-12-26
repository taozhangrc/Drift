import Foundation

/// Uses a throwaway manifest, fake movie bytes and sandboxed directories.
/// Does not read, alter or reload the user's wallpaper settings.
enum CatalogRegression {
    typealias Item = [String: Any]
    typealias Video = AerialCatalog.Video
    static func expect(_ condition: Bool, _ label: String) {
        precondition(condition, label)
        print("✓", label)
    }

    static func refuses(_ label: String, _ work: () throws -> Void) {
        do { try work(); preconditionFailure(label) }
        catch { print("✓", label) }
    }

    static func run(in root: URL) throws {
        let fm = FileManager.default
        let dir = root.appendingPathComponent("aerials/manifest")
        let manifest = dir.appendingPathComponent("entries.json")
        let bundled = root.appendingPathComponent("built-in.json")
        let catalog = AerialCatalog(root: root, bundledManifest: bundled)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        func video(_ name: String) throws -> Video {
            let id = UUID().uuidString
            let item = Video(id: id, title: name, movie: root.appendingPathComponent(id + ".mov"),
                             thumbnail: root.appendingPathComponent(id + ".png"))
            try Data("video-\(name)".utf8).write(to: item.movie)
            try Data("preview-\(name)".utf8).write(to: item.thumbnail)
            return item
        }
        func deployed(_ item: Video) -> URL {
            root.appendingPathComponent("aerials/videos/\(item.id).mov")
        }
        func read() throws -> Item {
            try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as! Item
        }

        let built = try video("Apple"), a = try video("海边"), b = try video("山间")
        let apple: Item = ["id": built.id, "url-4K-SDR-240FPS": "https://sylvan.apple.com/sample.mov",
                           "localizedNameKey": "SAMPLE_NAME", "accessibilityLabel": "Coastline"]
        let original: Item = ["version": 1, "categories": [], "assets": [apple], "custom": "unrelated"]
        let data = try JSONSerialization.data(withJSONObject: original)
        try data.write(to: manifest)
        var newer = original
        newer["version"] = 3
        newer["assets"] = [apple, ["id": UUID().uuidString, "url-4K-SDR-240FPS": "https://sylvan.apple.com/new.mov"]]
        try JSONSerialization.data(withJSONObject: newer).write(to: bundled)
        try fm.createDirectory(at: deployed(built).deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: built.movie, to: deployed(built))
        try expect(catalog.downloaded().first?.title == "Coastline", "use Apple's accessible title without translations")
        let localization = dir.appendingPathComponent("TVIdleScreenStrings.bundle/Contents/Resources/Localizable.nocache.loctable")
        try fm.createDirectory(at: localization.deletingLastPathComponent(), withIntermediateDirectories: true)
        let names = ["zh_CN": ["SAMPLE_NAME": "海岸日出"], "en": ["SAMPLE_NAME": "Coastal Sunrise"]]
        try PropertyListSerialization.data(fromPropertyList: names, format: .binary, options: 0).write(to: localization)
        try expect(catalog.downloaded().first?.title == (L10n.isChinese ? "海岸日出" : "Coastal Sunrise"),
                   "prefer localized Apple titles")
        try expect(!catalog.sync([]), "empty library leaves the manifest untouched")
        try expect(catalog.sync([a,b]), "publish")
        let published = try read()
        let group = (published["categories"] as? [Item])?.first { ($0["id"] as? String) == AerialCatalog.categoryID }
        let groupTitle = L10n.isChinese ? "Drift · 我的视频" : "Drift · My Videos"
        let childTitle = L10n.isChinese ? "我的视频" : "My Videos"
        let child = (group?["subcategories"] as? [Item])?.first
        expect(group?["localizedNameKey"] as? String == groupTitle &&
               child?["localizedNameKey"] as? String == childTitle &&
               group?["localizedDescriptionKey"] as? String == "Drift", "publish Drift label under the existing category ID")
        let personal = (published["assets"] as? [Item] ?? []).filter { ($0["categories"] as? [String]) == [AerialCatalog.categoryID] }
        expect(personal.compactMap { $0["localizedNameKey"] as? String } == [a.title, b.title],
               "keep personal video titles in their original language")
        expect(personal.count == 2 && personal.allSatisfy { $0["includeInShuffle"] as? Bool == false },
               "do not change Apple's shuffle pool")
        try expect((published["version"] as? Int) == 3 && (published["assets"] as? [Item])?.count == 4 &&
                   catalog.downloaded().map(\.id) == [built.id], "use bundled version, identify local Apple media")
        try expect(!catalog.sync([a,b]), "idempotent publish")
        // Refuse a write to the throwaway manifest after the media transaction starts.
        let beforeFailure = try Data(contentsOf: manifest)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        if !fm.isWritableFile(atPath: dir.path) {
            refuses("manifest cannot be changed while read-only") { try catalog.sync([b]) }
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        try expect(Data(contentsOf: manifest) == beforeFailure && Data(contentsOf: deployed(a)) == Data(contentsOf: a.movie)
                   && !catalog.sync([a,b]), "rollback keeps previous files and catalog")
        try fm.removeItem(at: deployed(a))
        try expect(catalog.sync([a,b]), "replace missing app copy")
        try expect(catalog.sync([b]), "remove representative and refresh group cover")
        try expect(!catalog.sync([b]) && !fm.fileExists(atPath: deployed(a).path), "retire owned media only")
        try data.write(to: manifest, options: .atomic)
        try expect(catalog.sync([b]), "re-publish when system overwrites the manifest")
        try expect(catalog.sync([]) && Data(contentsOf: manifest) == data, "byte-for-byte restoration")
        refuses("Apple ID cannot be replaced") { try catalog.sync([built]) }
        let foreign = Data("unrelated".utf8)
        try foreign.write(to: deployed(a))
        refuses("untagged local file cannot be replaced") { try catalog.sync([a]) }
        try expect(Data(contentsOf: deployed(a)) == foreign && Data(contentsOf: manifest) == data, "preserve collision")
        try catalog.sync([b])
        var changed = try read()
        changed["other"] = "later addition"
        try JSONSerialization.data(withJSONObject: changed).write(to: manifest)
        try expect(catalog.sync([]) && read()["other"] as? String == "later addition", "preserve unrelated edits")
        try expect(Data(contentsOf: deployed(built)) == Data(contentsOf: built.movie), "Apple movie unchanged")
    }
}
