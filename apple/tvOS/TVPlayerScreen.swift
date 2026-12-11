import AVKit
import Combine
import SwiftUI

@MainActor
private final class TVPlaybackController: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var playback: TVPlayback?
    @Published var failure: String?
    private var started = false
    private var timeObserver: Any?
    private var reportTask: Task<Void, Never>?
    private var pendingProgress = false

    func open(api: TVAPI, itemID: String) async throws {
        failure = nil
        let result = try await api.playback(itemID: itemID)
        try Task.checkCancellation()
        playback = result
        player.replaceCurrentItem(with: result.item)
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 15, preferredTimescale: 600), queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.started, !self.pendingProgress else { return }
                self.send(.progress, api: api)
            }
        }
        player.play()
    }

    func playing(api: TVAPI) {
        guard playback != nil, !started else { return }
        started = true
        send(.start, api: api)
    }

    func stop(api: TVAPI) {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if started { send(.stop, api: api) }
        started = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        playback = nil
    }

    private func send(_ event: TVPlaybackEvent, api: TVAPI) {
        guard let playback else { return }
        let position = player.currentTime().seconds
        let duration = playback.item.duration.seconds
        let paused = player.rate == 0
        let previous = reportTask
        if event == .progress { pendingProgress = true }
        // Preserve start/progress/stop ordering even when the network is slow.
        reportTask = Task { [weak self] in
            await previous?.value
            try? await api.report(event, playback: playback,
                                  position: position.isFinite ? position : 0,
                                  duration: duration.isFinite ? duration : 0,
                                  paused: paused)
            if event == .progress { self?.pendingProgress = false }
        }
    }
}

struct TVPlayerScreen: View {
    let api: TVAPI
    let selection: TVSelection
    @EnvironmentObject private var session: TVSession
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = TVPlaybackController()
    @State private var retry = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let failure = controller.failure {
                VStack(spacing: 28) {
                    TVStatusMessage(title: selection.name, detail: failure)
                    HStack {
                        Button("Повторить") { retry += 1 }
                        Button("Назад") { dismiss() }
                    }
                }
            } else if let playback = controller.playback {
                VideoPlayer(player: controller.player)
                    .ignoresSafeArea()
                    .onReceive(controller.player.publisher(for: \.timeControlStatus)) { status in
                        if status == .playing { controller.playing(api: api) }
                    }
                    .onReceive(playback.item.publisher(for: \.status)) { status in
                        if status == .failed { showStreamError() }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: playback.item)) { _ in
                        showStreamError()
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: playback.item)) { _ in
                        dismiss()
                    }
            } else {
                ProgressView("Открываем «\(selection.name)»…")
            }
        }
        .task(id: retry) {
            do {
                try await controller.open(api: api, itemID: selection.id)
            } catch {
                guard !Task.isCancelled else { return }
                if !session.handleExpiredSession(error, from: api) { controller.failure = error.localizedDescription }
            }
        }
        .onDisappear { controller.stop(api: api) }
    }

    private func showStreamError() {
        controller.stop(api: api)
        controller.failure = "Плеер не смог прочитать поток. Проверьте доступность сервера и повторите."
    }
}
