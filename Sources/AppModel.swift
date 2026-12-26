import AppKit
import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

enum LibraryTab: String, CaseIterable {
    case all = "全部视频", personal = "我的视频", apple = "Apple 航拍", selected = "轮换列表"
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

    var rotation: Rotation { file.rotation }
    var personal: [Clip] { file.items.map(engine.library.video) }
    var all: [Clip] { personal + apple }
    var selected: Clip? { all.first { $0.id == selectedID } ?? all.first }
    var chosen: [Clip] { all.filter { !rotation.excluded.contains($0.id) } }
    var appleCount: Int { apple.filter { !rotation.excluded.contains($0.id) }.count }
    var mineCount: Int { personal.filter { !rotation.excluded.contains($0.id) }.count }
    var status: String {
        if rotation.enabled, let due = rotation.due {
            return "下次切换  " + due.formatted(.dateTime.month().day().hour().minute())
        }
        if currentID?.hasPrefix("shuffle") == true { return "正在使用系统随机航拍" }
        if let clip = all.first(where: { $0.id == currentID }) { return "当前墙纸  " + clip.title }
        return "保留当前系统墙纸"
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
        minutes < 60 ? "\(minutes) 分钟" : "\(minutes / 60) 小时"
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
        catch { errors.append("暂时无法读取 Apple 航拍。\(error.localizedDescription)") }
        currentID = try? engine.wallpaper.currentAssetID()
        didBackup = engine.wallpaper.hasBackup
        autoLaunch = SMAppService.mainApp.status == .enabled
        if !all.contains(where: { $0.id == selectedID }) {
            selectedID = all.first { $0.id == currentID }?.id ?? all.first?.id
        }
        if !errors.isEmpty { problem = errors.joined(separator: "\n") }
        if rotation.enabled && (currentID != rotation.last || !didBackup || chosen.count < 2) {
            pause("已暂停轮换，请检查当前墙纸和轮换列表。")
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
            say("可用视频不足两段，已暂停轮换。")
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
    func pause(_ message: String = "已暂停轮换，保留当前墙纸。") {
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
            if notice == nil { say("找不到解锁图片，已显示系统画面。") }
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
            say(mode == .system ? "已恢复系统定格画面" : "已切换解锁图片模式")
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
            if id != nil && plan.mode == .fixed { say("此视频已重置，通用图仍在使用") }
            else { say("已重置为原生定格画面") }
        } catch { problem = error.localizedDescription }
    }

    func chooseImage(for id: String?) {
        guard !busy && !readOnly else { return }
        let panel = NSOpenPanel()
        panel.title = "选择解锁后的桌面图片"
        panel.prompt = "选取图片"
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
        importLabel = "正在保存解锁图片…"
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
                if id == nil { say("已为所有航拍固定解锁图片") }
                else if currentID == id { say("已更新当前视频的解锁图片") }
                else { say("已保存，使用这段视频作墙纸时显示") }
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
        } catch { problem = "无法更改登录项。\(error.localizedDescription)" }
        autoLaunch = SMAppService.mainApp.status == .enabled
    }

    private func confirm(_ title: String, _ detail: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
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
                if automatic { pause("轮换已暂停。") }
                problem = error.localizedDescription
            }
        }
    }
    func apply(_ clip: Clip) {
        guard !busy && !readOnly else { return }
        if !didBackup || rotation.enabled {
            guard confirm("将「\(clip.title)」设为墙纸？",
                          "Drift 会保存原墙纸配置并刷新 macOS 墙纸服务。单独使用时会暂停 Drift 轮换。可在设置中恢复。",
                          action: "设为墙纸") else { return }
        }
        perform("已设为墙纸 · \(clip.title)") { engine, file in
            try engine.choose(file, id: clip.id, forRotation: false, explicit: true)
        }
    }
    func advance(explicit: Bool = true) {
        guard !busy && !readOnly else { return }
        if explicit && !rotation.enabled {
            guard chosen.count >= 2 else { problem = "请先勾选至少两段视频。"; return }
            let source = mineCount > 0 && appleCount > 0 ? "混合轮换" : "轮换"
            guard confirm("开启\(source)？",
                          "现在切换到第一段，随后每 \(Self.duration(rotation.minutes)) 更换墙纸。原设置会备份。关闭窗口后 Drift 保留在菜单栏，退出应用期间停止切换。",
                          action: "开启轮换") else { return }
        }
        perform("已切换到下一段", automatic: !explicit) { engine, file in
            var next = file
            let apples = try engine.catalog.downloaded().map(\.id)
            let mine = file.items.filter { FileManager.default.fileExists(atPath: engine.library.video($0).movie.path) }.map(\.id)
            let id = try next.rotation.draw(apple: apples, personal: mine, current: engine.wallpaper.currentAssetID())
            return try engine.choose(next, id: id, forRotation: true, explicit: explicit)
        }
    }
    func restore() {
        let note = didBackup
            ? "将暂停轮换，用 Drift 接管前的墙纸替换当前选择，并撤下系统中的「Drift」分类。导入的影片仍保存在 Drift 资料库。"
            : "将暂停轮换，撤下系统中的「Drift」分类。导入的视频仍保存在 Drift 资料库。"
        guard confirm("恢复原墙纸？", note + (desktop.mode == .system ? "" : " 自定义解锁图片将停用，图片仍会保留。"), action: "恢复") else { return }
        perform("原墙纸已恢复") { try $0.restore($1) }
    }
    func sync() {
        perform("已同步到系统墙纸") { try $0.publish($1) }
    }
    func remove(_ clip: Clip) {
        guard isMine(clip), confirm("从 Drift 移除「\(clip.title)」？", "将移除系统中的这段自定义航拍，并把 Drift 资料库副本移到废纸篓。源文件会保留。", action: "移除副本") else { return }
        perform("已移除导入副本") { try $0.remove($1, id: clip.id) }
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
        panel.prompt = "导入"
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
        panel.title = "补回预览原声"
        panel.message = "选择最初导入「\(clip.title)」的完整视频。Drift 会核对文件，只补回预览音轨。"
        panel.prompt = "补回原声"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true
        importLabel = "正在核对原视频并补回原声…"
        schedule()
        importTask = Task {
            do {
                try await engine.library.recoverAudio(url, for: item)
                say("已补回预览原声")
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
        guard confirm("导入 \(urls.count) 段视频？",
                      "原声仅用于 Drift 预览。系统墙纸为静音的 16∶9 居中裁切副本。新视频会同步至系统墙纸并刷新服务。旧版已导入的原文件只补回声音。",
                      action: "导入并同步") else { return }
        busy = true
        progress = 0
        schedule()
        importTask = Task { [self] in
            var errors = [String]()
            var added = [Recording]()
            var restored = [Recording]()
            for (i, url) in urls.enumerated() {
                if Task.isCancelled { break }
                importLabel = "正在导入 \(i+1)/\(urls.count)  ·  " + url.lastPathComponent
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
                importLabel = "正在同步到系统墙纸"
                let snapshot = file, source = engine
                do {
                    file = try await Task.detached(priority: .userInitiated) {
                        try source.publish(snapshot)
                    }.value
                } catch { errors.append("视频已保存在 Drift 中，可在设置中重试同步。\n" + error.localizedDescription) }
                say("已导入 \(added.count) 段" + (restored.isEmpty ? "" : " · 已补回 \(restored.count) 段原声"))
            } else if !restored.isEmpty {
                say("已补回 \(restored.count) 段预览原声")
            } else if Task.isCancelled { say("已取消导入") }
            busy = false
            importLabel = ""
            reload()
            if !errors.isEmpty { problem = errors.prefix(4).joined(separator: "\n") }
        }
    }
}
