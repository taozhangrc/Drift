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
            Button("知道了") { model.problem = nil }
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
                        Text("松开以导入视频").font(.title2.weight(.semibold))
                        Text("支持 MOV、MP4 和 M4V").foregroundStyle(.white.opacity(0.8))
                    }.foregroundStyle(.white)
                }.allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty && !model.busy else { return false }
            Task { @MainActor in model.startImport(urls) }
            return true
        } isTargeted: { targeted = $0 }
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
                        ToolbarAction("重新读取资料库", "arrow.clockwise", size: 14) {
                            model.reload()
                            model.say("已刷新资料库")
                        }.disabled(model.busy)
                        Divider().frame(height: 15)
                        ToolbarAction("导入视频", "plus", size: 13, text: true) { model.browse() }
                            .disabled(model.busy || model.readOnly)
                    }
                }.padding(.top, 14)
                Spacer()
                if let clip = model.selected {
                    HStack(spacing: 8) {
                        Image(systemName: model.isMine(clip) ? "film" : "apple.logo")
                        Text(model.isMine(clip) ? "我的视频" : "Apple 航拍")
                        if !details.isEmpty { Text("·"); Text(details).monospacedDigit() }
                        if model.currentID == clip.id {
                            Text("·")
                            Label("使用中", systemImage: "checkmark.circle")
                        }
                    }.font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                    Text(clip.title).font(.system(size: 38, weight: .bold)).lineLimit(1).minimumScaleFactor(0.65).padding(.vertical, 9)
                    HStack(spacing: 10) {
                        GlassGroup {
                            ToolbarAction("预览", "play.fill", size: 12, text: true) { model.preview = clip }
                            Divider().frame(height: 15)
                            ToolbarAction("设为墙纸", "display", size: 14, text: true) { model.apply(clip) }
                                .disabled(model.busy || model.readOnly)
                            if model.isMine(clip) {
                                Divider().frame(height: 15)
                                ToolbarAction("移除 Drift 中的副本", "trash", size: 14) { model.remove(clip) }
                                    .disabled(model.busy || model.readOnly)
                            }
                        }
                        GlassGroup { DesktopControl(model: model, clip: clip) }
                        Spacer()
                        if let i = model.visible.firstIndex(where: { $0.id == clip.id }), model.visible.count > 1 {
                            GlassGroup {
                                ToolbarAction("上一段", "chevron.left", size: 13) { model.move(-1) }
                                Text(String(format: "%02d  /  %02d", i+1, model.visible.count))
                                    .font(.system(size: 12, weight: .medium, design: .rounded)).monospacedDigit()
                                    .padding(.horizontal, 3)
                                ToolbarAction("下一段", "chevron.right", size: 13) { model.move(1) }
                            }
                        }
                    }
                } else {
                    Text("把喜欢的风景留在桌面").font(.title.weight(.bold))
                    Text("拖入本地视频，或在系统设置中下载一段航拍。").padding(.top, 10)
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
                            Text(group.rawValue).font(.system(size: 13, weight: model.filter == group ? .semibold : .medium))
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
                    TextField("搜索视频", text: $model.search).textFieldStyle(.plain).frame(width: 110)
                    if !model.search.isEmpty {
                        Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.plain).help("清除搜索")
                    }
                }.padding(.horizontal,11).frame(height: 28).background(.secondary.opacity(0.09),in: Capsule())
            }.padding(.horizontal, 26).padding(.top, 16).padding(.bottom, 6)
            if model.visible.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: model.search.isEmpty ? "film.stack" : "magnifyingglass").font(.system(size: 30)).foregroundStyle(.secondary)
                    if !model.search.isEmpty {
                        Text("没有找到匹配的视频").font(.headline)
                        Button("清除搜索") { model.search = "" }
                    } else if model.filter == .selected {
                        Text("勾选视频右上角，将它加入轮换").font(.headline)
                        Button("浏览全部视频") { model.filter = .all }
                    } else if model.filter == .apple {
                        Text("暂无已下载的 Apple 航拍").font(.headline)
                        Button("打开系统墙纸设置") { openWallpapers() }
                    } else {
                        Text("拖入 MOV、MP4 或 M4V 视频").font(.headline)
                        Text("Drift 会生成适配锁屏的副本，保留原始文件。").foregroundStyle(.secondary)
                        Button("选择视频…") { model.browse() }.disabled(model.busy || model.readOnly)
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
                        .help(inMix ? "从轮换中排除" : "加入轮换").accessibilityLabel(inMix ? "从轮换中排除" : "加入轮换")
                }
                .overlay {
                    if hovered {
                        ToolbarAction("预览视频", "play.fill", size: 14) { model.preview = clip }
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
            Button("预览") { model.preview = clip }
            Button("设为墙纸") { model.apply(clip) }.disabled(model.busy || model.readOnly)
            Button(inMix ? "从轮换中排除" : "加入轮换") { model.toggle(clip) }.disabled(model.busy || model.readOnly)
            if model.desktop.images[clip.id] != nil {
                Button("将此视频的解锁图重置为原生") { model.clearImage(for: clip.id) }
                    .disabled(model.busy || model.readOnly)
            }
            if model.isMine(clip) {
                Divider()
                if model.canRestoreSound(clip) {
                    Button("从原视频补回原声…") { model.restoreSound(clip) }
                        .disabled(model.busy || model.readOnly)
                }
                Button("在访达中显示副本") { NSWorkspace.shared.activateFileViewerSelecting([clip.movie]) }
                Button("移除副本…", role: .destructive) { model.remove(clip) }.disabled(model.busy || model.readOnly)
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
                    ToolbarAction("取消导入", "xmark", size: 14) { model.cancel() }
                } else {
                    ProgressView().controlSize(.small)
                    Text(model.importLabel.isEmpty ? "正在更新墙纸…" : model.importLabel)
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
                                Text(model.mineCount > 0 && model.appleCount > 0 ? "混合轮换" : "视频轮换").font(.system(size: 14, weight: .semibold))
                                if model.rotation.enabled {
                                    Image(systemName: "waveform").symbolEffect(.variableColor.iterative).foregroundStyle(.secondary)
                                }
                            }
                            Text(model.rotation.enabled ? model.status : "已选 \(model.chosen.count) 段  ·  " + model.status)
                                .lineLimit(1).font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.76))
                        }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help("查看轮换列表").accessibilityLabel("查看已选轮换视频")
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
                        Text("每 " + AppModel.duration(model.rotation.minutes))
                    }.font(.system(size: 13, weight: .medium)).fixedSize().frame(height: 32).contentShape(Rectangle())
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(.primary).disabled(model.readOnly)
                Divider().frame(height: 20)
                HStack(spacing: 6) {
                    ToolbarAction(model.rotation.enabled ? "暂停轮换" : "开启轮换",
                                  model.rotation.enabled ? "pause.fill" : "play.fill", size: 18) {
                        if model.rotation.enabled { model.pause() } else { model.advance() }
                    }.disabled(model.readOnly)
                    if model.rotation.enabled {
                        ToolbarAction("立即切换到下一段", "forward.end.fill", size: 15) { model.advance() }
                            .disabled(model.readOnly)
                    }
                    ToolbarAction("轮换设置和恢复", "slider.horizontal.3", size: 16) { model.showOptions.toggle() }
                        .popover(isPresented: $model.showOptions, arrowEdge: .top) { Options(model: model) }
                }
            }
        }.padding(.leading, 18).padding(.trailing, 14).frame(maxWidth: 594, minHeight: 60, maxHeight: 60)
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
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("轮换设置").font(.title3.bold())
                Spacer()
                ToolbarAction("关闭设置", "xmark", size: 13) { model.showOptions = false }
            }
            HStack {
                Text("轮换方式")
                Spacer()
                Menu {
                    Picker("轮换方式", selection: Binding(get: { model.rotation.alternate }, set: { value in
                        model.change { $0.alternate = value; $0.pending = [] }
                    })) {
                        Text("两组交替").tag(true)
                        Text("全部随机").tag(false)
                    }.pickerStyle(.inline).labelsHidden()
                } label: {
                    Label(model.rotation.alternate ? "两组交替" : "全部随机",
                          systemImage: model.rotation.alternate ? "arrow.left.arrow.right" : "shuffle")
                }.menuStyle(.borderlessButton).fixedSize().tint(.primary).disabled(model.readOnly)
            }
            Text(model.rotation.alternate ? "个人视频与 Apple 航拍交替播放。只选一组时，在组内随机切换。" : "将所有勾选的视频打乱顺序，每轮播完再重新排列。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            sources("我的视频", model.personal, model.mineCount)
            sources("Apple 航拍", model.apple, model.appleCount)
            Divider()
            HStack {
                Text("登录时打开 Drift")
                Spacer()
                Toggle("登录时打开 Drift", isOn: Binding(get: { model.autoLaunch }, set: { model.toggleLogin($0) }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            Text("轮换或使用解锁图片时，关窗后 Drift 会留在菜单栏。退出应用后恢复系统画面。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            VStack(alignment: .leading, spacing: 2) {
                ToolbarAction("同步到系统墙纸", "arrow.triangle.2.circlepath", size: 14, text: true) { model.sync() }
                    .disabled(model.file.items.isEmpty || model.readOnly)
                ToolbarAction("恢复原墙纸…", "arrow.uturn.backward", size: 14, text: true) {
                    model.showOptions = false
                    model.restore()
                }.disabled((!model.didBackup && !model.file.published) || model.readOnly)
                ToolbarAction("打开系统墙纸设置", "arrow.up.forward.square", size: 14, text: true) { openWallpapers() }
            }.padding(.leading, -10)
        }.padding(20).frame(width: 355)
    }
    func sources(_ title: String, _ clips: [Clip], _ count: Int) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(count) / \(clips.count)").monospacedDigit().foregroundStyle(.secondary)
            Button(count == clips.count && count > 0 ? "取消全选" : "全选") { model.include(clips, count < clips.count) }
                .buttonStyle(.borderless).tint(.primary).frame(width: 62, alignment: .trailing).disabled(clips.isEmpty || model.readOnly)
        }
    }
}
