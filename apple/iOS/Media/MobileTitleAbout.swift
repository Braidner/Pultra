import SwiftUI

struct MobileTitleAbout: View {
    private let overview: String?
    private let facts: [Fact]

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize

    private struct Fact: Identifiable {
        let name: String
        let value: String
        var id: String { name }
    }

    init(title: LibraryTitle, movie: MobileMovieDetail?, series: MobileSeriesMetadata?) {
        self.init(overview: movie?.overview ?? series?.overview,
                  genres: movie?.genres ?? series?.genres ?? title.genres ?? [],
                  studio: movie?.studio, network: series?.network,
                  runtime: movie?.runtime ?? series?.runtime, isSeries: title.type == .series)
    }

    init(item: DiscoveryTitle, detail: DiscoveryDetail?) {
        let synopsis = detail?.overview?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(overview: synopsis?.isEmpty == false ? synopsis : item.overview, genres: detail?.genres ?? [],
                  studio: nil, network: nil, runtime: detail?.runtime, isSeries: item.kind == .series)
    }

    private init(overview: String?, genres: [String], studio: String?, network: String?, runtime: Int?, isSeries: Bool) {
        self.overview = overview?.trimmingCharacters(in: .whitespacesAndNewlines)
        var values: [Fact] = []
        if !genres.isEmpty { values.append(Fact(name: "Жанр", value: genres.joined(separator: ", "))) }
        if let studio, !studio.isEmpty { values.append(Fact(name: "Студия", value: studio)) }
        if let network, !network.isEmpty { values.append(Fact(name: "Телеканал", value: network)) }
        if let runtime, runtime > 0 {
            values.append(Fact(name: isSeries ? "Одна серия" : "Длительность", value: "\(runtime) мин"))
        }
        facts = values
    }

    var body: some View {
        if overview?.isEmpty == false || !facts.isEmpty {
            let wide = sizeClass == .regular && !typeSize.isAccessibilitySize
            let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 40))
                              : AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
            layout {
                if let overview, !overview.isEmpty {
                    VStack(alignment: .leading, spacing: 11) {
                        MediaDetailHeading("Сюжет")
                        Text(overview)
                            .font(.body)
                            .foregroundStyle(.white.opacity(0.86))
                            .lineSpacing(5)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("media.synopsis")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !facts.isEmpty {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(facts) { fact in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(fact.name).foregroundStyle(.secondary)
                                Text(fact.value)
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                    .multilineTextAlignment(.trailing)
                            }
                            .font(.subheadline)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .frame(maxWidth: wide && overview?.isEmpty == false ? 260 : .infinity)
                    .padding(14)
                    .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.09)) }
                }
            }
            .padding(.horizontal, sizeClass == .regular ? 52 : 20)
            .padding(.vertical, 6)
        }
    }
}

private struct MediaDetailHeading: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        HStack(spacing: 9) {
            Capsule().fill(MobileTheme.accent).frame(width: 3, height: 20)
            Text(title.uppercased()).font(MobileTheme.display(24, relativeTo: .title2)).tracking(0.7)
        }.accessibilityAddTraits(.isHeader)
    }
}

struct MobileSimilarTitles: View {
    let api: PultraAPI
    private let origin: Provider?
    private let libraryTitle: LibraryTitle?
    @EnvironmentObject private var catalogue: MobileLibraryState
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var loaded: Provider?
    @State private var suggested: [DiscoveryTitle] = []
    @ScaledMetric(relativeTo: .body) private var posterWidth: CGFloat = 126

    private struct Provider: Hashable {
        let kind: DiscoveryKind
        let id: Int
        let idType: String
    }

    init(api: PultraAPI, title: LibraryTitle, movie: MobileMovieDetail?, series: MobileSeriesMetadata?) {
        self.api = api
        libraryTitle = title
        let kind: DiscoveryKind = title.type == .movie ? .movie : .series
        if let id = movie?.tmdbId ?? series?.tmdbId ?? title.tmdbId, id > 0 {
            origin = Provider(kind: kind, id: id, idType: "tmdb")
        } else if kind == .series, let id = series?.tvdbId ?? title.tvdbId, id > 0 {
            origin = Provider(kind: kind, id: id, idType: "tvdb")
        } else {
            origin = nil
        }
    }

    init(api: PultraAPI, item: DiscoveryTitle) {
        self.api = api
        libraryTitle = nil
        origin = Provider(kind: item.kind, id: item.tmdbId, idType: "tmdb")
    }

    private var genreMatches: [LibraryTitle] {
        guard let title = libraryTitle, let library = catalogue.library,
              let genres = (library.byID[title.id] ?? title).genres, !genres.isEmpty else { return [] }
        let seed = Set(genres)
        return library.all.compactMap { candidate -> (LibraryTitle, Int)? in
            guard candidate.id != title.id, candidate.type == title.type else { return nil }
            let count = seed.intersection(candidate.genres ?? []).count
            return count > 0 ? (candidate, count) : nil
        }.sorted {
            if $0.1 == $1.1 { return $0.0.name.localizedStandardCompare($1.0.name) == .orderedAscending }
            return $0.1 > $1.1
        }.prefix(12).map { $0.0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            let remote = origin == loaded ? suggested : []
            let local = remote.isEmpty ? genreMatches : []
            if !remote.isEmpty || !local.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    MediaDetailHeading("Похожие")
                        .padding(.horizontal, sizeClass == .regular ? 52 : 20)
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(remote) { item in
                                DiscoveryPosterLink(api: api, item: item).frame(width: posterWidth)
                            }
                            ForEach(local) { title in
                                NavigationLink(value: title) { MediaPoster(api: api, title: title) }
                                    .buttonStyle(.plain)
                                    .frame(width: posterWidth)
                            }
                        }.scrollTargetLayout()
                    }
                    .contentMargins(.horizontal, sizeClass == .regular ? 52 : 20, for: .scrollContent)
                    .scrollTargetBehavior(.viewAligned)
                    .scrollIndicators(.hidden)
                }.padding(.top, 4)
            }
        }
        .task(id: origin) {
            guard let origin, loaded != origin else { return }
            let path = "api/media/discover/similar/\(origin.kind.rawValue)/\(origin.id)"
            guard let items: [DiscoveryTitle] = try? await api.get(path, query: [.init(name: "idType", value: origin.idType)]),
                  !Task.isCancelled else { return }
            var seen = Set<String>()
            suggested = Array(items.filter {
                !(origin.idType == "tmdb" && $0.kind == origin.kind && $0.tmdbId == origin.id) && seen.insert($0.id).inserted
            }.prefix(20))
            loaded = origin
        }
    }
}
