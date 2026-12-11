import SwiftUI

struct MobileMediaDetail: View {
    let api: PultraAPI
    let title: LibraryTitle

    @EnvironmentObject private var video: MobileMediaPlayback
    @EnvironmentObject private var catalogue: MobileLibraryState
    @EnvironmentObject private var navigation: MobileNavigation
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var selection: MobileVideoSelection?
    @State private var autoplayPending: Bool
    @State private var movie: MobileMovieDetail?
    @State private var seriesInfo: MobileSeriesMetadata?
    @State private var seasons: [MediaSeason] = []
    @State private var recent: [MobileResumeItem]?
    @State private var loading = true
    @State private var failure: String?
    @State private var retry = 0

    init(api: PultraAPI, title: LibraryTitle, autoplay: Bool = false, selection: MobileVideoSelection? = nil) {
        self.api = api
        self.title = title
        _selection = State(initialValue: selection)
        _autoplayPending = State(initialValue: autoplay && selection == nil)
    }

    private var resumes: [MobileResumeItem] { recent ?? catalogue.resumes }

    private var continuation: MobileResumeItem? {
        resumes.first {
            title.type == .series ? $0.seriesId == title.id : $0.id == (movie?.jellyfinId ?? title.id)
        }
    }

    private var displayTitle: String {
        if let name = movie?.title ?? seriesInfo?.title, !name.isEmpty, name != "—" { return name }
        return title.name
    }

    private struct Episode {
        let season: Int
        let value: MediaEpisode

        var label: String {
            value.episodeNumber.map { "S\(season)E\($0)" } ?? value.name
        }
    }

    // The Jellyfin inventory is ordered by season and episode and contains playable files only.
    private var episodes: [Episode] {
        seasons.flatMap { season in season.episodes.map { Episode(season: season.seasonNumber, value: $0) } }
    }

    private func select(_ episode: Episode) -> MobileVideoSelection {
        .init(id: episode.value.id, title: episode.value.playbackTitle(series: displayTitle, season: episode.season),
              start: resumes.first { $0.id == episode.value.id }?.positionSeconds ?? 0)
    }

    private var watchAction: (label: String, item: MobileVideoSelection)? {
        if let resume = continuation { return ("Продолжить просмотр", resume.selection) }
        if title.type == .movie {
            guard movie?.hasFile != false else { return nil }
            return ("Смотреть", .init(id: movie?.jellyfinId ?? title.id, title: displayTitle, start: 0))
        }
        let queue = episodes
        if let first = queue.first(where: { !$0.value.played }) {
            let verb = queue.contains { $0.value.played } ? "Продолжить" : "Смотреть"
            return ("\(verb) с \(first.label)", select(first))
        }
        return queue.first.map { ("Смотреть с начала", select($0)) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                hero
                VStack(alignment: .leading, spacing: 16) {
                    if let overview = movie?.overview ?? seriesInfo?.overview, !overview.isEmpty {
                        Text(overview).font(.body).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if let failure {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(failure).font(.callout).foregroundStyle(.secondary)
                            Button("Повторить") { retry += 1 }
                        }
                    } else if loading && seasons.isEmpty && movie == nil && selection == nil {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                    if title.type == .series { seasonLinks }
                }.padding(.horizontal, 18)
            }.padding(.bottom, 20)
        }
        .background(MobileTheme.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: [retry, video.revision]) { await load() }
        .task(id: title.id) {
            guard title.type == .series, seriesInfo == nil else { return }
            let metadata = try? await api.seriesMetadata(title.id)
            if !Task.isCancelled { seriesInfo = metadata }
        }
    }

    @ViewBuilder private var hero: some View {
        if let selection {
            let queue = episodes
            let index = queue.firstIndex { $0.value.id == selection.id }
            let previous = index.flatMap { $0 > 0 ? queue[$0 - 1] : nil }
            let next = index.flatMap { $0 + 1 < queue.count ? queue[$0 + 1] : nil }
            MobileInlineVideo(api: api, selection: selection,
                              previous: previous.map { episode in { self.selection = select(episode) } },
                              next: next.map { episode in { self.selection = select(episode) } },
                              onStop: { self.selection = nil },
                              onEnded: { self.selection = next.map(select) })
                .aspectRatio(16 / 9, contentMode: .fit)
        } else {
            HStack(alignment: .bottom, spacing: 24) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(title.type == .series ? "СЕРИАЛ" : "ФИЛЬМ")
                        .font(.caption.monospaced().weight(.semibold)).tracking(2)
                        .foregroundStyle(.white.opacity(0.72))
                    Text(displayTitle.uppercased())
                        .font(MobileTheme.display(sizeClass == .regular ? 56 : 40)).lineSpacing(-3)
                        .accessibilityAddTraits(.isHeader)
                    if !facts.isEmpty { Text(facts).font(.subheadline.monospacedDigit()) }
                    let genres = movie?.genres ?? seriesInfo?.genres ?? title.genres ?? []
                    if !genres.isEmpty {
                        Text(genres.prefix(4).joined(separator: " · ")).font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    if let action = watchAction {
                        Button {
                            autoplayPending = false
                            selection = action.item
                        } label: {
                            Label(action.label, systemImage: "play.fill").multilineTextAlignment(.leading)
                        }
                        .modifier(MediaPlayStyle())
                        .accessibilityIdentifier("media.play")
                    } else if movie?.hasFile == false {
                        Text("Файл недоступен").font(.subheadline)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if sizeClass == .regular {
                    MediaArtwork(url: api.posterURL(itemID: title.id), symbol: "film", ratio: 2 / 3)
                        .frame(width: 116).clipShape(RoundedRectangle(cornerRadius: 9))
                }
            }
            .foregroundStyle(.white)
            .padding(sizeClass == .regular ? 32 : 20)
            .frame(maxWidth: .infinity, minHeight: sizeClass == .regular ? 390 : 300, alignment: .bottomLeading)
            .background {
                GeometryReader { geometry in
                    MediaArtwork(url: api.backdropURL(itemID: title.id), fallback: api.posterURL(itemID: title.id),
                                 symbol: title.type == .series ? "tv" : "film",
                                 ratio: geometry.size.width / max(1, geometry.size.height))
                    .overlay {
                        LinearGradient(colors: [.black.opacity(0.1), .black.opacity(0.82)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                }
            }
        }
    }

    private var facts: String {
        var values: [String] = []
        if let year = movie?.year ?? title.year { values.append(String(year)) }
        if let runtime = movie?.runtime, runtime > 0 { values.append("\(runtime) мин") }
        if let rating = movie?.rating ?? seriesInfo?.rating, rating > 0 {
            values.append("★ " + rating.formatted(.number.precision(.fractionLength(1))))
        }
        return values.joined(separator: "  ·  ")
    }

    @ViewBuilder private var seasonLinks: some View {
        if !seasons.isEmpty {
            Text("Сезоны").font(.title2.bold())
            LazyVStack(spacing: 0) {
                ForEach(seasons) { season in
                    NavigationLink(value: MobileSeasonRoute(series: title, season: season)) {
                        HStack(spacing: 12) {
                            Image(systemName: "rectangle.stack").foregroundStyle(.secondary)
                            Text(season.displayName).font(.headline)
                            Spacer()
                            Text("Серий: \(season.episodes.count)").font(.caption).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 14).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("media.season.\(season.seasonNumber)")
                    Divider()
                }
            }
        } else if !loading && failure == nil {
            Text("Нет доступных серий").foregroundStyle(.secondary)
        }
    }

    private func load() async {
        failure = nil
        loading = true
        async let continued = loadResumes()
        do {
            switch title.type {
            case .movie:
                let detail = try await api.movieDetail(title.id)
                try Task.checkCancellation()
                movie = detail
                if let alias = detail.seriesTarget, navigation.mediaPath.count > 0 {
                    let parent = catalogue.library?.byID[alias.jellyfinId] ?? LibraryTitle(
                        id: alias.jellyfinId, name: title.name, type: .series, year: title.year, played: title.played)
                    var path = navigation.mediaPath
                    path.removeLast()
                    if autoplayPending || selection != nil {
                        let episode = alias.episodeId.map {
                            MobileVideoSelection(id: $0, title: selection?.title ?? title.name, start: selection?.start ?? 0)
                        }
                        path.append(MobilePlayRoute(title: parent, selection: episode))
                    } else {
                        path.append(parent)
                    }
                    navigation.mediaPath = path
                    return
                }
            case .series:
                let available = try await api.seasons(seriesID: title.id)
                try Task.checkCancellation()
                seasons = available.filter { !$0.episodes.isEmpty }
            }
        } catch {
            guard !Task.isCancelled else { return }
            failure = error.localizedDescription
        }
        let latest = await continued
        guard !Task.isCancelled else { return }
        recent = latest
        loading = false
        if autoplayPending, let action = watchAction {
            autoplayPending = false
            selection = action.item
        }
    }

    private func loadResumes() async -> [MobileResumeItem]? {
        if catalogue.loadedRevision == video.revision { return catalogue.resumes }
        return try? await api.continueWatching()
    }
}

private extension MediaSeason {
    var displayName: String { seasonNumber == 0 ? "Спецвыпуски" : "Сезон \(seasonNumber)" }
}

private extension MediaEpisode {
    func playbackTitle(series: String, season: Int) -> String {
        let number = episodeNumber.map { "S\(season)E\($0) " } ?? ""
        return "\(series) — \(number)\(name)"
    }
}

struct MobileSeasonView: View {
    let api: PultraAPI
    let route: MobileSeasonRoute

    @EnvironmentObject private var video: MobileMediaPlayback
    @EnvironmentObject private var catalogue: MobileLibraryState
    @State private var season: MediaSeason
    @State private var loadedRevision: Int?
    @State private var recent: [MobileResumeItem]?

    init(api: PultraAPI, route: MobileSeasonRoute) {
        self.api = api
        self.route = route
        _season = State(initialValue: route.season)
    }

    var body: some View {
        List {
            Section {
                ForEach(season.episodes) { episode in
                    let position = (recent ?? catalogue.resumes).first { $0.id == episode.id }?.positionSeconds ?? 0
                    let selection = MobileVideoSelection(
                        id: episode.id, title: episode.playbackTitle(series: route.series.name, season: season.seasonNumber),
                        start: position)
                    NavigationLink(value: MobilePlayRoute(title: route.series, selection: selection)) {
                        HStack(spacing: 12) {
                            if let number = episode.episodeNumber {
                                Text(String(number)).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 26)
                            }
                            Text(episode.name).font(.body.weight(.medium)).multilineTextAlignment(.leading)
                            Spacer(minLength: 4)
                            Image(systemName: episode.played ? "checkmark.circle" : "play.circle")
                                .foregroundStyle(.secondary)
                                .accessibilityLabel(episode.played ? "Просмотрено" : "Смотреть")
                        }.padding(.vertical, 6)
                    }
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("media.episode.\(episode.id)")
                }
            } header: {
                Text(route.series.name).textCase(nil)
            }
        }
        .scrollContentBackground(.hidden)
        .background(MobileTheme.canvas)
        .navigationTitle(season.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: video.revision) {
            let revision = video.revision
            guard loadedRevision != revision else { return }
            async let continued = api.continueWatching()
            if loadedRevision != nil, let all = try? await api.seasons(seriesID: route.series.id), !Task.isCancelled {
                season = all.first { $0.seasonNumber == season.seasonNumber } ?? season
            }
            if let items = try? await continued, !Task.isCancelled { recent = items }
            if !Task.isCancelled { loadedRevision = revision }
        }
    }
}
