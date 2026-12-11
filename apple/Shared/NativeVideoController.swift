import AVFoundation
import Combine

@MainActor
final class NativeVideoController: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var playback: MediaPlayback?
    @Published var failure: String?
    private var started = false
    private var timeObserver: Any?
    private var reportTask: Task<Void, Never>?
    private var pendingProgress = 0

    func open(api: PultraAPI, itemID: String, resumeAt seconds: Double = 0,
              shouldPlay: () -> Bool = { true }, willPlay: () throws -> Void = {}) async throws {
        failure = nil
        let result = try await api.playback(itemID: itemID)
        try Task.checkCancellation()
        try willPlay()
        playback = result
        player.replaceCurrentItem(with: result.item)
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 15, preferredTimescale: 600), queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.started, self.pendingProgress == 0, self.player.currentItem === result.item else { return }
                self.send(.progress, api: api)
            }
        }
        if seconds.isFinite && seconds > 0 {
            await player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
            try Task.checkCancellation()
            guard player.currentItem === result.item else { return }
        }
        if shouldPlay() { player.play() }
    }

    func playing(api: PultraAPI) {
        guard playback != nil, !started else { return }
        started = true
        send(.start, api: api)
    }

    func reportProgress(api: PultraAPI) {
        guard started else { return }
        send(.progress, api: api)
    }

    @discardableResult
    func stop(api: PultraAPI) -> Task<Void, Never>? {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player.pause()
        if started { send(.stop, api: api) }
        started = false
        player.replaceCurrentItem(with: nil)
        playback = nil
        return reportTask
    }

    private func send(_ event: MediaPlaybackEvent, api: PultraAPI) {
        guard let playback else { return }
        let position = player.currentTime().seconds
        let duration = playback.item.duration.seconds
        let paused = player.rate == 0
        let previous = reportTask
        if event == .progress { pendingProgress += 1 }
        // Preserve start/progress/stop ordering even when the network is slow.
        reportTask = Task { [weak self] in
            await previous?.value
            try? await api.report(event, playback: playback,
                                  position: position.isFinite ? position : 0,
                                  duration: duration.isFinite ? duration : 0,
                                  paused: paused)
            if event == .progress { self?.pendingProgress -= 1 }
        }
    }
}
