import SwiftUI

struct MobileMediaDetail: View {
    let api: PultraAPI
    let title: LibraryTitle

    @EnvironmentObject private var video: MobileMediaPlayback
    @EnvironmentObject private var catalogue: MobileLibraryState
    @EnvironmentObject private var navigation: MobileNavigation
    @Environment(\.dynamicTypeSize) private var typeSize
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

    private var watchAction: (label: String, shortLabel: String, item: MobileVideoSelection)? {
        if let resume = continuation { return ("Продолжить просмотр", "Продолжить", resume.selection) }
        if title.type == .movie {
            guard movie?.hasFile != false else { return nil }
            return ("Смотреть", "Смотреть", .init(id: movie?.jellyfinId ?? title.id, title: displayTitle, start: 0))
        }
        let queue = episodes
        if let first = queue.first(where: { !$0.value.played }) {
            let verb = queue.contains { $0.value.played } ? "Продолжить" : "Смотреть"
            return ("\(verb) с \(first.label)", verb, select(first))
        }
        return queue.first.map { ("Смотреть с начала", "Смотреть", select($0)) }
    }

    var body: some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    hero(in: viewport.size)
                    if let selection {
                        OfflineDownloadButton(video: offlineVideo(for: selection))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, viewport.size.width >= 760 ? 52 : 20)
                    }
                    MobileTitleAbout(title: title, movie: movie, series: seriesInfo)
                    if failure != nil || loading || title.type == .series {
                        VStack(alignment: .leading, spacing: 12) {
                            if let failure {
                                Text(failure).font(.callout).foregroundStyle(.secondary)
                                Button("Повторить") { retry += 1 }
                            } else if loading && seasons.isEmpty && movie == nil && selection == nil {
                                ProgressView().frame(maxWidth: .infinity)
                            }
                            if title.type == .series { seasonLinks }
                        }.padding(.horizontal, viewport.size.width >= 760 ? 52 : 20)
                    }
                    MobileCastShelf(api: api, source: MediaTitleProvider(title: title, movie: movie, series: seriesInfo))
                    MobileSimilarTitles(api: api, title: title, movie: movie, series: seriesInfo)
                }.padding(.bottom, 24)
            }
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

    private var genres: [String] { movie?.genres ?? seriesInfo?.genres ?? title.genres ?? [] }
    private var kindLabel: String { title.type == .series ? "Сериал" : "Фильм" }

    private func hero(in viewport: CGSize) -> some View {
        let poster = api.posterURL(itemID: title.id)
        let backdrop = api.backdropURL(itemID: title.id)
        // The artwork and transport occupy the same rectangle, including when the title wraps.
        return MobileTitleHero(title: displayTitle, kindLabel: kindLabel, facts: facts,
                               overview: movie?.overview ?? seriesInfo?.overview, genres: genres,
                               posterURL: poster, backdropURL: backdrop, viewport: viewport,
                               inLibrary: movie?.hasFile != false) {
            heroActions(wide: viewport.width >= 760)
        }
        .opacity(selection == nil ? 1 : 0)
        .accessibilityHidden(selection != nil)
        .allowsHitTesting(selection == nil)
        .overlay {
            if let selection {
                let queue = episodes
                let index = queue.firstIndex { $0.value.id == selection.id }
                let previous = index.flatMap { $0 > 0 ? queue[$0 - 1] : nil }
                let next = index.flatMap { $0 + 1 < queue.count ? queue[$0 + 1] : nil }
                MobileInlineVideo(api: api, selection: selection, kindLabel: kindLabel, facts: facts,
                                  genres: genres, posterURL: poster, backdropURL: backdrop,
                                  sectionTitle: title.type == .series ? displayTitle : nil,
                                  previous: previous.map { episode in { self.selection = select(episode) } },
                                  next: next.map { episode in { self.selection = select(episode) } },
                                  onStop: { self.selection = nil },
                                  onEnded: { self.selection = next.map(select) })
            }
        }
    }

    private func offlineVideo(for item: MobileVideoSelection) -> OfflineVideo {
        guard title.type == .series else {
            return OfflineVideo(id: item.id, title: displayTitle)
        }
        if let episode = episodes.first(where: { $0.value.id == item.id }) {
            return episode.value.offlineVideo(series: displayTitle, season: episode.season)
        }
        let prefix = displayTitle + " — "
        let name = item.title.hasPrefix(prefix) ? String(item.title.dropFirst(prefix.count)) : item.title
        return OfflineVideo(id: item.id, title: name, seriesTitle: displayTitle)
    }

    @ViewBuilder private func heroActions(wide: Bool) -> some View {
        if let action = watchAction {
            let target = offlineVideo(for: action.item)
            let canDownload = title.type == .series || movie?.hasFile == true
            let stacked = typeSize >= .xxxLarge
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                                 : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
            VStack(alignment: .leading, spacing: 8) {
                if title.type == .series {
                    Text(target.title).font(.footnote.weight(.medium))
                        .foregroundStyle(.white.opacity(0.8)).lineLimit(stacked ? nil : 2)
                }
                layout {
                    Button {
                        autoplayPending = false
                        selection = action.item
                    } label: {
                        Label(wide ? action.label : action.shortLabel, systemImage: "play.fill")
                    }
                    .buttonStyle(MobileDetailPlayButton(expanded: canDownload))
                    .accessibilityLabel(title.type == .series ? action.label + ", " + target.title : action.label)
                    .accessibilityIdentifier("media.play")
                    if canDownload {
                        OfflineDownloadButton(video: target, style: .hero)
                    }
                }
                .frame(maxWidth: wide ? 400 : 360, alignment: .leading)
            }
        } else if movie?.hasFile == false {
            Label("Файл недоступен", systemImage: "exclamationmark.circle")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var facts: [String] {
        var values: [String] = []
        if let year = movie?.year ?? seriesInfo?.year ?? title.year { values.append(String(year)) }
        if let runtime = movie?.runtime ?? seriesInfo?.runtime, runtime > 0 {
            values.append(title.type == .series ? "\(runtime) мин / эп." : "\(runtime) мин")
        }
        if let rating = movie?.rating ?? seriesInfo?.rating, rating > 0 {
            values.append("★ " + rating.formatted(.number.precision(.fractionLength(1))))
        }
        return values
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
    func offlineVideo(series: String, season: Int) -> OfflineVideo {
        let number = episodeNumber.map { "S\(season)E\($0) · " } ?? ""
        return OfflineVideo(id: id, title: number + name, seriesTitle: series)
    }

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
                    HStack(spacing: 10) {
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
                        .buttonStyle(.plain).foregroundStyle(.primary)
                        .accessibilityIdentifier("media.episode.\(episode.id)")
                        OfflineDownloadButton(video: episode.offlineVideo(series: route.series.name,
                                                                          season: season.seasonNumber), style: .icon)
                    }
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

struct MobileTitleHero<Actions: View>: View {
    let title: String
    let kindLabel: String
    let facts: [String]
    let overview: String?
    let genres: [String]
    let posterURL: URL?
    let backdropURL: URL?
    let viewport: CGSize
    var inLibrary = false
    @ViewBuilder var actions: () -> Actions
    @Environment(\.dynamicTypeSize) private var typeSize

    private var wide: Bool { viewport.width >= 760 && !typeSize.isAccessibilitySize }
    private var minimumHeight: CGFloat {
        wide ? max(460, viewport.height * 0.56) : max(300, viewport.height * 0.50)
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: wide ? 36 : 18) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Text(kindLabel.uppercased())
                        .font(.caption2.monospaced().weight(.semibold)).tracking(2.4)
                    if inLibrary {
                        Label("В библиотеке", systemImage: "checkmark.circle")
                            .font(.caption.weight(.medium))
                    }
                }
                .foregroundStyle(.white.opacity(0.76)).padding(.bottom, 8)
                Text(title)
                    .font(MobileTheme.display(wide ? 68 : 46))
                    .tracking(wide ? -0.68 : -0.46).lineSpacing(-4)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader).padding(.bottom, 10)
                if !facts.isEmpty {
                    Text(facts.joined(separator: "  ·  "))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.74)).padding(.bottom, 10)
                }
                if let overview, !overview.isEmpty {
                    Text(overview)
                        .font(wide ? .subheadline : .footnote).lineSpacing(3)
                        .lineLimit(wide ? 3 : 2)
                        .frame(maxWidth: 720, alignment: .leading)
                        .foregroundStyle(.white.opacity(0.84)).padding(.bottom, 12)
                }
                if !genres.isEmpty { MobileDetailGenreChips(genres: genres).padding(.bottom, 14) }
                actions()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if wide, let posterURL {
                MediaArtwork(url: posterURL, symbol: "film", ratio: 2 / 3)
                    .frame(width: 130).clipShape(RoundedRectangle(cornerRadius: 11))
                    .shadow(color: .black.opacity(0.55), radius: 20, y: 12)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, wide ? 52 : 20)
        .padding(.top, wide ? 68 : 46)
        .padding(.bottom, wide ? 42 : 28)
        .frame(maxWidth: .infinity, minHeight: minimumHeight, alignment: .bottomLeading)
        .background {
            GeometryReader { geometry in
                ZStack {
                    Color.black
                    if let art = backdropURL ?? posterURL {
                        MediaArtwork(url: art, fallback: backdropURL == nil ? nil : posterURL, symbol: "film",
                                     ratio: geometry.size.width / max(1, geometry.size.height))
                    }
                    LinearGradient(stops: [
                        .init(color: MobileTheme.canvas.opacity(0.72), location: 0),
                        .init(color: MobileTheme.canvas.opacity(0.32), location: 0.44),
                        .init(color: MobileTheme.canvas.opacity(0.06), location: 0.72),
                        .init(color: .clear, location: 1)
                    ], startPoint: .leading, endPoint: .trailing)
                    LinearGradient(stops: [
                        .init(color: MobileTheme.canvas.opacity(0.72), location: 0),
                        .init(color: MobileTheme.canvas.opacity(0.20), location: 0.28),
                        .init(color: .clear, location: 0.65)
                    ], startPoint: .bottom, endPoint: .top)
                }
            }
        }
    }
}

struct MobileDetailPlayButton: ButtonStyle {
    var expanded = false
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        return configuration.label
            .font(.subheadline.weight(.bold)).foregroundStyle(.white)
            .padding(.horizontal, expanded ? 10 : 22)
            .padding(.vertical, 6)
            .frame(maxWidth: expanded ? .infinity : nil, minHeight: 46)
            .background(Color(red: 0.898, green: 0.2, blue: 0.2), in: shape)
            .overlay { shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.7) }
            .shadow(color: .red.opacity(0.22), radius: 13, y: 7)
            .opacity(configuration.isPressed ? 0.78 : 1)
    }
}

struct MobileDetailGenreChips: View {
    let genres: [String]

    var body: some View {
        DetailChipLayout {
            ForEach(Array(genres.prefix(4).enumerated()), id: \.offset) { _, name in
                Text(name.uppercased())
                    .font(.caption2.weight(.bold)).tracking(0.7)
                    .foregroundStyle(.white.opacity(0.76))
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.24)) }
            }
        }
    }
}

private struct DetailChipLayout: Layout {
    private let spacing: CGFloat = 7

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: width.isFinite ? width : nil, height: nil))
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            usedWidth = max(usedWidth, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return (points, CGSize(width: usedWidth, height: y + rowHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let points = arrange(subviews, width: bounds.width).points
        for (view, point) in zip(subviews, points) {
            view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
                       proposal: .init(width: bounds.width, height: nil))
        }
    }
}
