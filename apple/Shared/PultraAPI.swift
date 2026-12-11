import AVFoundation
import Foundation

enum LibraryTitleKind: String, Decodable {
    case movie = "Movie"
    case series = "Series"
}

struct LibraryTitle: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let type: LibraryTitleKind
    let year: Int?
    let played: Bool
    let rating: Double?
    let childCount: Int?
    let tmdbId: Int?
    let tvdbId: Int?
    let genres: [String]?
    let animationKind: String?
    let addedAt: String?

    init(id: String, name: String, type: LibraryTitleKind, year: Int?, played: Bool,
         genres: [String]? = nil, animationKind: String? = nil, addedAt: String? = nil,
         rating: Double? = nil, childCount: Int? = nil, tmdbId: Int? = nil, tvdbId: Int? = nil) {
        self.id = id
        self.name = name
        self.type = type
        self.year = year
        self.played = played
        self.rating = rating
        self.childCount = childCount
        self.tmdbId = tmdbId
        self.tvdbId = tvdbId
        self.genres = genres
        self.animationKind = animationKind
        self.addedAt = addedAt
    }
}

struct MediaSeason: Decodable, Identifiable, Hashable {
    let seasonNumber: Int
    let episodes: [MediaEpisode]
    var id: Int { seasonNumber }
}

struct MediaEpisode: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let episodeNumber: Int?
    let played: Bool
}

enum MediaPlaybackEvent: String {
    case start, progress, stop
}

struct MediaPlayback {
    let item: AVPlayerItem
    fileprivate let itemID: String
    fileprivate let playSessionID: String?
    fileprivate let mediaSourceID: String?
}

enum PultraAPIError: LocalizedError {
    case http(Int, String?)
    case malformedResponse
    case unavailablePlayback
    case jellyfinLinkRequired
    case invalidID
    case serverMessage(String)

    var statusCode: Int? {
        if case let .http(code, _) = self { return code }
        return nil
    }

    var errorDescription: String? {
        switch self {
        case .http(401, _): return "Требуется вход в Pultra. Проверьте логин и пароль."
        case .http(403, "APPROVAL_PENDING"): return "Аккаунт ожидает одобрения администратора."
        case .http(403, "USER_DISABLED"): return "Аккаунт Pultra отключён."
        case .http(403, _): return "У аккаунта нет доступа."
        case .http(404, _): return "Элемент недоступен на этом сервере."
        case .http(409, _): return "Завершите первичную настройку Pultra в браузере."
        case .http(503, _): return "Медиатека Jellyfin не настроена на сервере Pultra."
        case let .http(code, _): return "Сервер Pultra вернул ошибку HTTP \(code)."
        case .malformedResponse: return "Не удалось прочитать ответ. Проверьте адрес и версию сервера Pultra."
        case .unavailablePlayback: return "Сервер не выдал доступ к этому видеопотоку. Проверьте версию Pultra на сервере."
        case .jellyfinLinkRequired: return "Проверьте привязку аккаунта Jellyfin в настройках Pultra и войдите заново."
        case .invalidID: return "Некорректный идентификатор записи."
        case let .serverMessage(message): return message
        }
    }
}

// Neither a password on login nor the JWT on later requests should follow an HTTP redirect.
private final class RefuseRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct PultraAPI: Equatable {
    let server: ServerAddress
    var token: String? = nil

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config, delegate: RefuseRedirects(), delegateQueue: nil)
    }()

    func login(username: String, password: String) async throws -> String {
        struct Login: Encodable { let username: String; let password: String }
        struct Reply: Decodable { let token: String }
        let body = try JSONEncoder().encode(Login(username: username, password: password))
        let (data, _) = try await request("api/auth/login", method: "POST", body: body, authenticated: false)
        let reply = try decode(Reply.self, data: data)
        guard !reply.token.isEmpty else { throw PultraAPIError.malformedResponse }
        return reply.token
    }

    func library(includeGroups: Bool = false) async throws -> [LibraryTitle] {
        let query = includeGroups ? [URLQueryItem(name: "groups", value: "1")] : []
        return try await get("api/media/library", query: query)
    }

    func seasons(seriesID: String) async throws -> [MediaSeason] {
        struct Reply: Decodable { let seasons: [MediaSeason] }
        try validateID(seriesID)
        let (data, _) = try await request("api/media/series/\(seriesID)")
        return try decode(Reply.self, data: data).seasons
    }

    func posterURL(itemID: String) -> URL {
        server.url.appendingPathComponent("api/poster")
            .appending(queryItems: [URLQueryItem(name: "jf", value: itemID)])
    }

    func playback(itemID: String) async throws -> MediaPlayback {
        struct Reply: Decodable {
            let url: String
            let playSessionId: String?
            let mediaSourceId: String?
            let linked: Bool
        }
        guard let expectedID = Self.canonicalItemID(itemID) else { throw PultraAPIError.invalidID }
        let (data, response) = try await request("api/media/play/\(itemID)", nativeHLS: true)
        let reply = try decode(Reply.self, data: data)
        guard reply.linked else { throw PultraAPIError.jellyfinLinkRequired }
        guard reply.url.hasPrefix("/api/media/jellyfin/"),
              let manifest = URL(string: reply.url, relativeTo: server.url)?.absoluteURL,
              server.contains(manifest) else { throw PultraAPIError.unavailablePlayback }
        let components = manifest.pathComponents
        guard components.count >= 7, components[4].lowercased() == "videos",
              Self.canonicalItemID(components[5]) == expectedID,
              manifest.pathExtension.lowercased() == "m3u8" else { throw PultraAPIError.unavailablePlayback }

        // Use only the host- and item-scoped HLS grant. AVFoundation carries this cookie on
        // nested variant playlists and media segments without access to the application JWT.
        let itemPath = "/api/media/jellyfin/\(components[4])/\(components[5])/"
        guard let header = response.value(forHTTPHeaderField: "Set-Cookie"),
              let host = manifest.host, let origin = response.url,
              let cookie = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: origin)
                .first(where: {
                    $0.name == "pultra_hls" && !$0.value.isEmpty && $0.isHTTPOnly &&
                    $0.domain.lowercased() == host.lowercased() && $0.path == itemPath
                }) else { throw PultraAPIError.unavailablePlayback }

        let restrictions: AVAssetReferenceRestrictions = [.forbidCrossSiteReference, .forbidRemoteReferenceToLocal]
        let asset = AVURLAsset(url: manifest, options: [
            AVURLAssetHTTPCookiesKey: [cookie],
            AVURLAssetReferenceRestrictionsKey: restrictions.rawValue,
        ])
        return MediaPlayback(item: AVPlayerItem(asset: asset), itemID: itemID,
                          playSessionID: reply.playSessionId, mediaSourceID: reply.mediaSourceId)
    }

    func report(_ event: MediaPlaybackEvent, playback: MediaPlayback, position: Double, duration: Double,
                paused: Bool) async throws {
        struct Event: Encodable {
            let itemId: String
            let playSessionId: String?
            let mediaSourceId: String?
            let positionSeconds: Double
            let durationSeconds: Double
            let isPaused: Bool
        }
        let eventBody = Event(itemId: playback.itemID, playSessionId: playback.playSessionID,
                              mediaSourceId: playback.mediaSourceID,
                              positionSeconds: position.isFinite ? max(0, position) : 0,
                              durationSeconds: duration.isFinite ? max(0, duration) : 0, isPaused: paused)
        let body = try JSONEncoder().encode(eventBody)
        _ = try await request("api/media/playback/\(event.rawValue)", method: "POST", body: body)
    }

    func revokePlaybackSession() async throws {
        _ = try await request("api/media/playback/logout", method: "POST", body: Data("{}".utf8))
    }

    func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        let data = try await requestData(path, query: query)
        return try decode(T.self, data: data)
    }

    func post<T: Decodable>(_ path: String, body: Data = Data("{}".utf8)) async throws -> T {
        let (data, _) = try await request(path, method: "POST", body: body)
        return try decode(T.self, data: data)
    }

    func delete(_ path: String) async throws {
        _ = try await request(path, method: "DELETE")
    }

    func requestData(_ path: String, query: [URLQueryItem] = []) async throws -> Data {
        let (data, _) = try await request(path, query: query)
        return data
    }

    private func request(_ path: String, method: String = "GET", body: Data? = nil, authenticated: Bool = true,
                         nativeHLS: Bool = false, query: [URLQueryItem] = []) async throws -> (Data, HTTPURLResponse) {
        guard path.hasPrefix("api/"), !path.split(separator: "/").contains("..") else {
            throw PultraAPIError.malformedResponse
        }
        let base = server.url.appendingPathComponent(path)
        let url = query.isEmpty ? base : base.appending(queryItems: query)
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if nativeHLS {
            req.setValue("1", forHTTPHeaderField: "X-Pultra-Native-HLS")
        }
        if authenticated {
            guard let token else { throw PultraAPIError.http(401, nil) }
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        let (data, response) = try await Self.session.data(for: req)
        guard let response = response as? HTTPURLResponse else { throw PultraAPIError.malformedResponse }
        guard (200..<300).contains(response.statusCode) else {
            struct ErrorBody: Decodable { let code: String?; let error: String?; let reason: String? }
            let detail = try? decode(ErrorBody.self, data: data)
            if authenticated && response.statusCode == 401 &&
                (path == "api/auth/me" || detail?.error == "unauthorized" || detail?.error == "invalid or expired token") {
                await MainActor.run {
                    NotificationCenter.default.post(name: .pultraLoginExpired, object: self)
                }
            }
            if detail?.reason == "jellyfin_auth_required" { throw PultraAPIError.jellyfinLinkRequired }
            if response.statusCode == 403, detail?.code == nil, let message = detail?.error,
               !message.isEmpty, message.count <= 240 {
                throw PultraAPIError.serverMessage(message)
            }
            throw PultraAPIError.http(response.statusCode, detail?.code)
        }
        return (data, response)
    }

    private func decode<T: Decodable>(_ type: T.Type, data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw PultraAPIError.malformedResponse }
    }

    func validateID(_ id: String) throws {
        guard Self.canonicalItemID(id) != nil else { throw PultraAPIError.invalidID }
    }

    // Jellyfin's catalog emits a compact UUID; PlaybackInfo can format the same UUID with hyphens.
    // Only identity comparisons use this value. Cookie paths retain their exact wire spelling.
    static func canonicalItemID(_ id: String) -> String? {
        let pattern = #"\A(?:[0-9A-Fa-f]{32}|[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12})\z"#
        guard id.range(of: pattern, options: .regularExpression) != nil else { return nil }
        return id.replacingOccurrences(of: "-", with: "").lowercased()
    }
}
