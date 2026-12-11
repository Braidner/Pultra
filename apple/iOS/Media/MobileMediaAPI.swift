import Foundation

struct MobileResumeItem: Decodable, Identifiable {
    let id: String
    let title: String
    let seriesId: String?
    let positionSeconds: Double?
    let positionPct: Int
}

struct MobileSeriesMetadata: Decodable {
    let overview: String?
    let genres: [String]
    let network: String?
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
    let seriesTarget: SeriesTarget?

    struct SeriesTarget: Decodable {
        let jellyfinId: String
        let episodeId: String?
    }
}

struct MobileVideoSelection: Identifiable {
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
