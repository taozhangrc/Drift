import Foundation

typealias Clip = AerialCatalog.Video

/// The GUI serializes all wallpaper operations. The same engine can be tested against a private fixture.
struct Engine {
    let library: Library
    let catalog: AerialCatalog
    let wallpaper: WallpaperSwitch

    init(library: Library = Library(), catalog: AerialCatalog = AerialCatalog(), wallpaper: WallpaperSwitch? = nil) {
        self.library = library
        self.catalog = catalog
        self.wallpaper = wallpaper ?? WallpaperSwitch(backupDirectory: library.backup)
    }

    private func published(_ file: CollectionFile) -> [Clip] {
        file.published ? file.items.map(library.video) : []
    }

    func publish(_ old: CollectionFile) throws -> CollectionFile {
        var file = old
        file.published = !file.items.isEmpty
        let changed = try catalog.sync(published(file))
        do {
            try library.save(file)
        } catch {
            try? revert(old)
            throw error
        }
        if changed { try wallpaper.refresh() }
        return file
    }

    private func revert(_ old: CollectionFile) throws {
        if try catalog.sync(published(old)) { try wallpaper.refresh() }
    }

    func choose(_ file: CollectionFile, id: String, forRotation: Bool, explicit: Bool,
                at now: Date = Date()) throws -> CollectionFile {
        let current = try wallpaper.currentAssetID()
        if !explicit {
            guard file.rotation.enabled, wallpaper.hasBackup, let last = file.rotation.last,
                  current == last else { throw MixError("检测到系统墙纸已变化，Drift 已暂停轮换。") }
        }
        var next = file
        let personal = file.items.contains { $0.id == id }
        if personal { next.published = true }
        if next.published {
            try catalog.sync(published(next))
        }
        if forRotation { next.rotation.applied(id, at: now) }
        else { next.rotation.pause(); next.rotation.last = id }
        do {
            try wallpaper.select(assetID: id, allowManualOverride: explicit)
        } catch {
            if !file.published && next.published { try? revert(file) }
            throw error
        }
        try library.save(next)
        return next
    }

    func remove(_ old: CollectionFile, id: String) throws -> CollectionFile {
        guard let item = old.items.first(where: { $0.id == id }), UUID(uuidString: id)?.uuidString == id else {
            throw MixError("只能移除 Drift 导入的副本。")
        }
        guard try !wallpaper.referencedAssetIDs(includingOriginal: true).contains(id) else {
            throw MixError("当前墙纸或原配置正在使用这段视频。请先恢复原墙纸，再切换到其他航拍。")
        }
        var next = old
        next.items.removeAll { $0.id == item.id }
        next.rotation.pending.removeAll { $0 == item.id }
        next.rotation.excluded.remove(item.id)
        next.published = old.published && !next.items.isEmpty
        let changed = old.published ? try catalog.sync(published(next)) : false
        do {
            try library.save(next)
            let dir = library.folder(id)
            if FileManager.default.fileExists(atPath: dir.path) {
                try FileManager.default.trashItem(at: dir, resultingItemURL: nil)
            }
        } catch {
            try? library.save(old)
            if changed { try? revert(old) }
            throw error
        }
        if let name = old.desktop?.images[id], next.desktop?.names.contains(name) != true {
            DesktopImageStore(root: library.root).remove(name)
        }
        if changed { try wallpaper.refresh() }
        return next
    }

    func restore(_ old: CollectionFile) throws -> CollectionFile {
        var next = old
        next.rotation.pause()
        next.rotation.last = nil
        next.desktop?.mode = .system
        next.rotation.pending = []
        try library.save(next)
        let changed = wallpaper.hasBackup
        if changed { try wallpaper.restore(allowManualOverride: true, refresh: false) }
        if next.published {
            do {
                if try !wallpaper.referencedAssetIDs().isDisjoint(with: next.items.map(\.id)) {
                    throw MixError("请先在系统设置中改用 Apple 航拍，再撤下 Drift 分类。")
                }
                try catalog.sync([])
                next.published = false
                try library.save(next)
            } catch {
                if changed { try? wallpaper.refresh() }
                throw error
            }
        }
        if changed || old.published { try wallpaper.refresh() }
        return next
    }
}
