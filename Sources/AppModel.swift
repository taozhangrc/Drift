import AppKit
import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

enum LibraryTab: String, CaseIterable {
    case all, personal, apple, selected

    var title: String {
        switch self {
        case .all: return L("tab.all")
        case .personal: return L("tab.personal")
        case .apple: return L("tab.apple")
        case .selected: return L("tab.selected")
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    let engine: Engine
    @Published var file = CollectionFile()
    @Published var apple: [Clip] = []
    @Published var selectedID: String?
    @Published var currentID: String?
    @Published var preview: Clip?
    var pendingRecovery: Clip?
    var frameTargetFixed: Bool?
    @Published var filter = LibraryTab.all
    @Published var search = ""
    @Published var busy = false
    @Published var progress: Double?
    @Published var importLabel = ""
    @Published var notice: String?
    @Published var problem: String?
    @Published var showOptions = false
    @Published var didBackup = false
    @Published var autoLaunch = false
    @Published var readOnly = false
    @Published private(set) var language = L10n.language
    var languageChanged: (() -> Void)?
    var statusChanged: (() -> Void)?
    private var timer: Timer?
    private var importTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var locked = false
    private var asleep = false
    private var inactiveSession = false
    private var screenSaver = false
    private var suspended: Bool { locked || asleep || inactiveSession || screenSaver }
    private let backdrop = DesktopBackdrop()
    private var indexWatch: DispatchSourceFileSystemObject?
    private var wallpaperChange: Task<Void, Never>?
    private var unlockTask: Task<Void, Never>?
    var desktop: DesktopPlan { file.desktop ?? DesktopPlan() }
    var imageStore: DesktopImageStore { DesktopImageStore(root: engine.library.root) }
    var keepsRunning: Bool { rotation.enabled || desktop.mode != .system }

    init(engine: Engine = Engine()) {
        self.engine = engine
        reload()
    }

    var canChangeLanguage: Bool { !busy && preview == nil && problem == nil }

    func setLanguage(_ choice: AppLanguage) {
        guard choice != language, canChangeLanguage else { return }
        L10n.language = choice
        language = choice
        notice = nil
        // Refresh only the localized titles. Leave the rotation schedule and wallpaper untouched.
        do { apple = try engine.catalog.downloaded() }
        catch { problem = L("status.catalogError", error.localizedDescription) }
        languageChanged?()
        statusChanged?()
    }

    var rotation: Rotation { file.rotation }
    var personal: [Clip] { file.items.map(engine.library.video) }
    var all: [Clip] { personal + apple }
    var selected: Clip? { all.first { $0.id == selectedID } ?? all.first }
    var chosen: [Clip] { all.filter { !rotation.excluded.contains($0.id) } }
    var appleCount: Int { apple.filter { !rotation.excluded.contains($0.id) }.count }
    var mineCount: Int { personal.filter { !rotation.excluded.contains($0.id) }.count }
    var status: String {
        if rotation.enabled, let due = rotation.due {
            return L("status.next", due.formatted(.dateTime.month().day().hour().minute().locale(L10n.locale)))
        }
        if currentID?.hasPrefix("shuffle") == true { return L("status.shuffle") }
        if let clip = all.first(where: { $0.id == currentID }) { return L("status.current", clip.title) }
        return L("status.unchanged")
    }
    func list(_ tab: LibraryTab) -> [Clip] {
        switch tab {
        case .all: return all
        case .personal: return personal
        case .apple: return apple
        case .selected: return chosen
        }
    }
    var visible: [Clip] {
        list(filter).filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
    }
    func isMine(_ clip: Clip) -> Bool { recording(clip) != nil }
    static func duration(_ minutes: Int) -> String {
        if minutes < 60 { return L("rotation.minutes", minutes) }
        return minutes == 60 ? L("rotation.hour") : L("rotation.hours", minutes / 60)
    }

    func select(_ clip: Clip) { selectedID = clip.id }
    func move(_ delta: Int) {
        let group = visible
        guard !group.isEmpty else { return }
        let current = group.firstIndex { $0.id == selectedID } ?? (delta > 0 ? -1 : 0)
        select(group[(current + delta + group.count) % group.count])
    }

    func reload() {
        guard !busy else { return }
        var errors: [String] = []
        do { file = try engine.library.load(); readOnly = false }
        catch { readOnly = true; errors.append(error.localizedDescription) }
        do { apple = try engine.catalog.downloaded() }
        catch { errors.append(L("status.catalogError", error.localizedDescription)) }
        currentID = try? engine.wallpaper.currentAssetID()
        didBackup = engine.wallpaper.hasBackup
        autoLaunch = SMAppService.mainApp.status == .enabled
        if !all.contains(where: { $0.id == selectedID }) {
            selectedID = all.first { $0.id == currentID }?.id ?? all.first?.id
        }
        if !errors.isEmpty { problem = errors.joined(separator: "\n") }
        if rotation.enabled && (currentID != rotation.last || !didBackup || chosen.count < 2) {
            pause(L("status.check"))
        }
        schedule()
    }

    func say(_ value: String) {
        noticeTask?.cancel()
        notice = value
        noticeTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            self?.notice = nil
        }
    }

    func change(_ update: (inout Rotation) -> Void) {
        guard !busy && !readOnly else { return }
        var f = file
        update(&f.rotation)
        if f.rotation.enabled && all.filter({ !f.rotation.excluded.contains($0.id) }).count < 2 {
            f.rotation.pause()
            say(L("status.tooFew"))
        }
        do { try engine.library.save(f); file = f; schedule() }
        catch { problem = error.localizedDescription }
    }
    func toggle(_ clip: Clip) {
        change { r in
            if r.excluded.contains(clip.id) { r.excluded.remove(clip.id) }
            else { r.excluded.insert(clip.id) }
            r.pending.removeAll()
        }
    }
    func include(_ clips: [Clip], _ enabled: Bool) {
        change { r in
            if enabled { r.excluded.subtract(clips.map(\.id)) }
            else { r.excluded.formUnion(clips.map(\.id)) }
            r.pending.removeAll()
        }
    }
    func pause(_ message: String = L("status.paused")) {
        change { $0.pause() }
        say(message)
    }
    func schedule() {
        timer?.invalidate()
        timer = nil
        updateDesktop()
        statusChanged?()
        guard rotation.enabled, !suspended, !readOnly, !busy, let due = rotation.due else { return }
        let timer = Timer(fire: max(due, Date().addingTimeInterval(2)), interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
    func tick() {
        guard rotation.enabled, !suspended, !busy, !readOnly, let due = rotation.due else { return }
        if due <= Date() { advance(explicit: false) } else { schedule() }
    }
    func lockChanged(_ value: Bool) { locked = value; sessionChanged() }
    func sleepChanged(_ value: Bool) { asleep = value; sessionChanged() }
    func inactivityChanged(_ value: Bool) { inactiveSession = value; sessionChanged() }
    func saverChanged(_ value: Bool) { screenSaver = value; sessionChanged() }

    private func sessionChanged() {
        unlockTask?.cancel()
        unlockTask = nil
        if suspended {
            pendingRecovery = nil
            preview = nil
        } else if desktop.mode != .system {
            // Allow the native transition to finish, then resolve the active
            // video again. A scheduled switch may have become due during sleep.
            unlockTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(850)) } catch { return }
                guard let self else { return }
                self.unlockTask = nil
                self.refreshActiveDesktop()
            }
        }
        schedule()
    }

    private func refreshActiveDesktop() {
        currentID = try? engine.wallpaper.currentAssetID()
        updateDesktop()
        statusChanged?()
    }

    private func updateDesktop() {
        guard !readOnly, desktop.mode != .system else {
            indexWatch?.cancel()
            indexWatch = nil
            wallpaperChange?.cancel()
            backdrop.hide()
            return
        }
        // Watch the enclosing directory because WallpaperAgent replaces Index.plist atomically.
        if indexWatch == nil {
            let path = engine.wallpaper.storeDirectory.path
            let fd = open(path, O_EVTONLY)
            if fd >= 0 {
                let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                    eventMask: [.write, .rename, .delete], queue: .main)
                watch.setCancelHandler { close(fd) }
                watch.setEventHandler { [weak self] in
                    guard let self else { return }
                    self.wallpaperChange?.cancel()
                    self.wallpaperChange = Task { [weak self] in
                        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                        self?.refreshActiveDesktop()
                    }
                }
                indexWatch = watch
                watch.resume()
            }
        }
        guard !suspended, unlockTask == nil, let name = desktop.image(for: currentID) else {
            backdrop.hide()
            return
        }
        guard let url = imageStore.url(name) else {
            backdrop.hide()
            if notice == nil { say(L("picture.missing")) }
            return
        }
        backdrop.show(url) { [weak self] message in self?.problem = message }
    }

    func useDesktopMode(_ mode: DesktopPlan.Mode) {
        guard !busy && !readOnly else { return }
        var plan = desktop
        plan.mode = mode
        do {
            try saveDesktop(plan)
            say(mode == .system ? L("picture.restored") : L("picture.modeChanged"))
        } catch { problem = error.localizedDescription }
    }

    private func saveDesktop(_ plan: DesktopPlan) throws {
        let removed = desktop.names.subtracting(plan.names)
        var next = file
        next.desktop = plan
        try engine.library.save(next)
        file = next
        currentID = try? engine.wallpaper.currentAssetID()
        schedule()
        for name in removed { imageStore.remove(name) }
    }

    func clearImage(for id: String?) {
        guard !busy && !readOnly else { return }
        var plan = desktop
        plan.assign(nil, to: id)
        do {
            try saveDesktop(plan)
            if id != nil && plan.mode == .fixed { say(L("picture.fixedActive")) }
            else { say(L("picture.reset")) }
        } catch { problem = error.localizedDescription }
    }

    func chooseImage(for id: String?) {
        guard !busy && !readOnly else { return }
        let panel = NSOpenPanel()
        panel.title = L("picture.choose")
        panel.prompt = L("picture.select")
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        makeImage(for: id) { try await $0.copy(from: url) }
    }

    func capture(_ clip: Clip, at seconds: Double, for id: String?) {
        makeImage(for: id) { try await $0.capture(movie: clip.movie, at: seconds) }
    }

    private func makeImage(for id: String?, using create: @escaping (DesktopImageStore) async throws -> String) {
        guard !readOnly, !busy else { return }
        busy = true
        importLabel = L("picture.saving")
        schedule()
        importTask = Task {
            defer { busy = false; importTask = nil; importLabel = ""; schedule() }
            do {
                let name = try await create(imageStore)
                var plan = desktop
                plan.assign(name, to: id)
                do {
                    try Task.checkCancellation()
                    try saveDesktop(plan)
                } catch {
                    imageStore.remove(name)
                    throw error
                }
                if id == nil { say(L("picture.shared")) }
                else if currentID == id { say(L("picture.current")) }
                else { say(L("picture.saved")) }
            } catch is CancellationError { }
            catch { problem = error.localizedDescription }
        }
    }

    func toggleLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            if SMAppService.mainApp.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        } catch { problem = L("status.loginError", error.localizedDescription) }
        autoLaunch = SMAppService.mainApp.status == .enabled
    }

    private func confirm(_ title: String, _ detail: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: L("status.cancel")).keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func perform(_ message: String, automatic: Bool = false,
                         action: @escaping @Sendable (Engine, CollectionFile) throws -> CollectionFile) {
        guard !busy && !readOnly else { return }
        showOptions = false
        busy = true
        schedule()
        let snapshot = file
        let source = engine
        Task {
            do {
                let updated = try await Task.detached(priority: .userInitiated) {
                    try action(source, snapshot)
                }.value
                file = updated
                busy = false
                reload()
                if let id = updated.rotation.last, currentID == id { selectedID = id }
                say(message)
            } catch {
                busy = false
                reload()
                if automatic { pause(L("status.stopped")) }
                problem = error.localizedDescription
            }
        }
    }
    func apply(_ clip: Clip) {
        guard !busy && !readOnly else { return }
        if !didBackup || rotation.enabled {
            guard confirm(L("wallpaper.confirm", clip.title),
                          L("wallpaper.explain"),
                          action: L("gallery.apply")) else { return }
        }
        perform(L("wallpaper.applied", clip.title)) { engine, file in
            try engine.choose(file, id: clip.id, forRotation: false, explicit: true)
        }
    }
    func advance(explicit: Bool = true) {
        guard !busy && !readOnly else { return }
        if explicit && !rotation.enabled {
            guard chosen.count >= 2 else { problem = L("wallpaper.selectTwo"); return }
            let title = mineCount > 0 && appleCount > 0 ? L("wallpaper.startMixed") : L("wallpaper.start")
            guard confirm(title,
                          L("wallpaper.schedule", Self.duration(rotation.minutes)),
                          action: L("rotation.start")) else { return }
        }
        perform(L("wallpaper.advanced"), automatic: !explicit) { engine, file in
            var next = file
            let apples = try engine.catalog.downloaded().map(\.id)
            let mine = file.items.filter { FileManager.default.fileExists(atPath: engine.library.video($0).movie.path) }.map(\.id)
            let id = try next.rotation.draw(apple: apples, personal: mine, current: engine.wallpaper.currentAssetID())
            return try engine.choose(next, id: id, forRotation: true, explicit: explicit)
        }
    }
    func restore() {
        let note = didBackup
            ? L("wallpaper.restoreBackup")
            : L("wallpaper.unpublish")
        guard confirm(L("wallpaper.restoreConfirm"), note + (desktop.mode == .system ? "" : L("wallpaper.disableImages")), action: L("wallpaper.restore")) else { return }
        perform(L("wallpaper.restored")) { try $0.restore($1) }
    }
    func sync() {
        perform(L("wallpaper.synced")) { try $0.publish($1) }
    }
    func remove(_ clip: Clip) {
        guard isMine(clip), confirm(L("wallpaper.removeConfirm", clip.title), L("wallpaper.removeEffect"), action: L("wallpaper.remove")) else { return }
        perform(L("wallpaper.removed")) { try $0.remove($1, id: clip.id) }
    }

    private func videoPanel(multiple: Bool) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.quickTimeMovie, .mpeg4Movie, .init(filenameExtension: "m4v")!]
        panel.allowsMultipleSelection = multiple
        panel.canChooseDirectories = false
        return panel
    }

    func browse() {
        let panel = videoPanel(multiple: true)
        panel.prompt = L("import.open")
        if panel.runModal() == .OK { startImport(panel.urls) }
    }
    func recording(_ clip: Clip) -> Recording? {
        file.items.first { $0.id == clip.id }
    }

    func canRestoreSound(_ clip: Clip) -> Bool {
        guard let record = recording(clip), record.sourceHasAudio != false else { return false }
        return engine.library.availableAudio(record) == nil
    }

    func restoreSound(_ clip: Clip) {
        guard !busy, !readOnly, let item = recording(clip) else { return }
        let panel = videoPanel(multiple: false)
        panel.title = L("import.audioTitle")
        panel.message = L("import.audioMessage", clip.title)
        panel.prompt = L("import.restoreAudio")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true
        importLabel = L("import.verifying")
        schedule()
        importTask = Task {
            do {
                try await engine.library.recoverAudio(url, for: item)
                say(L("import.restored"))
                selectedID = clip.id
            } catch is CancellationError { }
            catch { problem = error.localizedDescription }
            busy = false
            importTask = nil
            importLabel = ""
            schedule()
        }
    }
    func cancel() { importTask?.cancel() }
    func startImport(_ urls: [URL]) {
        guard !busy && !readOnly && !urls.isEmpty else { return }
        guard confirm(urls.count == 1 ? L("import.one") : L("import.many", urls.count),
                      L("import.explain"),
                      action: L("import.sync")) else { return }
        busy = true
        progress = 0
        schedule()
        importTask = Task { [self] in
            var errors = [String]()
            var added = [Recording]()
            var restored = [Recording]()
            for (i, url) in urls.enumerated() {
                if Task.isCancelled { break }
                importLabel = L("import.progress", i + 1, urls.count, url.lastPathComponent)
                progress = Double(i) / Double(urls.count)
                do {
                    let item = try await engine.library.prepare(url, existing: file.items, recoverMissing: true) { [weak self] part in
                        Task { @MainActor in
                            guard let self, let last = self.progress else { return }
                            self.progress = max(last, (Double(i) + part) / Double(urls.count))
                        }
                    }
                    if file.items.contains(where: { $0.id == item.id }) {
                        restored.append(item)
                        continue
                    }
                    var updated = file
                    updated.items.insert(item, at: 0)
                    updated.rotation.pending = []
                    do { try engine.library.save(updated) }
                    catch {
                        try? FileManager.default.removeItem(at: engine.library.folder(item.id))
                        throw error
                    }
                    file = updated
                    added.append(item)
                } catch is CancellationError { break }
                catch { errors.append("\(url.lastPathComponent) · \(error.localizedDescription)") }
            }
            progress = nil
            importTask = nil
            if let newest = added.last ?? restored.last {
                filter = .personal
                search = ""
                selectedID = newest.id
            }
            if !added.isEmpty {
                importLabel = L("import.syncing")
                let snapshot = file, source = engine
                do {
                    file = try await Task.detached(priority: .userInitiated) {
                        try source.publish(snapshot)
                    }.value
                } catch { errors.append(L("import.retry", error.localizedDescription)) }
                let summary = L("import.count", added.count)
                say(restored.isEmpty ? summary : summary + " · " + L("import.audioCount", restored.count))
            } else if !restored.isEmpty {
                say(L("import.audioCount", restored.count))
            } else if Task.isCancelled { say(L("import.cancelled")) }
            busy = false
            importLabel = ""
            reload()
            if !errors.isEmpty { problem = errors.prefix(4).joined(separator: "\n") }
        }
    }
}
