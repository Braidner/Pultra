import AVFoundation
import MediaPlayer
import SwiftUI

struct AudioQueueTrack: Identifiable, Hashable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let duration: Double
    var coverURL: URL? = nil
}

extension Notification.Name {
    static let pultraAudioWillPlay = Notification.Name("PultraAudioWillPlay")
}

private extension PultraAPI {
    func musicStreamURL(trackID: String) async throws -> URL {
        struct Ticket: Decodable { let url: String }
        guard trackID.range(of: #"^(?:[\da-fA-F]{32}|[\da-fA-F]{8}(?:-[\da-fA-F]{4}){3}-[\da-fA-F]{12})$"#,
                            options: .regularExpression) != nil else { throw PultraAPIError.malformedResponse }
        let ticket: Ticket = try await post("api/music/tracks/\(trackID)/play")
        guard ticket.url.range(of: #"^/api/music/stream/[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil,
              let url = URL(string: ticket.url, relativeTo: server.url)?.absoluteURL,
              server.contains(url) else { throw PultraAPIError.malformedResponse }
        return url
    }
}

@MainActor
final class NativeAudioPlayer: ObservableObject {
    @Published private(set) var queue: [AudioQueueTrack] = []
    @Published private(set) var index = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var problem: String?
    @Published private(set) var artwork: UIImage?

    var currentTrack: AudioQueueTrack? { queue.indices.contains(index) ? queue[index] : nil }
    var hasNext: Bool { index + 1 < queue.count }

    private let player = AVPlayer()
    private var api: PultraAPI?
    private var streamTask: Task<Void, Never>?
    private var coverTask: Task<Void, Never>?
    private var coverURL: URL?
    private var status: NSKeyValueObservation?
    private var timeControl: NSKeyValueObservation?
    private var clock: Any?
    private var itemObservers: [NSObjectProtocol] = []
    private var sessionObservers: [NSObjectProtocol] = []
    private var commands: [(MPRemoteCommand, Any)] = []
    private var resumeAfterInterruption = false
    private var atEnd = false
    private var pendingSeek: Double?
    private var streamCanRetry = true
    private var issuedAt: Date?
    private var remoteGeneration = 0

    init() {
        let center = NotificationCenter.default
        sessionObservers.append(center.addObserver(forName: .pultraVideoWillPlay, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pause()
                self?.releaseRemoteControls()
            }
        })
        sessionObservers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            MainActor.assumeIsolated {
                guard let self else { return }
                if type == AVAudioSession.InterruptionType.began.rawValue {
                    let shouldResume = self.isPlaying
                    self.pause()
                    self.resumeAfterInterruption = shouldResume
                } else if type == AVAudioSession.InterruptionType.ended.rawValue {
                    if self.resumeAfterInterruption && AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) {
                        self.resume()
                    }
                    self.resumeAfterInterruption = false
                }
            }
        })
        sessionObservers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            if (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                MainActor.assumeIsolated { self?.pause() }
            }
        })
    }

    deinit {
        streamTask?.cancel()
        coverTask?.cancel()
        if let clock { player.removeTimeObserver(clock) }
        for observer in sessionObservers + itemObservers { NotificationCenter.default.removeObserver(observer) }
        for (command, target) in commands { command.removeTarget(target) }
    }

    func play(tracks: [AudioQueueTrack], at selection: Int, api: PultraAPI) {
        guard tracks.indices.contains(selection) else { return }
        self.api = api
        queue = tracks
        startTrack(selection, playing: true)
    }

    func select(_ selection: Int) {
        guard queue.indices.contains(selection) else { return }
        startTrack(selection, playing: true)
    }

    func next() {
        if hasNext { startTrack(index + 1, playing: isPlaying) }
    }

    func previous() {
        if elapsed > 3 || index == 0 { seek(to: 0) }
        else { startTrack(index - 1, playing: isPlaying) }
    }

    func toggle() { isPlaying ? pause() : resume() }

    func seek(to seconds: Double) {
        guard currentTrack != nil, seconds.isFinite else { return }
        elapsed = min(max(0, seconds), duration)
        atEnd = false
        if player.currentItem?.status == .readyToPlay {
            player.seek(to: CMTime(seconds: elapsed, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        } else {
            pendingSeek = elapsed
        }
        updateNowPlaying()
    }

    func stop() {
        disconnectItem()
        coverTask?.cancel()
        coverTask = nil
        api = nil
        queue = []
        index = 0
        coverURL = nil
        artwork = nil
        isPlaying = false
        isLoading = false
        problem = nil
        elapsed = 0
        duration = 0
        resumeAfterInterruption = false
        if !commands.isEmpty {
            releaseRemoteControls()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func startTrack(_ selection: Int, playing: Bool, position: Double = 0, retryStream: Bool = true) {
        guard let api else { return }
        disconnectItem()
        index = selection
        let track = queue[selection]
        elapsed = position
        pendingSeek = position > 0 ? position : nil
        streamCanRetry = retryStream
        issuedAt = nil
        duration = track.duration.isFinite ? max(0, track.duration) : 0
        problem = nil
        atEnd = false
        isPlaying = playing
        isLoading = true
        if playing { announcePlayback() }
        loadCover(track.coverURL)
        updateNowPlaying()
        streamTask = Task { [weak self] in
            do {
                let url = try await api.musicStreamURL(trackID: track.id)
                try Task.checkCancellation()
                self?.issuedAt = Date()
                self?.attach(AVPlayerItem(url: url))
            } catch {
                guard !Task.isCancelled else { return }
                if let apiError = error as? PultraAPIError {
                    self?.fail(apiError.statusCode == 403 ? "Проверьте привязку Jellyfin и войдите в Pultra заново." : apiError.localizedDescription)
                } else {
                    self?.fail("Не удалось загрузить трек. Проверьте соединение с сервером.")
                }
            }
        }
    }

    private func attach(_ item: AVPlayerItem) {
        player.replaceCurrentItem(with: item)
        status = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, self.player.currentItem === item else { return }
                switch item.status {
                case .readyToPlay:
                    if item.duration.seconds.isFinite && item.duration.seconds > 0 { self.duration = item.duration.seconds }
                    self.isLoading = false
                    if let pending = self.pendingSeek { self.pendingSeek = nil; self.seek(to: pending) }
                    if self.isPlaying { self.startOutput() }
                    self.updateNowPlaying()
                case .failed: self.streamFailed(item)
                default: break
                }
            }
        }
        timeControl = player.observe(\.timeControlStatus, options: [.new]) { [weak self, weak item] _, _ in
            Task { @MainActor in
                guard let self, let item, self.player.currentItem === item, item.status == .readyToPlay else { return }
                self.isLoading = self.isPlaying && self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                self.updateNowPlaying()
            }
        }
        clock = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self, weak item] time in
            MainActor.assumeIsolated {
                guard let self, let item, self.player.currentItem === item, self.pendingSeek == nil, time.seconds.isFinite else { return }
                self.elapsed = max(0, time.seconds)
            }
        }
        let center = NotificationCenter.default
        itemObservers.append(center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self, weak item] _ in
            MainActor.assumeIsolated {
                guard let self, let item, self.player.currentItem === item else { return }
                if self.hasNext && self.isPlaying { self.next() }
                else { self.atEnd = true; self.pause() }
            }
        })
        itemObservers.append(center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self, weak item] _ in
            MainActor.assumeIsolated {
                if let self, let item, self.player.currentItem === item { self.streamFailed(item) }
            }
        })
    }

    private func streamFailed(_ item: AVPlayerItem) {
        // A rebooted server drops its in-memory tickets. Try one new grant at the last playhead.
        if isPlaying && streamCanRetry {
            let failedAt = item.currentTime().seconds
            let position = max(elapsed, failedAt.isFinite ? failedAt : 0)
            startTrack(index, playing: true, position: position, retryStream: false)
        } else {
            fail("Не удалось воспроизвести аудиофайл. Проверьте доступ к серверу и повторите.")
        }
    }

    private func disconnectItem() {
        streamTask?.cancel()
        streamTask = nil
        status = nil
        timeControl = nil
        if let clock { player.removeTimeObserver(clock); self.clock = nil }
        for observer in itemObservers { NotificationCenter.default.removeObserver(observer) }
        itemObservers.removeAll()
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    private func announcePlayback() {
        NotificationCenter.default.post(name: .pultraAudioWillPlay, object: nil)
        installRemoteControls()
    }

    private func resume() {
        guard currentTrack != nil, !isPlaying else { return }
        // The server issues a two-hour stream ticket. A long pause should obtain a fresh one.
        if problem != nil || issuedAt.map({ Date().timeIntervalSince($0) >= 2 * 60 * 60 }) == true {
            startTrack(index, playing: true, position: atEnd ? 0 : elapsed)
        } else {
            announcePlayback()
            isPlaying = true
            if atEnd { seek(to: 0) }
            if player.currentItem?.status == .readyToPlay { startOutput() }
            updateNowPlaying()
        }
    }

    private func startOutput() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            player.play()
        } catch { fail("Не удалось включить вывод звука на этом устройстве.") }
    }

    private func pause() {
        resumeAfterInterruption = false
        player.pause()
        isPlaying = false
        isLoading = false
        updateNowPlaying()
    }

    private func fail(_ message: String) {
        pause()
        problem = message
    }

    private func loadCover(_ url: URL?) {
        if url == coverURL { return }
        coverTask?.cancel()
        coverURL = url
        artwork = nil
        guard let url, api?.server.contains(url) == true else { return }
        coverTask = Task { [weak self] in
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  !Task.isCancelled, self?.coverURL == url else { return }
            self?.artwork = UIImage(data: data)
            self?.updateNowPlaying()
        }
    }

    private func installRemoteControls() {
        guard commands.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()
        let generation = remoteGeneration
        func bind(_ command: MPRemoteCommand, _ run: @escaping @MainActor (NativeAudioPlayer, MPRemoteCommandEvent) -> Void) {
            let target = command.addTarget { [weak self] event in
                Task { @MainActor in
                    if let self, self.remoteGeneration == generation { run(self, event) }
                }
                return .success
            }
            commands.append((command, target))
        }
        bind(center.playCommand) { owner, _ in owner.resume() }
        bind(center.pauseCommand) { owner, _ in owner.pause() }
        bind(center.togglePlayPauseCommand) { owner, _ in owner.toggle() }
        bind(center.nextTrackCommand) { owner, _ in owner.next() }
        bind(center.previousTrackCommand) { owner, _ in owner.previous() }
        bind(center.changePlaybackPositionCommand) { owner, event in
            if let seek = event as? MPChangePlaybackPositionCommandEvent { owner.seek(to: seek.positionTime) }
        }
    }

    private func releaseRemoteControls() {
        guard !commands.isEmpty else { return }
        remoteGeneration += 1
        for (command, target) in commands { command.removeTarget(target) }
        commands.removeAll()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func updateNowPlaying() {
        guard let track = currentTrack, !commands.isEmpty else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title, MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album, MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: Double(player.rate),
            MPNowPlayingInfoPropertyPlaybackQueueIndex: index, MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count
        ]
        if let artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artwork.size) { _ in artwork }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
