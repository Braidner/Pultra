import Foundation

struct MobileResumeItem: Decodable, Identifiable {
    let id: String
    let title: String
    let seriesId: String?
    let positionSeconds: Double?
    let positionPct: Int
    let year: Int?

    var selection: MobileVideoSelection {
        MobileVideoSelection(id: id, title: title, start: positionSeconds ?? 0)
    }

    func parent(in library: MobileLibraryIndex) -> LibraryTitle {
        let parentID = seriesId ?? id
        return library.byID[parentID] ?? LibraryTitle(
            id: parentID, name: title, type: seriesId == nil ? .movie : .series,
            year: year, played: false
        )
    }
}

struct MobileSeriesMetadata: Decodable {
    let title: String?
    let overview: String?
    let genres: [String]
    let network: String?
    let year: Int?
    let runtime: Int?
    let tmdbId: Int?
    let tvdbId: Int?
    let rating: Double?
}

struct MobileMovieDetail: Decodable {
    let jellyfinId: String
    let title: String
    let overview: String?
    let year: Int?
    let genres: [String]
    let runtime: Int?
    let rating: Double?
    let hasFile: Bool
    let studio: String?
    let tmdbId: Int?
    let seriesTarget: SeriesTarget?

    struct SeriesTarget: Decodable {
        let jellyfinId: String
        let episodeId: String?
    }
}

struct MobileVideoSelection: Identifiable, Hashable {
    let id: String
    let title: String
    let start: Double
}

extension PultraAPI {
    func continueWatching() async throws -> [MobileResumeItem] {
        try await get("api/media/continue")
    }

    func seriesMetadata(_ id: String) async throws -> MobileSeriesMetadata {
        try validateID(id)
        return try await get("api/media/detail/series/\(id)")
    }

    func movieDetail(_ id: String) async throws -> MobileMovieDetail {
        try validateID(id)
        return try await get("api/media/detail/movie/\(id)")
    }

    func backdropURL(itemID: String) -> URL {
        posterURL(itemID: itemID).appending(queryItems: [URLQueryItem(name: "type", value: "Backdrop")])
    }
}


enum MobileLibrarySection: String, CaseIterable, Hashable {
    case movies, series, animation, anime, recent

    var heading: String {
        switch self {
        case .movies: return "Фильмы"
        case .series: return "Сериалы"
        case .animation: return "Мультфильмы"
        case .anime: return "Аниме"
        case .recent: return "Недавно добавлено"
        }
    }
}

struct MobileGenreShelf: Identifiable {
    let id: String
    let name: String
    var titles: [LibraryTitle]
}

struct MobileLibraryIndex {
    let all: [LibraryTitle]
    let byID: [String: LibraryTitle]
    let sections: [MobileLibrarySection: [LibraryTitle]]
    let genres: [MobileGenreShelf]
    let genresByID: [String: MobileGenreShelf]
    let featuredGenres: [MobileGenreShelf]
    let hasGroupMetadata: Bool
    let featuredTitle: LibraryTitle?

    // Index one library response once. Each screen reads the same membership and ordering.
    init(_ items: [LibraryTitle]) {
        var all: [LibraryTitle] = []
        var byID: [String: LibraryTitle] = [:]
        var sections: [MobileLibrarySection: [LibraryTitle]] = [:]
        var byGenre: [String: MobileGenreShelf] = [:]
        var dated: [(date: Date, title: LibraryTitle)] = []
        var foundMetadata = false
        let locale = Locale(identifier: "ru_RU")
        let withFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let withoutFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

        for title in items where byID[title.id] == nil {
            byID[title.id] = title
            all.append(title)
            sections[title.type == .movie ? .movies : .series, default: []].append(title)
            switch title.animationKind {
            case "animation": sections[.animation, default: []].append(title)
            case "anime": sections[.anime, default: []].append(title)
            default: break
            }
            foundMetadata = foundMetadata || title.genres != nil || title.animationKind != nil
            var seenGenres = Set<String>()
            for raw in title.genres ?? [] {
                let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let id = name.folding(options: [.caseInsensitive, .widthInsensitive], locale: locale)
                guard !name.isEmpty, seenGenres.insert(id).inserted else { continue }
                byGenre[id, default: MobileGenreShelf(id: id, name: name, titles: [])].titles.append(title)
            }
            if let stamp = title.addedAt,
               let date = (try? withFraction.parse(stamp)) ?? (try? withoutFraction.parse(stamp)) {
                dated.append((date, title))
            }
        }
        sections[.recent] = dated.sorted {
            if $0.date != $1.date { return $0.date > $1.date }
            return $0.title.id < $1.title.id
        }.map(\.title)
        self.all = all
        self.byID = byID
        self.sections = sections
        genresByID = byGenre
        // Swift's stable sort preserves the alphabetical order when counts are equal.
        genres = byGenre.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        featuredGenres = Array(genres.sorted { $0.titles.count > $1.titles.count }.prefix(10))
        hasGroupMetadata = foundMetadata
        featuredTitle = sections[.movies]?.first(where: { !$0.played }) ?? all.first
    }

    static func load(using api: PultraAPI) async throws -> Self {
        let items = try await api.library(includeGroups: true)
        try Task.checkCancellation()
        return Self(items)
    }
}
