import Foundation

struct MusicTrack: Decodable, Identifiable {
    let id: String
    let title: String
    let artist: String
    let disc: Int
    let number: Int
    let duration: Double
    let codec: String?
    let bitDepth: Int?
    let sampleRate: Int?
}

struct MusicAlbum: Decodable, Identifiable {
    let id: String
    let title: String
    let artist: String
    let year: Int?
    let genres: [String]
    let coverId: String?
    let addedAt: String?
    let tracks: [MusicTrack]

    func entries(for api: PultraAPI) -> [AudioQueueTrack] {
        let cover = coverId.map { api.posterURL(itemID: $0) }
        return tracks.map {
            AudioQueueTrack(id: $0.id, title: $0.title, artist: $0.artist, album: title,
                            duration: $0.duration, coverURL: cover)
        }
    }
}

struct MusicLibraryReply: Decodable {
    let configured: Bool
    let linked: Bool
    let albums: [MusicAlbum]
}

struct MusicPlaylist: Decodable, Identifiable {
    struct Song: Decodable {
        let artist: String
        let title: String
    }

    let name: String
    let tracks: [Song]
    var id: String { name }
}

struct MusicTaste: Decodable {
    let likes: [String]
    let playlists: [MusicPlaylist]
}

// Use the same comparison as the web player for imported artist/title pairs.
private func musicKeyPart(_ value: String) -> String {
    value.precomposedStringWithCompatibilityMapping
        .lowercased(with: Locale(identifier: "ru"))
        .replacingOccurrences(of: "ё", with: "е")
        .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
}

private struct MusicMatchKey: Hashable {
    let artist: String
    let title: String

    init(artist: String, title: String) {
        self.artist = musicKeyPart(artist)
        self.title = musicKeyPart(title)
    }
}

struct MusicCatalog {
    let reply: MusicLibraryReply
    let allTracks: [AudioQueueTrack]
    let featuredAlbum: MusicAlbum?
    let albumsByID: [String: MusicAlbum]
    let artistAlbums: [String: [MusicAlbum]]
    let genreAlbums: [String: [MusicAlbum]]
    let artists: [String]
    let genres: [String]
    private let matches: [MusicMatchKey: AudioQueueTrack]

    init(reply: MusicLibraryReply, api: PultraAPI) {
        self.reply = reply
        let illustrated = reply.albums.filter { $0.coverId != nil }
        featuredAlbum = (illustrated.isEmpty ? reply.albums : illustrated).max { lhs, rhs in
            (lhs.addedAt ?? "") < (rhs.addedAt ?? "")
        }
        albumsByID = Dictionary(reply.albums.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        artistAlbums = Dictionary(grouping: reply.albums, by: \.artist)
        var categories: [String: [MusicAlbum]] = [:]
        var entries: [AudioQueueTrack] = []
        var index: [MusicMatchKey: AudioQueueTrack] = [:]
        for album in reply.albums {
            for genre in album.genres { categories[genre, default: []].append(album) }
            for track in album.entries(for: api) {
                entries.append(track)
                let key = MusicMatchKey(artist: track.artist, title: track.title)
                if index[key] == nil { index[key] = track }
            }
        }
        genreAlbums = categories
        artists = artistAlbums.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        genres = categories.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        allTracks = entries
        matches = index
    }

    func likedTracks(_ ids: [String]) -> [AudioQueueTrack] {
        let liked = Set(ids)
        return allTracks.filter { liked.contains($0.id) }
    }

    func resolve(_ song: MusicPlaylist.Song) -> AudioQueueTrack? {
        matches[MusicMatchKey(artist: song.artist, title: song.title)]
    }
}

struct ResolvedMusicPlaylist {
    struct Row: Identifiable {
        let id: Int
        let song: MusicPlaylist.Song
        let queueIndex: Int?
    }

    let name: String
    let rows: [Row]
    let queue: [AudioQueueTrack]

    init(_ playlist: MusicPlaylist, catalog: MusicCatalog) {
        name = playlist.name
        var playable: [AudioQueueTrack] = []
        var resolved: [Row] = []
        for (index, song) in playlist.tracks.enumerated() {
            let track = catalog.resolve(song)
            let position = track == nil ? nil : playable.count
            if let track { playable.append(track) }
            resolved.append(Row(id: index, song: song, queueIndex: position))
        }
        queue = playable
        rows = resolved
    }
}
