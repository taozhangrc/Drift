import SwiftUI
import AVKit
import Combine
import AppKit

func movieTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "--:--" }
    let value = Int(seconds)
    return String(format: "%02d:%02d", value / 60, value % 60)
}

struct Poster: View {
    let clip: Clip
    var large = false
    @State private var picture: NSImage?
    private static let thumbs = NSCache<NSURL, NSImage>()
    private static let frames: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 4
        return cache
    }()

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                LinearGradient(colors: [Color(red: 0.17, green: 0.37, blue: 0.48), Color(red: 0.04, green: 0.15, blue: 0.23)], startPoint: .top, endPoint: .bottomTrailing)
                if let image = picture {
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                } else {
                    Image(systemName: "mountain.2").foregroundStyle(.white.opacity(0.7)).font(.title)
                }
            }.frame(width: proxy.size.width, height: proxy.size.height).clipped()
        }.task(id: clip.id) {
            let key = clip.movie as NSURL
            if large, let cached = Self.frames.object(forKey: key) { picture = cached; return }
            let thumbnail = clip.thumbnail as NSURL
            if let cached = Self.thumbs.object(forKey: thumbnail) { picture = cached }
            else if let small = NSImage(contentsOf: clip.thumbnail) {
                Self.thumbs.setObject(small, forKey: thumbnail)
                picture = small
            } else { picture = nil }
            if !large && picture != nil { return }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: clip.movie))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = large ? CGSize(width: 2400, height: 1350) : CGSize(width: 560, height: 315)
            if let (cg, _) = try? await generator.image(at: .zero), !Task.isCancelled {
                let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                if large { Self.frames.setObject(image, forKey: key) }
                else { Self.thumbs.setObject(image, forKey: thumbnail) }
                picture = image
            }
        }
    }
}

// AVKit draws the video while SwiftUI provides the shared playback controls.
struct NativeMovieView: NSViewRepresentable {
    let player: AVPlayer?
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView(frame: .zero)
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.showsFullScreenToggleButton = false
        view.allowsPictureInPicturePlayback = false
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player = nil
    }
}

private struct PreviewVolume: View {
    let player: AVPlayer
    @State private var muted = false
    @State private var level: Float = 1
    private var silent: Bool { muted || level == 0 }

    var body: some View {
        HStack(spacing: 4) {
            ToolbarAction(silent ? L("preview.unmute") : L("preview.mute"), silent ? "speaker.slash.fill" :
                          (level < 0.4 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")) {
                if silent {
                    if level == 0 { player.volume = 0.5 }
                    player.isMuted = false
                } else {
                    player.isMuted = true
                }
            }
            Slider(value: Binding(get: { muted ? Float.zero : level }, set: {
                player.volume = $0
                if $0 > 0 { player.isMuted = false }
            }), in: 0...1)
                .controlSize(.small).tint(.secondary).frame(width: 84)
                .accessibilityLabel(L("preview.volume"))
        }
        // Windowed and full-screen controls share one player.
        .onReceive(player.publisher(for: \.isMuted).receive(on: RunLoop.main)) { muted = $0 }
        .onReceive(player.publisher(for: \.volume).receive(on: RunLoop.main)) { level = $0 }
    }
}

private struct MovieTimeline: View {
    let player: AVPlayer
    let duration: Double
    @State private var playing = false
    @State private var position = 0.0
    @State private var scrubbing = false
    @State private var resume = false
    @State private var observation: Any?

    var body: some View {
        HStack(spacing: 12) {
            ToolbarAction(playing ? L("preview.pause") : L("preview.play"), playing ? "pause.fill" : "play.fill", size: 14) {
                if playing { player.pause() }
                else {
                    if player.currentTime().seconds >= duration - 0.01 { player.seek(to: .zero) }
                    player.play()
                }
            }.keyboardShortcut(.space, modifiers: [])
            Text(movieTime(position))
            Slider(value: Binding(get: { position }, set: { next in
                position = next
                player.seek(to: CMTime(seconds: next, preferredTimescale: 60_000),
                            toleranceBefore: .zero, toleranceAfter: .zero)
            }), in: 0...max(0.001, duration), onEditingChanged: { editing in
                scrubbing = editing
                if editing { resume = player.rate != 0; player.pause() }
                else if resume { player.play() }
            }).controlSize(.small).tint(.secondary).accessibilityLabel(L("preview.position"))
            Text(movieTime(duration))
        }
        .monospacedDigit().font(.callout)
        .onReceive(player.publisher(for: \.rate).receive(on: RunLoop.main)) { playing = $0 != 0 }
        .onAppear {
            guard observation == nil else { return }
            let current = player.currentTime().seconds
            if current.isFinite { position = min(duration, max(0, current)) }
            playing = player.rate != 0
            observation = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 8), queue: .main) { value in
                if !scrubbing && value.seconds.isFinite { position = min(duration, max(0, value.seconds)) }
            }
        }
        .onDisappear {
            if let observation { player.removeTimeObserver(observation); self.observation = nil }
        }
    }
}

/// Keep the playback item and its timebase intact when changing presentation.
@MainActor private final class MovieScreen: ObservableObject {
    @Published private(set) var visible = false
    private var host: NSHostingView<FullMovie>?
    private var monitor: Any?

    func present(_ player: AVPlayer, duration: Double, audio: Bool) -> Bool {
        guard host == nil, let target = NSApp.keyWindow?.screen ?? NSScreen.main else { return false }
        let content = FullMovie(player: player, duration: duration, audio: audio) { [weak self] in self?.close() }
        let view = NSHostingView(rootView: content)
        view.sizingOptions = []
        view.frame = NSRect(origin: .zero, size: target.frame.size)
        guard view.enterFullScreenMode(target, withOptions: [.fullScreenModeAllScreens: false]) else { return false }
        host = view
        visible = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 || (event.modifierFlags.contains([.command, .control]) && event.charactersIgnoringModifiers == "f") {
                self?.close()
                return nil
            }
            return event
        }
        return true
    }
    func close() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        host?.exitFullScreenMode(options: nil)
        host = nil
        visible = false
    }
}

private struct FullMovie: View {
    let player: AVPlayer
    let duration: Double
    let audio: Bool
    let exit: () -> Void
    @State private var controls = true
    @State private var hide: Task<Void, Never>?
    private func reveal() {
        controls = true
        hide?.cancel()
        hide = Task {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            withAnimation(.easeOut(duration: 0.18)) { controls = false }
        }
    }
    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.overlay { NativeMovieView(player: player) }
            Color.clear.contentShape(Rectangle())
                .onTapGesture(count: 2, perform: exit)
                .onTapGesture { reveal() }
            HStack(spacing: 12) {
                MovieTimeline(player: player, duration: duration)
                if audio { PreviewVolume(player: player) }
                ToolbarAction(L("preview.exitFullScreen"), "arrow.down.right.and.arrow.up.left", size: 15, action: exit)
            }
            .padding(.horizontal, 15).padding(.vertical, 8).frame(maxWidth: 720)
            .glassEffect(.regular, in: Capsule()).padding(.bottom, 42)
            .opacity(controls ? 1 : 0)
        }
        .environment(\.colorScheme, .dark)
        .onContinuousHover { phase in if case .active = phase { reveal() } }
        .onAppear { reveal() }.onDisappear { hide?.cancel() }
    }
}

struct Playback: View {
    let clip: Clip
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var player: AVPlayer?
    @State private var mediaInfo = L("preview.loading")
    @StateObject private var screen = MovieScreen()
    @State private var duration: Double = 0
    @State private var hasAudio = false
    @State private var audioFailed = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(clip.title).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text(mediaInfo).foregroundStyle(.secondary).font(.caption).monospacedDigit()
                }
                Spacer(minLength: 4)
                if let player {
                    Group {
                        if hasAudio {
                            PreviewVolume(player: player)
                        } else if audioFailed {
                            Label(L("preview.audioUnavailable"), systemImage: "speaker.badge.exclamationmark")
                                .foregroundStyle(.secondary).font(.callout)
                        } else if model.canRestoreSound(clip) {
                            ToolbarAction(L("preview.restoreAudio"), "waveform.badge.plus", text: true) {
                                model.pendingRecovery = clip
                                dismiss()
                            }.disabled(model.busy || model.readOnly)
                        } else {
                            Label(L("preview.noAudio"), systemImage: "speaker.slash")
                                .foregroundStyle(.secondary).font(.callout)
                        }
                    }.fixedSize()
                    Divider().frame(height: 17)
                    DesktopControl(model: model, clip: clip, player: player)
                    ToolbarAction(L("preview.fullScreen"), "arrow.up.left.and.arrow.down.right", size: 14) {
                        if !screen.present(player, duration: duration, audio: hasAudio) {
                            model.problem = L("preview.fullScreenFailed")
                        }
                    }.keyboardShortcut("f", modifiers: [.command, .control])
                }
                ToolbarAction(L("preview.close"), "xmark", size: 13) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }.padding(.leading, 18).padding(.trailing, 10).padding(.vertical, 12)
            Color.black.aspectRatio(16/9, contentMode: .fit).overlay {
                NativeMovieView(player: screen.visible ? nil : player)
            }
            if let player {
                MovieTimeline(player: player, duration: duration)
                    .padding(.horizontal, 16).padding(.vertical, 6)
            }
        }
        .frame(width: min(900, (NSScreen.main?.visibleFrame.width ?? 1024) - 120))
        .modifier(AppFeedback(model: model, inPreview: true))
        .task(id: clip.id) { await start() }
        .onDisappear { screen.close(); player?.pause(); player?.replaceCurrentItem(with: nil); player = nil }
    }

    @MainActor private func start() async {
        do {
            let sound = model.recording(clip).flatMap { model.engine.library.availableAudio($0) }
            let asset: AVAsset
            do {
                asset = try await PreviewAudio.asset(movie: clip.movie, sound: sound)
            } catch {
                try Task.checkCancellation()
                guard sound != nil else { throw error }
                audioFailed = true
                asset = AVURLAsset(url: clip.movie)
            }
            let duration = try await asset.load(.duration).seconds
            guard let track = try await asset.loadTracks(withMediaType: .video).first,
                  duration.isFinite, duration > 0 else { throw MixError(L("preview.readFailed")) }
            let size = try await track.load(.naturalSize)
            let audible = try await !asset.loadTracks(withMediaType: .audio).isEmpty
            try Task.checkCancellation()
            mediaInfo = L("preview.details", Int(size.width), Int(size.height), movieTime(duration))
            self.duration = duration
            hasAudio = audible
            let av = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            av.isMuted = false
            player = av
            av.play()
        } catch is CancellationError { }
        catch { mediaInfo = L("preview.readFailed") }
    }
}
