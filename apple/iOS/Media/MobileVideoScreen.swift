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

struct MobileInlineVideo: View {
    let api: PultraAPI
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
            if let item = controller.playback?.item {
                Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                    .onReceive(item.publisher(for: \.status)) { status in
                        if status == .failed { streamFailed() }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: item)) { _ in
                        streamFailed()
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)) { _ in
                        onEnded()
                    }
            }
        }
        .background {
            VideoFullscreenPresentation(isPresented: $fullscreen, canRotateToFullscreen: controller.playback != nil,
                                        content: surface, onDetach: stopSession)
        }
        .onAppear {
            if openTask == nil && controller.playback == nil && controller.failure == nil { start() }
        }
        .onChange(of: selection.id) { _, _ in start() }
        .onDisappear {
            // A fullscreen presentation keeps its owner alive even if UIKit forwards an appearance transition.
            guard !fullscreen else { return }
            stopSession()
            onStop()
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
                           facts: facts, genres: genres, posterURL: posterURL, backdropURL: backdropURL,
                           sectionTitle: sectionTitle, fullscreen: fullscreen, previous: previous, next: next, togglePlayback: togglePlayback, seek: seek,
                           toggleFullscreen: { fullscreen.toggle() }, stop: close, retry: start)
    }

    private func start() {
        stopSession()
        wantsPlayback = true
        openTask = Task {
            do {
                try await controller.open(api: api, itemID: selection.id, resumeAt: selection.start,
                                          shouldPlay: { wantsPlayback }) {
                    if wantsPlayback { try activateAudio() }
                }
            } catch {
                guard !Task.isCancelled else { return }
                stopSession()
                controller.failure = error.localizedDescription
            }
        }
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
        stopSession()
        controller.failure = "Плеер не смог прочитать поток с сервера. Проверьте подключение и повторите."
    }

    private func pause() {
        wantsPlayback = false
        interrupted = false
        controller.player.pause()
    }

    private func play() {
        guard controller.playback != nil else { return }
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
