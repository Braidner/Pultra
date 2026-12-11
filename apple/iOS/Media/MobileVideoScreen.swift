import AVFoundation
import SwiftUI

@MainActor
final class MobileMediaPlayback: ObservableObject {
    @Published var revision = 0
}

private struct MobileVideoPresentation: ViewModifier {
    @StateObject private var history = MobileMediaPlayback()

    func body(content: Content) -> some View {
        content.environmentObject(history)
    }
}

extension View {
    func mobileVideoPresentation() -> some View {
        modifier(MobileVideoPresentation())
    }
}

struct MobileOfflinePlaybackScreen: View {
    let video: OfflineVideo
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            MobileInlineVideo(api: nil, selection: .init(id: video.id, title: video.title, start: 0),
                              kindLabel: video.seriesTitle == nil ? "Фильм" : "Эпизод",
                              sectionTitle: video.seriesTitle, onStop: { dismiss() }, onEnded: { dismiss() })
                .aspectRatio(16 / 9, contentMode: .fit)
        }
        .navigationTitle(video.seriesTitle ?? video.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
    }
}

struct MobileInlineVideo: View {
    /// A saved title can play without a server or a playback session.
    let api: PultraAPI?
    let selection: MobileVideoSelection
    var kindLabel: String? = nil
    var facts: [String] = []
    var genres: [String] = []
    var posterURL: URL? = nil
    var backdropURL: URL? = nil
    var sectionTitle: String? = nil
    var previous: (() -> Void)? = nil
    var next: (() -> Void)? = nil
    let onStop: () -> Void
    let onEnded: () -> Void

    @StateObject private var controller = NativeVideoController()
    @EnvironmentObject private var history: MobileMediaPlayback
    @EnvironmentObject private var downloads: MobileOfflineStore
    @State private var playingFile: URL?
    @Environment(\.scenePhase) private var scene
    @State private var fullscreen = false
    @State private var openTask: Task<Void, Never>?
    @State private var ownsAudio = false
    @State private var wantsPlayback = true
    @State private var interrupted = false
    @State private var lastStatus: AVPlayer.TimeControlStatus = .paused

    var body: some View {
        ZStack {
            Color.black
            if !fullscreen { surface }
            if let item = controller.item {
                Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                    .onReceive(item.publisher(for: \.status)) { status in
                        if status == .failed { streamFailed() }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: item)) { _ in
                        streamFailed()
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)) { _ in
                        controller.reachedEnd()
                        onEnded()
                    }
            }
        }
        .background {
            VideoFullscreenPresentation(isPresented: $fullscreen, canRotateToFullscreen: controller.item != nil,
                                        content: surface, onDetach: stopSession)
        }
        .onAppear {
            if openTask == nil && controller.item == nil && controller.failure == nil { start() }
        }
        .onChange(of: downloads.localURL(for: selection.id)) { old, current in
            if let old, old == playingFile, current != old {
                stopSession()
                controller.failure = LocalVideoError.unavailable.localizedDescription
            }
        }
        .onChange(of: selection.id) { _, _ in start() }
        .onDisappear {
            // A fullscreen presentation keeps its owner alive even if UIKit forwards an appearance transition.
            guard !fullscreen else { return }
            stopSession()
            // The Downloads screen already disappears when its navigation route is popped.
            if api != nil { onStop() }
        }
        .onReceive(controller.player.publisher(for: \.timeControlStatus).removeDuplicates()) { status in
            guard lastStatus != status else { return }
            lastStatus = status
            if status == .playing { controller.playing(api: api) }
            if status == .paused { controller.reportProgress(api: api) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .pultraAudioWillPlay)) { _ in close() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification), perform: interruption)
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
            if note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                pause()
            }
        }
        .onChange(of: scene) { _, phase in
            if phase == .background { pause() }
        }
    }

    private var surface: PultraVideoSurface {
        PultraVideoSurface(controller: controller, title: selection.title, kindLabel: kindLabel,
                           facts: facts, genres: genres, posterURL: playingFile == nil ? posterURL : nil,
                           backdropURL: playingFile == nil ? backdropURL : nil, sectionTitle: sectionTitle,
                           fullscreen: fullscreen, previous: previous, next: next, togglePlayback: togglePlayback, seek: seek,
                           toggleFullscreen: { fullscreen.toggle() }, stop: close, retry: start)
    }

    private func start() {
        stopSession()
        wantsPlayback = true
        openTask = Task {
            do {
                let id = selection.id
                if let url = downloads.localURL(for: id) {
                    playingFile = url
                    try await controller.openLocal(url, resumeAt: downloads.persistedPosition(for: id),
                                                   savePosition: { [downloads] seconds in
                        if downloads.localURL(for: id) == url { downloads.updatePosition(seconds, for: id) }
                    }, shouldPlay: { wantsPlayback }, willPlay: prepareAudio)
                } else if let api {
                    try await controller.open(api: api, itemID: id, resumeAt: selection.start,
                                              shouldPlay: { wantsPlayback }, willPlay: prepareAudio)
                } else {
                    throw LocalVideoError.unavailable
                }
            } catch {
                guard !Task.isCancelled else { return }
                stopSession()
                controller.failure = error.localizedDescription
            }
        }
    }

    private func prepareAudio() throws {
        if wantsPlayback { try activateAudio() }
    }

    private func activateAudio() throws {
        NotificationCenter.default.post(name: .pultraVideoWillPlay, object: nil)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .moviePlayback)
        try session.setActive(true)
        ownsAudio = true
    }

    private func stopSession() {
        openTask?.cancel()
        openTask = nil
        interrupted = false
        wantsPlayback = false
        lastStatus = .paused
        let hadPlayback = controller.playback != nil
        let report = controller.stop(api: api)
        playingFile = nil
        if hadPlayback {
            Task { [history] in
                await report?.value
                history.revision += 1
            }
        }
        if ownsAudio {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            ownsAudio = false
        }
    }

    private func close() {
        stopSession()
        fullscreen = false
        onStop()
    }

    private func streamFailed() {
        let local = playingFile != nil
        stopSession()
        controller.failure = local ? LocalVideoError.unavailable.localizedDescription :
            "Плеер не смог прочитать поток с сервера. Проверьте подключение и повторите."
    }

    private func pause() {
        wantsPlayback = false
        interrupted = false
        controller.player.pause()
    }

    private func play() {
        guard controller.item != nil else { return }
        do {
            try activateAudio()
            wantsPlayback = true
            controller.player.play()
        } catch {
            stopSession()
            controller.failure = error.localizedDescription
        }
    }

    private func togglePlayback() {
        if controller.player.timeControlStatus == .paused { play() } else { pause() }
    }

    private func interruption(_ note: Notification) {
        guard ownsAudio, let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            interrupted = wantsPlayback
            wantsPlayback = false
            controller.player.pause()
        case .ended:
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            if interrupted && AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) && scene == .active {
                play()
            }
            interrupted = false
        @unknown default: break
        }
    }

    private func seek(_ seconds: Double) {
        guard let item = controller.player.currentItem, seconds.isFinite else { return }
        let duration = item.duration.seconds
        let target = max(0, duration.isFinite ? min(duration, seconds) : seconds)
        controller.player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                               toleranceBefore: .zero, toleranceAfter: .zero) { completed in
            Task { @MainActor in
                if completed && controller.player.currentItem === item { controller.reportProgress(api: api) }
            }
        }
    }
}
