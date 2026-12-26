import AVFoundation
import SwiftUI
import AppKit

/// Toolbar buttons share the glass surface of their group. Only the control
/// under the pointer receives a highlight, so idle actions have no filled bezel.
struct ToolbarAction: View {
    let title: String
    let icon: String
    let size: CGFloat
    let showTitle: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ title: String, _ icon: String, size: CGFloat = 15, text: Bool = false,
         action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.size = size
        showTitle = text
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: size, weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
                    .offset(x: icon == "play.fill" && !showTitle ? 1 : 0)
                if showTitle {
                    Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                }
            }
            .padding(.horizontal, showTitle ? 12 : 0)
            .frame(minWidth: 34, minHeight: 34)
            .background(.primary.opacity(hovering && enabled ? 0.11 : 0), in: Capsule())
            .contentShape(Capsule())
        }.buttonStyle(.plain)
            .onHover { hovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
            .help(title).accessibilityLabel(title)
    }
}

private struct GlassGroup<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        HStack(spacing: 2) { content }
            .padding(3)
            .glassEffect(.regular, in: Capsule())
    }
}

struct AppFeedback: ViewModifier {
    @ObservedObject var model: AppModel
    let inPreview: Bool

    func body(content: Content) -> some View {
        let active = inPreview == (model.preview != nil)
        content.alert("Drift", isPresented: Binding(
            get: { active && model.problem != nil },
            set: { if !$0 && active { model.problem = nil } }
        )) {
            Button(L("gallery.ok")) { model.problem = nil }
        } message: { Text(model.problem ?? "") }
        .overlay(alignment: .bottom) {
            if active, let message = model.notice {
                Text(message).font(.callout.weight(.medium)).padding(.horizontal, 16).padding(.vertical, 9)
                    .glassEffect(.regular, in: Capsule())
                    .padding(.bottom, inPreview ? 82 : 96).allowsHitTesting(false)
            }
        }
    }
}

struct Gallery: View {
    @ObservedObject var model: AppModel
    @State private var targeted = false
    var body: some View {
        GeometryReader { p in
            VStack(spacing: 0) {
                Hero(model: model)
                    .frame(height: max(240, min(395, p.size.height * 0.42)))
                Shelf(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .safeAreaBar(edge: .bottom, spacing: 0) {
                        Controls(model: model).padding(.horizontal, 22).padding(.top, 6).padding(.bottom, 16)
                    }
            }.background(Color(nsColor: .windowBackgroundColor))
        }
        .ignoresSafeArea(.container, edges: .top)
        .sheet(item: $model.preview, onDismiss: {
            model.frameTargetFixed = nil
            if let clip = model.pendingRecovery {
                model.pendingRecovery = nil
                model.restoreSound(clip)
            }
        }) { Playback(clip: $0, model: model) }
        .modifier(AppFeedback(model: model, inPreview: false))
        .overlay {
            if targeted {
                ZStack {
                    Color.black.opacity(0.65)
                    RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.85), style: StrokeStyle(lineWidth: 2, dash: [9, 7])).padding(12)
                    VStack(spacing: 14) {
                        Image(systemName: "square.and.arrow.down").font(.system(size: 45))
                        Text(L("gallery.drop")).font(.title2.weight(.semibold))
                        Text(L("gallery.types")).foregroundStyle(.white.opacity(0.8))
                    }.foregroundStyle(.white)
                }.allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty && !model.busy else { return false }
            Task { @MainActor in model.startImport(urls) }
            return true
        } isTargeted: { targeted = $0 }
        .environment(\.locale, L10n.locale)
    }
}

private struct Hero: View {
    @ObservedObject var model: AppModel
    @State private var details = ""
    var body: some View {
        ZStack {
            if let clip = model.selected {
                Poster(clip: clip, large: true).id(clip.id)
            } else {
                LinearGradient(colors: [.init(red: 0.11,green: 0.36,blue: 0.44), .init(red: 0.04,green: 0.12,blue: 0.19)], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            LinearGradient(stops: [.init(color: .black.opacity(0.37),location: 0),.init(color: .clear,location: 0.33),.init(color: .black.opacity(0.57),location: 1)], startPoint: .top, endPoint: .bottom)
            LinearGradient(colors: [.black.opacity(0.32), .clear], startPoint: .bottomLeading, endPoint: .center)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Spacer()
                    GlassGroup {
                        ToolbarAction(L("gallery.refresh"), "arrow.clockwise", size: 14) {
                            model.reload()
                            model.say(L("gallery.refreshed"))
                        }.disabled(model.busy)
                        Divider().frame(height: 15)
                        ToolbarAction(L("gallery.import"), "plus", size: 13, text: true) { model.browse() }
                            .disabled(model.busy || model.readOnly)
                    }
                }.padding(.top, 14)
                Spacer()
                if let clip = model.selected {
                    HStack(spacing: 8) {
                        Image(systemName: model.isMine(clip) ? "film" : "apple.logo")
                        Text(model.isMine(clip) ? L("tab.personal") : L("tab.apple"))
                        if !details.isEmpty { Text("·"); Text(details).monospacedDigit() }
                        if model.currentID == clip.id {
                            Text("·")
                            Label(L("gallery.current"), systemImage: "checkmark.circle")
                        }
                    }.font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                    Text(clip.title).font(.system(size: 38, weight: .bold)).lineLimit(1).minimumScaleFactor(0.65).padding(.vertical, 9)
                    HStack(spacing: 10) {
                        GlassGroup {
                            ToolbarAction(L("gallery.preview"), "play.fill", size: 12, text: true) { model.preview = clip }
                            Divider().frame(height: 15)
                            ToolbarAction(L("gallery.apply"), "display", size: 14, text: true) { model.apply(clip) }
                                .disabled(model.busy || model.readOnly)
                            if model.isMine(clip) {
                                Divider().frame(height: 15)
                                ToolbarAction(L("gallery.trash"), "trash", size: 14) { model.remove(clip) }
                                    .disabled(model.busy || model.readOnly)
                            }
                        }
                        GlassGroup { DesktopControl(model: model, clip: clip) }
                        Spacer()
                        if let i = model.visible.firstIndex(where: { $0.id == clip.id }), model.visible.count > 1 {
                            GlassGroup {
                                ToolbarAction(L("gallery.previous"), "chevron.left", size: 13) { model.move(-1) }
                                Text(String(format: "%02d  /  %02d", i+1, model.visible.count))
                                    .font(.system(size: 12, weight: .medium, design: .rounded)).monospacedDigit()
                                    .padding(.horizontal, 3)
                                ToolbarAction(L("gallery.next"), "chevron.right", size: 13) { model.move(1) }
                            }
                        }
                    }
                } else {
                    Text(L("gallery.empty")).font(.title.weight(.bold))
                    Text(L("gallery.emptyHint")).padding(.top, 10)
                }
            }.padding(.horizontal, 28).padding(.bottom, 26).foregroundStyle(.white).environment(\.colorScheme, .dark)
        }
        .task(id: model.selectedID) {
            details = ""
            guard let clip = model.selected else { return }
            let asset = AVURLAsset(url: clip.movie)
            guard let seconds = try? await asset.load(.duration).seconds, seconds.isFinite,
                  let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let size = try? await track.load(.naturalSize), !Task.isCancelled else { return }
            let quality = size.width >= 3800 ? "4K" : "\(Int(size.height))p"
            details = quality + "   ·   " + movieTime(seconds)
        }
    }
}
private struct Shelf: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(LibraryTab.allCases, id: \.self) { group in
                    Button {
                        model.filter = group
                        model.search = ""
                        if let first = model.visible.first, !model.visible.contains(where: { $0.id == model.selectedID }) { model.select(first) }
                    } label: {
                        HStack(spacing: 5) {
                            Text(group.title).font(.system(size: 13, weight: model.filter == group ? .semibold : .medium))
                            Text(String(model.list(group).count)).font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit()
                                .foregroundStyle(.secondary)
                        }.padding(.horizontal, 13).frame(height: 31).contentShape(Capsule())
                            .foregroundStyle(model.filter == group ? Color.primary : .secondary)
                            .background(model.filter == group ? Color.primary.opacity(0.10) : Color.clear, in: Capsule())
                    }.buttonStyle(.plain)
                }
                Spacer(minLength: 0)
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(L("gallery.search"), text: $model.search).textFieldStyle(.plain).frame(width: 110)
                    if !model.search.isEmpty {
                        Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.plain).help(L("gallery.clear"))
                    }
                }.padding(.horizontal,11).frame(height: 28).background(.secondary.opacity(0.09),in: Capsule())
            }.padding(.horizontal, 26).padding(.top, 16).padding(.bottom, 6)
            if model.visible.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: model.search.isEmpty ? "film.stack" : "magnifyingglass").font(.system(size: 30)).foregroundStyle(.secondary)
                    if !model.search.isEmpty {
                        Text(L("gallery.noResults")).font(.headline)
                        Button(L("gallery.clear")) { model.search = "" }
                    } else if model.filter == .selected {
                        Text(L("gallery.noneSelected")).font(.headline)
                        Button(L("gallery.browseAll")) { model.filter = .all }
                    } else if model.filter == .apple {
                        Text(L("gallery.noAerials")).font(.headline)
                        Button(L("gallery.wallpaperSettings")) { openWallpapers() }
                    } else {
                        Text(L("gallery.dropTypes")).font(.headline)
                        Text(L("gallery.copyHint")).foregroundStyle(.secondary)
                        Button(L("gallery.choose")) { model.browse() }.disabled(model.busy || model.readOnly)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 179, maximum: 300), spacing: 16)], spacing: 18) {
                        ForEach(model.visible) { clip in Tile(model: model, clip: clip) }
                    }.padding(.horizontal, 28).padding(.top, 10).padding(.bottom, 12)
                }.scrollEdgeEffectStyle(.soft, for: .bottom).id(model.filter.rawValue + model.search)
            }
        }
    }
}

private struct Tile: View {
    @ObservedObject var model: AppModel
    let clip: Clip
    @State private var hovered = false
    var inMix: Bool { !model.rotation.excluded.contains(clip.id) }
    var active: Bool { model.selectedID == clip.id }
    var showsToggle: Bool { hovered || active || !inMix || model.filter == .selected }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear.aspectRatio(16/9, contentMode: .fit)
                .overlay { Poster(clip: clip) }
                .overlay(alignment: .topTrailing) {
                    Button { model.toggle(clip) } label: {
                        Image(systemName: inMix ? "checkmark.circle.fill" : "circle")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(inMix ? Color.black.opacity(0.78) : Color.white, Color.white)
                            .font(.system(size: 19, weight: .medium))
                            .shadow(color: .black.opacity(0.48), radius: 2, y: 1)
                            .padding(8).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(model.busy || model.readOnly)
                        .opacity(showsToggle ? 1 : 0)
                        .allowsHitTesting(showsToggle)
                        .help(inMix ? L("gallery.exclude") : L("gallery.include")).accessibilityLabel(inMix ? L("gallery.exclude") : L("gallery.include"))
                }
                .overlay {
                    if hovered {
                        ToolbarAction(L("gallery.previewVideo"), "play.fill", size: 14) { model.preview = clip }
                            .glassEffect(.regular.interactive(), in: Circle())
                            .environment(\.colorScheme, .dark)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.08))
                    if active { RoundedRectangle(cornerRadius: 13).inset(by: -3).stroke(.primary.opacity(0.82), lineWidth: 1.6) }
                }.contentShape(Rectangle())
            HStack(spacing: 5) {
                if model.isMine(clip) { Image(systemName: "film").font(.system(size: 11)).foregroundStyle(.secondary) }
                Text(clip.title).lineLimit(1).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary.opacity(0.88))
                if clip.id == model.currentID { Image(systemName: "display").foregroundStyle(.secondary).font(.caption) }
            }.padding(.horizontal, 2)
        }.contentShape(Rectangle()).onTapGesture { model.select(clip) }.onHover { hovered = $0 }.animation(.easeOut(duration: 0.14), value: hovered)
        .contextMenu {
            Button(L("gallery.preview")) { model.preview = clip }
            Button(L("gallery.apply")) { model.apply(clip) }.disabled(model.busy || model.readOnly)
            Button(inMix ? L("gallery.exclude") : L("gallery.include")) { model.toggle(clip) }.disabled(model.busy || model.readOnly)
            if model.desktop.images[clip.id] != nil {
                Button(L("gallery.resetFrame")) { model.clearImage(for: clip.id) }
                    .disabled(model.busy || model.readOnly)
            }
            if model.isMine(clip) {
                Divider()
                if model.canRestoreSound(clip) {
                    Button(L("gallery.restoreAudio")) { model.restoreSound(clip) }
                        .disabled(model.busy || model.readOnly)
                }
                Button(L("gallery.reveal")) { NSWorkspace.shared.activateFileViewerSelecting([clip.movie]) }
                Button(L("gallery.remove"), role: .destructive) { model.remove(clip) }.disabled(model.busy || model.readOnly)
            }
        }
    }
}

func openWallpapers() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension") {
        NSWorkspace.shared.open(url)
    }
}

private struct CoverStack: View {
    let clips: [Clip]
    var body: some View {
        ZStack {
            if clips.isEmpty {
                Image(systemName: "rectangle.stack").font(.title2)
            }
            ForEach(Array(clips.indices.reversed()), id: \.self) { i in
                Poster(clip: clips[i]).frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.45), lineWidth: 0.75))
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                    .rotationEffect(.degrees(Double(i - 1) * 7))
                    .offset(x: CGFloat(i - 1) * 7)
            }
        }.frame(width: 48, height: 40)
    }
}

private struct Controls: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 15) {
            if model.busy {
                if let value = model.progress {
                    VStack(alignment: .leading,spacing: 8) {
                        HStack {
                            Text(model.importLabel).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(value.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                        }
                        ProgressView(value: value).progressViewStyle(.linear)
                    }
                    ToolbarAction(L("rotation.cancelImport"), "xmark", size: 14) { model.cancel() }
                } else {
                    ProgressView().controlSize(.small)
                    Text(model.importLabel.isEmpty ? L("rotation.updating") : model.importLabel)
                    Spacer()
                }
            } else {
                Button {
                    model.search = ""
                    model.filter = .selected
                } label: {
                    HStack(spacing: 13) {
                        CoverStack(clips: Array(model.chosen.prefix(3)))
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(model.mineCount > 0 && model.appleCount > 0 ? L("rotation.mixed") : L("rotation.videos")).font(.system(size: 14, weight: .semibold))
                                if model.rotation.enabled {
                                    Image(systemName: "waveform").symbolEffect(.variableColor.iterative).foregroundStyle(.secondary)
                                }
                            }
                            Text(model.rotation.enabled ? model.status : L("rotation.summary", model.chosen.count, model.status))
                                .lineLimit(1).font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.76))
                        }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help(L("rotation.view")).accessibilityLabel(L("rotation.selection"))
                Spacer(minLength: 0)
                Menu {
                    ForEach(Rotation.intervals, id: \.self) { interval in
                        Button { setInterval(interval) } label: {
                            if model.rotation.minutes == interval {
                                Label(AppModel.duration(interval), systemImage: "checkmark")
                            } else { Text(AppModel.duration(interval)) }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "clock")
                        Text(L("rotation.every", AppModel.duration(model.rotation.minutes)))
                    }.font(.system(size: 13, weight: .medium)).fixedSize().frame(height: 32).contentShape(Rectangle())
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(.primary).disabled(model.readOnly)
                    .id(model.language)
                Divider().frame(height: 20)
                HStack(spacing: 6) {
                    ToolbarAction(model.rotation.enabled ? L("rotation.pause") : L("rotation.start"),
                                  model.rotation.enabled ? "pause.fill" : "play.fill", size: 18) {
                        if model.rotation.enabled { model.pause() } else { model.advance() }
                    }.disabled(model.readOnly)
                    if model.rotation.enabled {
                        ToolbarAction(L("rotation.advance"), "forward.end.fill", size: 15) { model.advance() }
                            .disabled(model.readOnly)
                    }
                    ToolbarAction(L("rotation.settings"), "slider.horizontal.3", size: 16) { model.showOptions.toggle() }
                        .popover(isPresented: $model.showOptions, arrowEdge: .top) { Options(model: model) }
                }
            }
        }.padding(.leading, 18).padding(.trailing, 14).frame(maxWidth: L10n.isChinese ? 594 : 650, minHeight: 60, maxHeight: 60)
            .glassEffect(.regular, in: Capsule())
            .shadow(color: .black.opacity(0.09), radius: 10, y: 4)
    }

    func setInterval(_ minutes: Int) {
        model.change { r in
            r.minutes = minutes
            if r.enabled { r.due = Date().addingTimeInterval(r.interval) }
        }
    }
}

private struct Options: View {
    @ObservedObject var model: AppModel

    private var lockHint: String {
        switch model.lockMode {
        case .off: L("lock.offHint")
        case .onDemand: L("lock.onDemandHint")
        case .smooth: L("lock.smoothHint")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("settings.title")).font(.title3.bold())
                Spacer()
                ToolbarAction(L("settings.close"), "xmark", size: 13) { model.showOptions = false }
            }
            HStack {
                Text(L("settings.mode"))
                Spacer()
                Menu {
                    Picker(L("settings.mode"), selection: Binding(get: { model.rotation.alternate }, set: { value in
                        model.change { $0.alternate = value; $0.pending = [] }
                    })) {
                        Text(L("settings.alternate")).tag(true)
                        Text(L("settings.shuffle")).tag(false)
                    }.pickerStyle(.inline).labelsHidden()
                } label: {
                    Label(model.rotation.alternate ? L("settings.alternate") : L("settings.shuffle"),
                          systemImage: model.rotation.alternate ? "arrow.left.arrow.right" : "shuffle")
                }.menuStyle(.borderlessButton).fixedSize().tint(.primary).disabled(model.readOnly)
            }
            Text(model.rotation.alternate ? L("settings.alternateHint") : L("settings.shuffleHint"))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            sources(L("tab.personal"), model.personal, model.mineCount)
            sources(L("tab.apple"), model.apple, model.appleCount)
            Divider()
            HStack {
                Text(L("language.title"))
                Spacer()
                Picker(L("language.title"), selection: Binding(get: { model.language }, set: model.setLanguage)) {
                    ForEach(AppLanguage.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }.labelsHidden().pickerStyle(.menu).buttonStyle(.borderless).fixedSize()
                    .disabled(!model.canChangeLanguage)
            }
            settingRow(L("settings.login"), hint: L("settings.background")) {
                Toggle(L("settings.login"), isOn: Binding(get: { model.autoLaunch }, set: model.toggleLogin))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            settingRow(L("lock.play"), hint: lockHint) {
                if model.lockApprovalNeeded {
                    Button(L("lock.allow")) { model.openLockApproval() }
                        .buttonStyle(.link).controlSize(.small).fixedSize()
                        .help(L("lock.approve")).accessibilityLabel(L("lock.approve"))
                }
                Picker(L("lock.play"), selection: Binding(get: { model.lockMode }, set: model.setLockMode)) {
                    Text(L("lock.off")).tag(LockMode.off)
                    Text(L("lock.onDemand")).tag(LockMode.onDemand)
                    Text(L("lock.smooth")).tag(LockMode.smooth)
                }.labelsHidden().pickerStyle(.menu).buttonStyle(.borderless).fixedSize()
            }
            if model.lockMode == .smooth {
                settingRow(L("lock.display"), hint: L("lock.displayHint")) {
                    Picker(L("lock.display"), selection: Binding(get: { model.lockDisplayMinutes },
                                                                set: model.setLockDisplayMinutes)) {
                        Text(L("lock.displaySystem")).tag(0)
                        Text(AppModel.duration(5)).tag(5)
                        Text(AppModel.duration(15)).tag(15)
                        Text(L("lock.displayPower")).tag(-1)
                    }.labelsHidden().pickerStyle(.menu).buttonStyle(.borderless).fixedSize()
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 2) {
                ToolbarAction(L("settings.sync"), "arrow.triangle.2.circlepath", size: 14, text: true) { model.sync() }
                    .disabled(model.file.items.isEmpty || model.readOnly)
                ToolbarAction(L("settings.restore"), "arrow.uturn.backward", size: 14, text: true) {
                    model.showOptions = false
                    model.restore()
                }.disabled((!model.didBackup && !model.file.published) || model.readOnly)
                ToolbarAction(L("gallery.wallpaperSettings"), "arrow.up.forward.square", size: 14, text: true) { openWallpapers() }
            }.padding(.leading, -10)
        }
        // Recreate the native picker items when changing language inside this open popover.
        .id(model.language)
        .padding(20).frame(width: L10n.isChinese ? 355 : 380)
    }
    private func settingRow<Control: View>(_ title: String, hint: String,
                                           @ViewBuilder control: () -> Control) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title)
                Spacer(minLength: 4)
                control()
            }.disabled(model.busy)
            Text(hint).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    func sources(_ title: String, _ clips: [Clip], _ count: Int) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(count) / \(clips.count)").monospacedDigit().foregroundStyle(.secondary)
            Button(count == clips.count && count > 0 ? L("settings.deselect") : L("menu.selectAll")) { model.include(clips, count < clips.count) }
                .buttonStyle(.borderless).tint(.primary).frame(width: L10n.isChinese ? 62 : 84, alignment: .trailing).disabled(clips.isEmpty || model.readOnly)
        }
    }
}
