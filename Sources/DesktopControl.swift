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
        ToolbarAction(L("desktop.title"), "photo.on.rectangle", size: 14, text: true) {
            player?.pause()
            open = true
        }
        .fixedSize(horizontal: true, vertical: false)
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
    private var active: Bool {
        guard mode == model.desktop.mode else { return false }
        guard fixed || model.currentID == clip.id, let imageURL else { return true }
        return model.appliedDesktopImage?.standardizedFileURL == imageURL.standardizedFileURL
    }
    private var imageURL: URL? { name.flatMap { model.imageStore.url($0) } }

    private var imageStatus: String {
        guard name != nil else { return L("desktop.defaultFrame") }
        guard imageURL != nil else { return L("desktop.missing") }
        guard active else { return L("desktop.inactive") }
        return fixed || model.currentID == clip.id ? L("desktop.inUse") : L("desktop.whenActive")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("desktop.afterUnlock")).font(.title3.bold())
                Spacer()
                ToolbarAction(L("desktop.close"), "xmark", size: 12) { open = false }
            }
            Picker(L("desktop.scope"), selection: $fixed) {
                Text(L("desktop.perVideo")).tag(false)
                Text(L("desktop.fixed")).tag(true)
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
                    Text(fixed ? L("desktop.allVideos") : clip.title)
                        .lineLimit(1).truncationMode(.middle).font(.headline)
                    Text(imageStatus).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 0) {
                ToolbarAction(L("desktop.chooseImage"), "photo.badge.plus", size: 14, text: true) {
                    let id = target
                    open = false
                    Task { @MainActor in model.chooseImage(for: id) }
                }
                if player != nil {
                    ToolbarAction(L("desktop.capture"), "viewfinder", size: 15, text: true) {
                        open = false
                        model.capture(clip, at: position, for: target)
                    }.disabled(!position.isFinite)
                } else {
                    ToolbarAction(L("desktop.pickFrame"), "play.fill", size: 12, text: true) {
                        model.frameTargetFixed = fixed
                        open = false
                        Task { @MainActor in model.preview = clip }
                    }
                }
            }.padding(.horizontal, -10)
            if !active && (imageURL != nil || (!fixed && !model.desktop.images.isEmpty)) {
                ToolbarAction(fixed ? L("desktop.useFixed") : L("desktop.usePerVideo"), "checkmark.circle", size: 14, text: true) {
                    open = false
                    model.useDesktopMode(mode)
                }.padding(.leading, -10)
            }
            Divider()
            HStack(spacing: 4) {
                ToolbarAction(L("desktop.reset"), "arrow.counterclockwise", size: 13, text: true) {
                    open = false
                    model.clearImage(for: target)
                }.disabled(name == nil)
                if model.desktop.mode != .system {
                    Spacer(minLength: 0)
                    ToolbarAction(L("desktop.disable"), "eye.slash", size: 13, text: true) {
                        open = false
                        model.useDesktopMode(.system)
                    }
                }
            }.padding(.horizontal, -10)
            Text(fixed ? L("desktop.helpFixed") : L("desktop.helpPerVideo"))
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
