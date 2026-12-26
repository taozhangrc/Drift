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

    private func desktopImage(_ name: String?) throws -> URL? {
        guard let name else { return nil }
        guard let url = DesktopImageStore(root: library.root).url(name) else {
            throw WallpaperSwitch.Failure.invalidImage
        }
        return url
    }

    /// A failed read is not evidence that a file is unused. Both the saved plan
    /// and the system's current and recoverable layouts must release it first.
    func discardIfUnused(_ name: String) {
        let images = DesktopImageStore(root: library.root)
        guard let image = images.url(name), let saved = try? library.load(),
              saved.desktop?.names.contains(name) != true,
              (try? wallpaper.referencesDesktopImage(image)) == false else { return }
        images.remove(name)
    }

    /// Switch the presentation once, never on each lock. Keep the original
    /// restore point and the complete rotation schedule across mode changes.
    func setSmoothDesktop(_ old: CollectionFile, enabled: Bool, currentID: String?) throws -> CollectionFile {
        guard (old.smoothDesktop == true) != enabled else { return old }
        var next = old
        next.smoothDesktop = enabled ? true : nil
        if let id = currentID, wallpaper.hasBackup, let name = old.desktop?.image(for: id),
           UUID(uuidString: id) != nil {
            guard try wallpaper.currentAssetID() == id else { throw WallpaperSwitch.Failure.concurrentChange }
            let image = try desktopImage(name)
            let desired = enabled ? nil : image
            if try wallpaper.currentDesktopImage()?.standardizedFileURL != desired?.standardizedFileURL {
                try wallpaper.select(assetID: id, desktopImage: desired, expectedCurrentID: id) {
                    try library.save(next)
                }
                return next
            }
        }
        try library.save(next)
        return next
    }

    func setDesktop(_ old: CollectionFile, plan: DesktopPlan, currentID: String?) throws -> CollectionFile {
        guard try wallpaper.currentAssetID() == currentID else { throw WallpaperSwitch.Failure.concurrentChange }
        let previous = old.desktop ?? DesktopPlan()
        var next = old
        next.desktop = plan
        let before = previous.image(for: currentID)
        let after = plan.image(for: currentID)
        // Editing a different video's saved picture must not reapply the current
        // wallpaper. Re-selecting an existing mode can migrate a legacy plan.
        let apply = before != after || (after != nil && (plan.mode != previous.mode || plan == previous))
        let picture = apply ? try desktopImage(after) : nil
        let desired = old.smoothDesktop == true ? nil : picture
        if let id = currentID, apply,
           try wallpaper.currentDesktopImage()?.resolvingSymlinksInPath().path != desired?.resolvingSymlinksInPath().path {
            try wallpaper.select(assetID: id, desktopImage: desired, allowManualOverride: false,
                                 expectedCurrentID: id) {
                try library.save(next)
            }
        } else {
            try library.save(next)
        }
        for name in previous.names.subtracting(plan.names) { discardIfUnused(name) }
        return next
    }

    func choose(_ file: CollectionFile, id: String, forRotation: Bool, explicit: Bool,
                at now: Date = Date()) throws -> CollectionFile {
        let current = try wallpaper.currentAssetID()
        if !explicit {
            guard file.rotation.enabled, wallpaper.hasBackup, let last = file.rotation.last,
                  current == last else { throw MixError(L("engine.rotationPaused")) }
        }
        let picture = try desktopImage(file.desktop?.image(for: id))
        var next = file
        let personal = file.items.contains { $0.id == id }
        if personal { next.published = true }
        if next.published {
            try catalog.sync(published(next))
        }
        if forRotation { next.rotation.applied(id, at: now) }
        else { next.rotation.pause(); next.rotation.last = id }
        do {
            try wallpaper.select(assetID: id, desktopImage: file.smoothDesktop == true ? nil : picture,
                                 allowManualOverride: explicit,
                                 expectedCurrentID: explicit ? nil : current) {
                try library.save(next)
            }
        } catch {
            if !file.published && next.published { try? revert(file) }
            throw error
        }
        return next
    }

    func remove(_ old: CollectionFile, id: String) throws -> CollectionFile {
        guard let item = old.items.first(where: { $0.id == id }), UUID(uuidString: id)?.uuidString == id else {
            throw MixError(L("engine.onlyImported"))
        }
        guard try !wallpaper.referencedAssetIDs(includingOriginal: true).contains(id) else {
            throw MixError(L("engine.videoInUse"))
        }
        var next = old
        next.items.removeAll { $0.id == item.id }
        next.rotation.pending.removeAll { $0 == item.id }
        next.rotation.excluded.remove(item.id)
        next.desktop?.assign(nil, to: id)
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
        if let name = old.desktop?.images[id] { discardIfUnused(name) }
        if changed { try wallpaper.refresh() }
        return next
    }

    func restore(_ old: CollectionFile) throws -> CollectionFile {
        var next = old
        next.rotation.pause()
        next.rotation.last = nil
        next.desktop?.mode = .system
        next.rotation.pending = []
        let changed = wallpaper.hasBackup
        var unpublished = false
        var refreshed = false
        // Keep the native recovery point until the catalog, service, and library all agree.
        func finish() throws {
            if next.published {
                if try !wallpaper.referencedAssetIDs().isDisjoint(with: next.items.map(\.id)) {
                    throw MixError(L("engine.switchFirst"))
                }
                unpublished = try catalog.sync([])
                next.published = false
            }
            if changed || old.published {
                refreshed = true
                try wallpaper.refresh()
            }
            try library.save(next)
        }
        do {
            if changed { try wallpaper.restore(allowManualOverride: true, refresh: false, commit: finish) }
            else { try finish() }
        } catch {
            if unpublished { try? revert(old) }
            if refreshed { try? wallpaper.refresh() }
            throw error
        }
        return next
    }
}
