import AVFoundation
import SwiftUI
import ImageIO

/// Both the library and the player edit the same two sets of images.
struct DesktopControl: View {
    @ObservedObject var model: AppModel
    let clip: Clip
    var player: AVPlayer? = nil
    @State private var open = false

    var body: some View {
        ToolbarAction("解锁图片", "photo.on.rectangle", size: 14, text: true) {
            player?.pause()
            open = true
        }
        .disabled(model.busy || model.readOnly)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            DesktopOptions(model: model, clip: clip, player: player, open: $open,
                           fixed: model.frameTargetFixed ?? (model.desktop.mode == .fixed))
                .onDisappear { if player != nil { model.frameTargetFixed = nil } }
        }
    }
}

private struct DesktopOptions: View {
    @ObservedObject var model: AppModel
    let clip: Clip
    let player: AVPlayer?
    @Binding var open: Bool
    @State var fixed: Bool
    private var position: Double { player?.currentTime().seconds ?? 0 }

    private var target: String? { fixed ? nil : clip.id }
    private var name: String? { fixed ? model.desktop.fixed : model.desktop.images[clip.id] }
    private var mode: DesktopPlan.Mode { fixed ? .fixed : .perVideo }
    private var active: Bool { mode == model.desktop.mode }
    private var imageURL: URL? { name.flatMap { model.imageStore.url($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("解锁后的桌面").font(.title3.bold())
                Spacer()
                ToolbarAction("关闭图片设置", "xmark", size: 12) { open = false }
            }
            Picker("解锁图片范围", selection: $fixed) {
                Text("按视频").tag(false)
                Text("固定一张").tag(true)
            }.labelsHidden().pickerStyle(.segmented)
            HStack(spacing: 12) {
                Group {
                    if let url = imageURL { DesktopThumbnail(url: url) }
                    else { Poster(clip: clip) }
                }
                .frame(width: 108, height: 61)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.primary.opacity(0.09)))
                VStack(alignment: .leading, spacing: 5) {
                    Text(fixed ? "所有航拍视频" : clip.title)
                        .lineLimit(1).truncationMode(.middle).font(.headline)
                    Text(name == nil ? "原生定格画面" :
                        (imageURL == nil ? "找不到图片" :
                            (active ? (fixed || model.currentID == clip.id ? "正在使用" : "切换到此视频时显示") : "已保存，未启用")))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 0) {
                ToolbarAction("选取图片…", "photo.badge.plus", size: 14, text: true) {
                    let id = target
                    open = false
                    Task { @MainActor in model.chooseImage(for: id) }
                }
                if player != nil {
                    ToolbarAction("截取当前帧", "viewfinder", size: 15, text: true) {
                        open = false
                        model.capture(clip, at: position, for: target)
                    }.disabled(!position.isFinite)
                } else {
                    ToolbarAction("预览选帧", "play.fill", size: 12, text: true) {
                        model.frameTargetFixed = fixed
                        open = false
                        Task { @MainActor in model.preview = clip }
                    }
                }
            }.padding(.horizontal, -10)
            if !active && (imageURL != nil || (!fixed && !model.desktop.images.isEmpty)) {
                ToolbarAction(fixed ? "启用固定图片" : "启用按视频显示", "checkmark.circle", size: 14, text: true) {
                    open = false
                    model.useDesktopMode(mode)
                }.padding(.leading, -10)
            }
            Divider()
            HStack(spacing: 4) {
                ToolbarAction("重置为原生", "arrow.counterclockwise", size: 13, text: true) {
                    open = false
                    model.clearImage(for: target)
                }.disabled(name == nil)
                if model.desktop.mode != .system {
                    Spacer(minLength: 0)
                    ToolbarAction("停用解锁图", "eye.slash", size: 13, text: true) {
                        open = false
                        model.useDesktopMode(.system)
                    }
                }
            }.padding(.horizontal, -10)
            Text((fixed ? "重置只移除通用图。" : "重置只移除此视频的解锁图。") + "停用会保留图片。Drift 需在菜单栏运行，退出后显示原生墙纸。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.primary)
        .padding(18).frame(width: 342)
    }
}

private struct DesktopThumbnail: View {
    let url: URL
    @State private var image: NSImage?
    var body: some View {
        GeometryReader { proxy in
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height).clipped()
            } else { Color.secondary.opacity(0.1) }
        }
        .task(id: url) {
            image = nil
            let sourceURL = url
            let result = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 400
                ] as CFDictionary)
            }.value
            if let result, !Task.isCancelled { image = NSImage(cgImage: result, size: .zero) }
        }
    }
}
