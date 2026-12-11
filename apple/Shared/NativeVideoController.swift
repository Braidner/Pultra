import AVFoundation
import Combine

@MainActor
final class NativeVideoController: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var item: AVPlayerItem?
    private(set) var playback: MediaPlayback?
    @Published var failure: String?
    private var started = false
    private var timeObserver: Any?
    private var reportTask: Task<Void, Never>?
    private var pendingProgress = 0
    private var savePosition: ((Double) -> Void)?

    func open(api: PultraAPI, itemID: String, resumeAt seconds: Double = 0,
              shouldPlay: () -> Bool = { true }, willPlay: () throws -> Void = {}) async throws {
        failure = nil
        let result = try await api.playback(itemID: itemID)
        try Task.checkCancellation()
        try willPlay()
        playback = result
        try await attach(result.item, resumeAt: seconds, api: api, shouldPlay: shouldPlay)
    }

    func openLocal(_ url: URL, resumeAt seconds: Double, savePosition: @escaping (Double) -> Void,
                   shouldPlay: () -> Bool = { true }, willPlay: () throws -> Void = {}) async throws {
        failure = nil
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else {
            throw LocalVideoError.unavailable
        }
        let asset = AVURLAsset(url: url)
        if url.pathExtension.lowercased() == "movpkg", asset.assetCache?.isPlayableOffline != true {
            throw LocalVideoError.unavailable
        }
        guard try await asset.load(.isPlayable) else { throw LocalVideoError.unavailable }
        try Task.checkCancellation()
        try willPlay()
        self.savePosition = savePosition
        try await attach(AVPlayerItem(asset: asset), resumeAt: seconds, api: nil, shouldPlay: shouldPlay)
    }

    private func attach(_ newItem: AVPlayerItem, resumeAt seconds: Double, api: PultraAPI?,
                        shouldPlay: () -> Bool) async throws {
        item = newItem
        player.replaceCurrentItem(with: newItem)
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 15, preferredTimescale: 600), queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.started, self.pendingProgress == 0, self.item === newItem else { return }
                self.reportProgress(api: api)
            }
        }
        if seconds.isFinite && seconds > 0 {
            await player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                              toleranceBefore: .zero, toleranceAfter: .zero)
            try Task.checkCancellation()
            guard item === newItem else { return }
        }
        if shouldPlay() { player.play() }
    }

    func playing(api: PultraAPI?) {
        guard item != nil, !started else { return }
        started = true
        if playback != nil, let api { send(.start, api: api) }
    }

    func reportProgress(api: PultraAPI?) {
        guard started else { return }
        if savePosition != nil {
            persistLocalTime()
        } else if let api {
            send(.progress, api: api)
        }
    }

    func reachedEnd() {
        // Completion wins over the final pause notification and disappearance callbacks.
        savePosition?(0)
        savePosition = nil
    }

    private func persistLocalTime() {
        let seconds = player.currentTime().seconds
        if seconds.isFinite { savePosition?(max(0, seconds)) }
    }

    @discardableResult
    func stop(api: PultraAPI?) -> Task<Void, Never>? {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player.pause()
        if started {
            if savePosition != nil { persistLocalTime() }
            if playback != nil, let api { send(.stop, api: api) }
        }
        started = false
        savePosition = nil
        player.replaceCurrentItem(with: nil)
        item = nil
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

enum LocalVideoError: LocalizedError {
    case unavailable

    var errorDescription: String? { "Сохранённая копия недоступна. Загрузите видео повторно." }
}
