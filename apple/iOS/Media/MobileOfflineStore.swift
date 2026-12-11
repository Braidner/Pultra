import AVFoundation
import Combine
import Foundation
import UIKit

struct OfflineVideo: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    var seriesTitle: String? = nil
}

struct OfflineEntry: Codable, Identifiable {
    enum Phase: String, Codable { case downloading, ready, failed }

    let video: OfflineVideo
    var phase: Phase
    var fraction: Double = 0
    var message: String?
    fileprivate var attempt = UUID()
    fileprivate var package: String?
    fileprivate var position: Double = 0
    fileprivate var duration: Double?
    var id: String { video.id }
}

@MainActor
final class MobileOfflineStore: ObservableObject {
    private let api: PultraAPI
    private let downloads: OfflineDownloads
    private var subscription: AnyCancellable?

    init(api: PultraAPI) {
        self.api = api
        downloads = .account(api.offlineAccountKey)
        subscription = downloads.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    var entries: [OfflineEntry] { downloads.entries }
    func start(_ video: OfflineVideo) { downloads.start(video, api: api) }
    func cancel(id: String) {
        if entry(for: id)?.phase == .downloading { downloads.remove(id) }
    }
    func remove(id: String) { downloads.remove(id) }
    func entry(for id: String) -> OfflineEntry? { downloads.entry(id) }
    func localURL(for id: String) -> URL? { downloads.localURL(id) }
    func persistedPosition(for id: String) -> Double { downloads.entry(id)?.position ?? 0 }
    func updatePosition(_ seconds: Double, for id: String) { downloads.updatePosition(seconds, id: id) }

    static func handleBackgroundEvents(identifier: String, completion: @escaping () -> Void) {
        OfflineDownloads.handleBackgroundEvents(identifier: identifier, completion: completion)
    }
}

private extension PultraAPI {
    func offlineAsset(itemID: String) async throws -> AVURLAsset {
        struct Grant: Decodable { let linked: Bool; let nativeUrl: String? }
        guard let expected = Self.canonicalItemID(itemID) else { throw PultraAPIError.invalidID }
        let grant: Grant = try await get("api/media/play/\(itemID)", query: [.init(name: "native", value: "1")])
        guard grant.linked else { throw PultraAPIError.jellyfinLinkRequired }
        guard let path = grant.nativeUrl, path.hasPrefix("/api/media/hls/"),
              let components = URLComponents(string: path), components.fragment == nil,
              !components.percentEncodedPath.contains("%"), !components.path.contains("\\"),
              !components.path.contains("//"),
              let url = URL(string: path, relativeTo: server.url)?.absoluteURL, server.contains(url),
              url.pathExtension.lowercased() == "m3u8" else { throw PultraAPIError.unavailablePlayback }
        let parts = components.path.split(separator: "/")
        let credentials = ["api_key", "apikey", "x-emby-token", "access_token", "authorization"]
        guard parts.count >= 7, !parts.contains("."), !parts.contains(".."), String(parts[3]) != token,
              parts[4].lowercased() == "videos", Self.canonicalItemID(String(parts[5])) == expected,
              ticketItem(parts[3]) == expected,
              !(components.queryItems ?? []).contains(where: { credentials.contains($0.name.lowercased()) })
        else { throw PultraAPIError.unavailablePlayback }
        // The background daemon reopens the manifest independently. The server rewrites every
        // resource into this same item-scoped grant. Neither an app JWT nor cookies are needed.
        let limits: AVAssetReferenceRestrictions = [.forbidCrossSiteReference, .forbidRemoteReferenceToLocal]
        return AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: limits.rawValue])
    }

    // The server verifies the signature on every resource. Here check that the grant describes
    // the requested title before handing its URL to the system's persistent background service.
    private func ticketItem(_ ticket: Substring) -> String? {
        struct Claims: Decodable { let itemId: String }
        let fields = ticket.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 3, fields.allSatisfy({ !$0.isEmpty }) else { return nil }
        var payload = fields[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload), let claims = try? JSONDecoder().decode(Claims.self, from: data)
        else { return nil }
        return Self.canonicalItemID(claims.itemId)
    }
}

// A background session can outlive both its screen and its user's login. Its delegate owns
// one account's private index. Only a foreground store supplies credentials for a new grant.
@MainActor
private final class OfflineDownloads: NSObject, ObservableObject, @preconcurrency AVAssetDownloadDelegate {
    private static let prefix = (Bundle.main.bundleIdentifier ?? "org.braidner.pultra") + ".offline-hls."
    private static var accounts: [String: OfflineDownloads] = [:]

    static func account(_ key: String) -> OfflineDownloads {
        if let existing = accounts[key] {
            existing.reloadIfNeeded()
            return existing
        }
        let transfers = OfflineDownloads(key: key)
        accounts[key] = transfers
        return transfers
    }

    static func handleBackgroundEvents(identifier: String, completion: @escaping () -> Void) {
        guard identifier.hasPrefix(prefix) else { completion(); return }
        let key = String(identifier.dropFirst(prefix.count))
        guard key.utf8.count == 64, key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { completion(); return }
        let owner = account(key)
        _ = owner.session
        guard owner.loaded, owner.entries.contains(where: { $0.phase == .downloading }) else {
            completion()
            return
        }
        owner.backgroundCompletions.append(completion)
    }

    @Published private(set) var entries: [OfflineEntry] = []
    private let key: String
    private let indexURL: URL
    private var loaded = false
    private var preparation: [UUID: Task<Void, Never>] = [:]
    private var active: [UUID: AVAssetDownloadTask] = [:]
    private var observations: [UUID: NSKeyValueObservation] = [:]
    private var backgroundCompletions: [() -> Void] = []

    private lazy var session: AVAssetDownloadURLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.prefix + key)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        return AVAssetDownloadURLSession(configuration: config, assetDownloadDelegate: self, delegateQueue: .main)
    }()

    private init(key: String) {
        self.key = key
        indexURL = URL.applicationSupportDirectory.appending(path: "PultraOffline/\(key)/downloads.json")
        super.init()
        reloadIfNeeded()
        NotificationCenter.default.addObserver(self, selector: #selector(recheck),
            name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(recheck),
            name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
    }

    private func reloadIfNeeded() {
        guard !loaded else { return }
        do {
            entries = try JSONDecoder().decode([OfflineEntry].self, from: Data(contentsOf: indexURL))
            loaded = true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            loaded = true
        } catch {
            // A locked container must not replace its private index with an empty one.
            return
        }
        recheckPackages()
        restoreTasks()
    }

    @objc private func recheck() {
        if loaded { recheckPackages() } else { reloadIfNeeded() }
    }

    private func save() throws {
        guard loaded else { throw CocoaError(.fileReadNoPermission) }
        let directory = indexURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var folder = directory
        try folder.setResourceValues(values)
        try JSONEncoder().encode(entries).write(to: indexURL,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func index(_ id: String) -> Int? {
        guard let normalized = PultraAPI.canonicalItemID(id) else { return nil }
        return entries.firstIndex { PultraAPI.canonicalItemID($0.id) == normalized }
    }

    func entry(_ id: String) -> OfflineEntry? { index(id).map { entries[$0] } }

    func localURL(_ id: String) -> URL? {
        guard let entry = entry(id), entry.phase == .ready, let url = packageURL(entry.package),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    func updatePosition(_ seconds: Double, id: String) {
        guard seconds.isFinite, let i = index(id), entries[i].phase == .ready else { return }
        let value = min(max(0, seconds), entries[i].duration ?? .greatestFiniteMagnitude)
        guard value != entries[i].position else { return }
        entries[i].position = value
        try? save()
    }

    func start(_ video: OfflineVideo, api: PultraAPI) {
        guard PultraAPI.canonicalItemID(video.id) != nil else { return }
        reloadIfNeeded()
        if let i = index(video.id) {
            guard entries[i].phase != .downloading, localURL(video.id) == nil else { return }
            remove(video.id)
            guard index(video.id) == nil else { return }
        }
        let item = OfflineEntry(video: video, phase: .downloading)
        entries.insert(item, at: 0)
        do { try save() } catch {
            fail(item.attempt, message: "Не удалось сохранить загрузку на устройстве.")
            return
        }
        preparation[item.attempt] = Task {
            defer { preparation[item.attempt] = nil }
            do {
                let asset = try await api.offlineAsset(itemID: video.id)
                try Task.checkCancellation()
                guard entries.contains(where: { $0.attempt == item.attempt && $0.phase == .downloading }) else { return }
                let config = AVAssetDownloadConfiguration(asset: asset, title: video.title)
                let task = session.makeAssetDownloadTask(downloadConfiguration: config)
                task.taskDescription = item.attempt.uuidString
                observe(task, attempt: item.attempt)
                task.resume()
            } catch {
                if !Task.isCancelled { fail(item.attempt, message: Self.failureMessage(error)) }
            }
        }
    }

    func remove(_ id: String) {
        guard let i = index(id) else { return }
        let record = entries[i]
        preparation.removeValue(forKey: record.attempt)?.cancel()
        active.removeValue(forKey: record.attempt)?.cancel()
        observations.removeValue(forKey: record.attempt)?.invalidate()
        if let url = packageURL(record.package), FileManager.default.fileExists(atPath: url.path) {
            do { try FileManager.default.removeItem(at: url) }
            catch {
                entries[i].message = "Не удалось удалить файл. Повторите попытку."
                try? save()
                return
            }
        }
        entries.remove(at: i)
        try? save()
    }

    private func restoreTasks() {
        let candidates = Set(entries.filter { $0.phase == .downloading }.map(\.attempt))
        session.getAllTasks { [weak self] tasks in
            Task { @MainActor in
                guard let self, self.loaded else { return }
                var found = Set<UUID>()
                for case let task as AVAssetDownloadTask in tasks {
                    guard let attempt = self.attempt(task),
                          self.entries.contains(where: { $0.attempt == attempt && $0.phase == .downloading })
                    else { task.cancel(); continue }
                    found.insert(attempt)
                    self.observe(task, attempt: attempt)
                    if task.state == .suspended { task.resume() }
                }
                for attempt in candidates.subtracting(found) {
                    guard let i = self.entries.firstIndex(where: { $0.attempt == attempt && $0.phase == .downloading }),
                          self.preparation[attempt] == nil, self.active[attempt] == nil else { continue }
                    if self.playable(self.entries[i].package) { self.ready(i) }
                    else { self.fail(attempt, message: "Загрузка прервана. Нажмите «Повторить».") }
                }
            }
        }
    }

    private func observe(_ task: AVAssetDownloadTask, attempt: UUID) {
        active[attempt] = task
        guard observations[attempt] == nil else { return }
        observations[attempt] = task.progress.observe(\.fractionCompleted, options: [.initial, .new]) { [weak self] progress, _ in
            let value = progress.fractionCompleted
            Task { @MainActor in self?.updateProgress(value, attempt: attempt) }
        }
    }

    private func updateProgress(_ value: Double, attempt: UUID, duration: Double? = nil) {
        guard value.isFinite, let i = entries.firstIndex(where: { $0.attempt == attempt && $0.phase == .downloading }) else { return }
        if let duration, duration.isFinite, duration > 0, entries[i].duration == nil { entries[i].duration = duration }
        let fraction = min(max(0, value), 0.99)
        guard fraction - entries[i].fraction >= 0.01 else { return }
        entries[i].fraction = fraction
        try? save()
    }

    private func attempt(_ task: URLSessionTask) -> UUID? {
        task.taskDescription.flatMap(UUID.init(uuidString:))
    }

    private var container: URL { URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).resolvingSymlinksInPath() }

    // AVFoundation owns this location. Store the path relative to the current app container
    // because iOS may relocate that container after an update. Never move or copy the package.
    private func relativePackage(_ url: URL) -> String? {
        guard url.isFileURL else { return nil }
        // nsurlsessiond may return Darwin's /.nofollow/... spelling for this same
        // sandbox path (including literal percent signs in non-Latin package names).
        let prefix = "/.nofollow/"
        let path = url.path.hasPrefix(prefix) ? String(url.path.dropFirst(prefix.count - 1)) : url.path
        let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        let base = container.path + "/"
        guard file.path.hasPrefix(base), file.pathExtension.lowercased() == "movpkg" else { return nil }
        return String(file.path.dropFirst(base.count))
    }

    private func packageURL(_ relative: String?) -> URL? {
        guard let relative, !relative.isEmpty, !relative.hasPrefix("/") else { return nil }
        let url = container.appending(path: relative, directoryHint: .isDirectory)
        return relativePackage(url) == relative ? url : nil
    }

    private func playable(_ relative: String?) -> Bool {
        guard let file = packageURL(relative), FileManager.default.fileExists(atPath: file.path) else { return false }
        return AVURLAsset(url: file).assetCache?.isPlayableOffline == true
    }

    private func recheckPackages() {
        for i in entries.indices where entries[i].phase == .ready && !playable(entries[i].package) {
            fail(entries[i].attempt, message: "Копия недоступна на устройстве. Скачайте её снова.")
        }
    }

    private func ready(_ index: Int) {
        entries[index].phase = .ready
        entries[index].fraction = 1
        entries[index].message = nil
        try? save()
    }

    private func fail(_ attempt: UUID, message: String) {
        guard let i = entries.firstIndex(where: { $0.attempt == attempt }) else { return }
        entries[i].phase = .failed
        entries[i].message = message
        try? save()
    }

    private static func failureMessage(_ error: Error) -> String {
        let problem = error as NSError
        if problem.domain == NSURLErrorDomain {
            switch URLError.Code(rawValue: problem.code) {
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .timedOut:
                return "Не удалось связаться с сервером. Проверьте сеть и повторите загрузку."
            default: break
            }
        }
        if problem.domain == NSCocoaErrorDomain && problem.code == CocoaError.fileWriteOutOfSpace.rawValue {
            return "Недостаточно места на устройстве."
        }
        return "Не удалось загрузить видео (код \(problem.code))."
    }

    private func saveLocation(_ location: URL, task: AVAssetDownloadTask) {
        guard loaded, let relative = relativePackage(location), let attempt = attempt(task) else { return }
        if let i = entries.firstIndex(where: { $0.attempt == attempt }) {
            entries[i].package = relative
            try? save()
        } else if !entries.contains(where: { $0.package == relative }) {
            // A cancelled task can deliver its download location after the user removed it.
            try? FileManager.default.removeItem(at: location)
        }
    }

    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didFinishDownloadingTo location: URL) {
        saveLocation(location, task: assetDownloadTask)
    }

    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, willDownloadTo location: URL) {
        saveLocation(location, task: assetDownloadTask)
    }

    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didLoad timeRange: CMTimeRange,
                    totalTimeRangesLoaded loadedTimeRanges: [NSValue], timeRangeExpectedToLoad: CMTimeRange) {
        let duration = timeRangeExpectedToLoad.duration.seconds
        guard let attempt = attempt(assetDownloadTask), duration.isFinite, duration > 0 else { return }
        let loaded = loadedTimeRanges.reduce(0) { $0 + $1.timeRangeValue.duration.seconds }
        updateProgress(loaded / duration, attempt: attempt, duration: duration)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let attempt = attempt(task) else { return }
        active.removeValue(forKey: attempt)
        observations.removeValue(forKey: attempt)?.invalidate()
        guard let i = entries.firstIndex(where: { $0.attempt == attempt }) else { return }
        if let error { fail(attempt, message: Self.failureMessage(error)); return }
        guard playable(entries[i].package) else {
            fail(attempt, message: "Сервер завершил загрузку, но видео недоступно без сети.")
            return
        }
        ready(i)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let handlers = backgroundCompletions
        backgroundCompletions.removeAll()
        for handler in handlers { handler() }
    }
}
