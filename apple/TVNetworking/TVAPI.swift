import AVFoundation
import Foundation

enum TVTitleKind: String, Decodable {
    case movie = "Movie"
    case series = "Series"
}

struct TVTitle: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let type: TVTitleKind
    let year: Int?
    let played: Bool
}

struct TVSeason: Decodable, Identifiable, Hashable {
    let seasonNumber: Int
    let episodes: [TVEpisode]
    var id: Int { seasonNumber }
}

struct TVEpisode: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let episodeNumber: Int?
    let played: Bool
}

enum TVPlaybackEvent: String {
    case start, progress, stop
}

struct TVPlayback {
    let item: AVPlayerItem
    fileprivate let itemID: String
    fileprivate let playSessionID: String?
    fileprivate let mediaSourceID: String?
}

enum TVAPIError: LocalizedError {
    case http(Int, String?)
    case malformedResponse
    case unavailablePlayback
    case jellyfinLinkRequired
    case invalidID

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
        case .invalidID: return "Некорректный идентификатор видео."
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

struct TVAPI: Equatable {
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
        let (data, _) = try await request("api/auth/login", body: body, authenticated: false)
        let reply = try decode(Reply.self, data: data)
        guard !reply.token.isEmpty else { throw TVAPIError.malformedResponse }
        return reply.token
    }

    func library() async throws -> [TVTitle] {
        let (data, _) = try await request("api/media/library")
        return try decode([TVTitle].self, data: data)
    }

    func seasons(seriesID: String) async throws -> [TVSeason] {
        struct Reply: Decodable { let seasons: [TVSeason] }
        try validateID(seriesID)
        let (data, _) = try await request("api/media/series/\(seriesID)")
        return try decode(Reply.self, data: data).seasons
    }

    func posterURL(itemID: String) -> URL {
        server.url.appendingPathComponent("api/poster")
            .appending(queryItems: [URLQueryItem(name: "jf", value: itemID)])
    }

    func playback(itemID: String) async throws -> TVPlayback {
        struct Reply: Decodable {
            let url: String
            let playSessionId: String?
            let mediaSourceId: String?
            let linked: Bool
        }
        try validateID(itemID)
        let (data, response) = try await request("api/media/play/\(itemID)", nativeHLS: true)
        let reply = try decode(Reply.self, data: data)
        guard reply.linked else { throw TVAPIError.jellyfinLinkRequired }
        guard reply.url.hasPrefix("/api/media/jellyfin/"),
              let manifest = URL(string: reply.url, relativeTo: server.url)?.absoluteURL,
              server.contains(manifest) else { throw TVAPIError.unavailablePlayback }
        let components = manifest.pathComponents
        guard components.count >= 7, components[4].lowercased() == "videos",
              components[5].lowercased() == itemID.lowercased(),
              manifest.pathExtension.lowercased() == "m3u8" else { throw TVAPIError.unavailablePlayback }

        // Use only the host- and item-scoped HLS grant. AVFoundation carries this cookie on
        // nested variant playlists and media segments without access to the application JWT.
        let itemPath = "/api/media/jellyfin/\(components[4])/\(components[5])/"
        guard let header = response.value(forHTTPHeaderField: "Set-Cookie"),
              let host = manifest.host, let origin = response.url,
              let cookie = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: origin)
                .first(where: {
                    $0.name == "pultra_hls" && !$0.value.isEmpty && $0.isHTTPOnly &&
                    $0.domain.lowercased() == host.lowercased() && $0.path == itemPath
                }) else { throw TVAPIError.unavailablePlayback }

        let restrictions: AVAssetReferenceRestrictions = [.forbidCrossSiteReference, .forbidRemoteReferenceToLocal]
        let asset = AVURLAsset(url: manifest, options: [
            AVURLAssetHTTPCookiesKey: [cookie],
            AVURLAssetReferenceRestrictionsKey: restrictions.rawValue,
        ])
        return TVPlayback(item: AVPlayerItem(asset: asset), itemID: itemID,
                          playSessionID: reply.playSessionId, mediaSourceID: reply.mediaSourceId)
    }

    func report(_ event: TVPlaybackEvent, playback: TVPlayback, position: Double, duration: Double,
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
        _ = try await request("api/media/playback/\(event.rawValue)", body: body)
    }

    func revokePlaybackSession() async throws {
        _ = try await request("api/media/playback/logout", body: Data("{}".utf8))
    }

    private func request(_ path: String, body: Data? = nil, authenticated: Bool = true,
                         nativeHLS: Bool = false) async throws -> (Data, HTTPURLResponse) {
        let url = server.url.appendingPathComponent(path)
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if nativeHLS {
            req.setValue("1", forHTTPHeaderField: "X-Pultra-Native-HLS")
        }
        if authenticated {
            guard let token else { throw TVAPIError.http(401, nil) }
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        let (data, response) = try await Self.session.data(for: req)
        guard let response = response as? HTTPURLResponse else { throw TVAPIError.malformedResponse }
        guard (200..<300).contains(response.statusCode) else {
            struct ErrorBody: Decodable { let code: String? }
            throw TVAPIError.http(response.statusCode, (try? decode(ErrorBody.self, data: data))?.code)
        }
        return (data, response)
    }

    private func decode<T: Decodable>(_ type: T.Type, data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw TVAPIError.malformedResponse }
    }

    private func validateID(_ id: String) throws {
        let pattern = "^(?:[a-fA-F0-9]{32}|[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12})$"
        guard id.range(of: pattern, options: .regularExpression) != nil else { throw TVAPIError.invalidID }
    }
}
