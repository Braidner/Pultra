import SwiftUI

struct MobileMediaDetail: View {
    let api: PultraAPI
    let title: LibraryTitle
    let resumes: [MobileResumeItem]
    let progressRevision: Int
    let play: (MobileVideoSelection) -> Void

    @State private var movie: MobileMovieDetail?
    @State private var seriesInfo: MobileSeriesMetadata?
    @State private var seasons: [MediaSeason] = []
    @State private var loading = true
    @State private var failure: String?
    @State private var retry = 0
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var continuation: MobileResumeItem? {
        resumes.first {
            title.type == .series ? $0.seriesId == title.id : $0.id == (movie?.jellyfinId ?? title.id)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                MediaArtwork(url: api.backdropURL(itemID: title.id), fallback: api.posterURL(itemID: title.id),
                             symbol: title.type == .series ? "tv" : "film", ratio: sizeClass == .regular ? 2.6 : 1.65)
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [.clear, MobileTheme.canvas], startPoint: .center, endPoint: .bottom)
                    }
                    .padding(.horizontal, -18)
                VStack(alignment: .leading, spacing: 8) {
                    Text((movie?.title == "—" ? title.name : (movie?.title ?? title.name)).uppercased())
                        .font(MobileTheme.display(40)).accessibilityAddTraits(.isHeader)
                    Text(facts).font(.subheadline).foregroundStyle(.secondary)
                }
                playAction
                let genres = movie?.genres ?? seriesInfo?.genres ?? []
                if !genres.isEmpty {
                    Text(genres.joined(separator: " · ")).font(.subheadline.bold())
                }
                if let overview = movie?.overview ?? seriesInfo?.overview, !overview.isEmpty {
                    Text(overview).font(.body).textSelection(.enabled)
                }
                if let failure {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(failure).font(.callout).foregroundStyle(.secondary)
                        Button("Повторить") { retry += 1 }
                    }
                } else if loading && seasons.isEmpty && movie == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
                if title.type == .series { seasonLinks }
            }.padding(.horizontal, 18).padding(.bottom, 20)
        }
        .background(MobileTheme.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: [retry, progressRevision]) { await load() }
        .task(id: title.id) {
            // Episode navigation uses the direct Jellyfin inventory even if optional TMDB metadata is slow.
            guard title.type == .series, seriesInfo == nil else { return }
            let metadata = try? await api.seriesMetadata(title.id)
            if !Task.isCancelled { seriesInfo = metadata }
        }
    }

    private var facts: String {
        var values = [title.subtitle]
        if let runtime = movie?.runtime, runtime > 0 { values.append("\(runtime) мин") }
        if let rating = movie?.rating ?? seriesInfo?.rating, rating > 0 {
            values.append("★ " + rating.formatted(.number.precision(.fractionLength(1))))
        }
        return values.joined(separator: "  ·  ")
    }

    @ViewBuilder private var playAction: some View {
        if let resume = continuation {
            playButton("Продолжить просмотр", id: resume.id, name: resume.title, start: resume.positionSeconds ?? 0)
        } else if title.type == .movie {
            if let alias = movie?.seriesTarget {
                if let id = alias.episodeId { playButton("Смотреть серию", id: id, name: title.name) }
                NavigationLink(value: LibraryTitle(id: alias.jellyfinId, name: title.name, type: .series,
                                              year: title.year, played: title.played)) {
                    Label("Открыть сериал", systemImage: "tv")
                }
            } else if movie?.hasFile != false {
                playButton("Смотреть", id: movie?.jellyfinId ?? title.id, name: title.name)
            } else {
                Text("Файл недоступен").font(.subheadline).foregroundStyle(.secondary)
            }
        } else {
            let available = seasons.flatMap(\.episodes)
            if let first = available.first(where: { !$0.played }) ?? available.first {
                playButton("Смотреть · \(first.name)", id: first.id, name: first.name)
            }
        }
    }

    private func playButton(_ label: String, id: String, name: String, start: Double = 0) -> some View {
        Button { play(.init(id: id, title: name, start: start)) } label: {
            Label(label, systemImage: "play.fill").lineLimit(2)
        }
        .modifier(MediaPlayStyle())
        .accessibilityIdentifier("media.play")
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
        do {
            switch title.type {
            case .movie:
                let detail = try await api.movieDetail(title.id)
                try Task.checkCancellation()
                movie = detail
            case .series:
                let available = try await api.seasons(seriesID: title.id)
                try Task.checkCancellation()
                seasons = available.filter { !$0.episodes.isEmpty }
            }
        } catch {
            guard !Task.isCancelled else { return }
            failure = error.localizedDescription
        }
        loading = false
    }
}

private extension MediaSeason {
    var displayName: String { seasonNumber == 0 ? "Спецвыпуски" : "Сезон \(seasonNumber)" }
}

struct MobileSeasonView: View {
    let api: PultraAPI
    let route: MobileSeasonRoute
    let resumes: [MobileResumeItem]

    @EnvironmentObject private var video: MobileMediaPlayback
    @State private var season: MediaSeason
    @State private var loadedRevision: Int
    @State private var recent: [MobileResumeItem]?

    init(api: PultraAPI, route: MobileSeasonRoute, resumes: [MobileResumeItem], revision: Int) {
        self.api = api
        self.route = route
        self.resumes = resumes
        _season = State(initialValue: route.season)
        _loadedRevision = State(initialValue: revision)
    }

    var body: some View {
        List {
            Section {
                ForEach(season.episodes) { episode in
                    Button {
                        let resume = (recent ?? resumes).first { $0.id == episode.id }
                        video.item = .init(id: episode.id, title: episode.name, start: resume?.positionSeconds ?? 0)
                    } label: {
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
            guard video.revision != loadedRevision else { return }
            async let shows = api.seasons(seriesID: route.series.id)
            async let continued = api.continueWatching()
            if let all = try? await shows, !Task.isCancelled {
                season = all.first { $0.seasonNumber == route.season.seasonNumber } ?? route.season
                loadedRevision = video.revision
            }
            if let items = try? await continued, !Task.isCancelled { recent = items }
        }
    }
}
