import Foundation

enum DiscoveryKind: String, Codable, Hashable {
    case movie, series

    var label: String { self == .movie ? "Фильм" : "Сериал" }
    var symbol: String { self == .movie ? "film" : "tv" }
}

struct DiscoveryTitle: Codable, Identifiable, Hashable {
    let kind: DiscoveryKind
    let tmdbId: Int
    let title: String
    let year: Int?
    let overview: String?
    let poster: String?
    let backdrop: String?
    let rating: Double?
    var status: String?

    var id: String { "\(kind.rawValue):\(tmdbId)" }
    var catalogueSubtitle: String {
        [kind.label, year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
    }

    var subtitle: String {
        var facts = [catalogueSubtitle]
        if let rating, rating > 0 { facts.append("★ " + rating.formatted(.number.precision(.fractionLength(1)))) }
        return facts.joined(separator: " · ")
    }
}

struct MediaTitleProvider: Hashable {
    let kind: DiscoveryKind
    let id: Int
    let idType: String

    init?(_ title: DiscoveryTitle) {
        guard title.tmdbId > 0 else { return nil }
        kind = title.kind
        id = title.tmdbId
        idType = "tmdb"
    }

    init?(title: LibraryTitle, movie: MobileMovieDetail?, series: MobileSeriesMetadata?) {
        kind = title.type == .movie ? .movie : .series
        if let tmdb = movie?.tmdbId ?? series?.tmdbId ?? title.tmdbId, tmdb > 0 {
            id = tmdb
            idType = "tmdb"
        } else if kind == .series, let tvdb = series?.tvdbId ?? title.tvdbId, tvdb > 0 {
            id = tvdb
            idType = "tvdb"
        } else { return nil }
    }
}

struct DiscoveryGenre: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String
}

struct DiscoveryRail: Decodable, Identifiable, Hashable {
    let key: String
    let label: String
    let kind: String
    var items: [DiscoveryTitle]
    var id: String { key }

    // Curated genre shelves in the home response use g followed by the TMDB genre id.
    var genre: DiscoveryGenre? {
        guard key.hasPrefix("g"), let id = Int(key.dropFirst()), id > 0 else { return nil }
        return DiscoveryGenre(id: id, name: label)
    }
}

struct DiscoveryHome: Decodable {
    struct Genres: Decodable {
        let movie: [DiscoveryGenre]
        let series: [DiscoveryGenre]
    }
    let configured: Bool
    let hero: DiscoveryTitle?
    let rails: [DiscoveryRail]
    let genres: Genres
    let error: String?
}

struct DiscoveryDetail: Decodable {
    let jellyfinId: String
    let seriesTarget: MobileMovieDetail.SeriesTarget?
    let title: String
    let overview: String?
    let genres: [String]
    let runtime: Int?
    let posterRemote: String?
    let backdropRemote: String?

    func libraryTitle(for item: DiscoveryTitle) -> LibraryTitle? {
        let id = seriesTarget?.jellyfinId ?? jellyfinId
        guard PultraAPI.canonicalItemID(id) != nil else { return nil }
        return LibraryTitle(id: id, name: item.title, type: seriesTarget != nil || item.kind == .series ? .series : .movie,
                            year: item.year, played: false, rating: item.rating,
                            tmdbId: seriesTarget == nil ? item.tmdbId : nil)
    }
}

extension PultraAPI {
    func discoveryArt(_ remote: String?, width: String) -> URL? {
        guard let remote, !remote.isEmpty else { return nil }
        return server.url.appendingPathComponent("api/poster")
            .appending(queryItems: [.init(name: "url", value: remote), .init(name: "w", value: width)])
    }
}
