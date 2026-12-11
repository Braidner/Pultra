import SwiftUI

enum DiscoveryRoute: Hashable {
    case title(DiscoveryTitle)
    case shelf(DiscoveryRail)
    case genre(DiscoveryKind, DiscoveryGenre)
    case genres
    case search
}

extension View {
    func mobileDiscoveryDestinations(api: PultraAPI, store: DiscoveryStore) -> some View {
        navigationDestination(for: DiscoveryRoute.self) { route in
            switch route {
            case let .title(item):
                DiscoveryDetailScreen(api: api, item: item, store: store)
                    .task { if store.preferredTitles == nil { await store.loadPreferences(api) } }
            case let .shelf(rail):
                DiscoveryShelfScreen(api: api, rail: rail, store: store)
            case let .genre(kind, genre):
                DiscoveryGenreScreen(api: api, kind: kind, genre: genre, store: store)
            case .genres:
                if let home = store.home { genreDirectory(home.genres) }
            case .search:
                DiscoverySearchScreen(api: api)
            }
        }
    }

    private func genreDirectory(_ genres: DiscoveryHome.Genres) -> some View {
        List {
            ForEach([DiscoveryKind.movie, .series], id: \.self) { kind in
                let items = kind == .movie ? genres.movie : genres.series
                if !items.isEmpty {
                    Section(kind == .movie ? "Фильмы" : "Сериалы") {
                        ForEach(items) { genre in
                            NavigationLink(genre.name, value: DiscoveryRoute.genre(kind, genre))
                        }
                    }
                }
            }
        }.navigationTitle("Жанры").navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
final class DiscoveryStore: ObservableObject {
    @Published private(set) var preferredTitles: [DiscoveryTitle]?
    @Published private(set) var saving = Set<String>()
    private var revision = 0

    @Published private(set) var home: DiscoveryHome?
    @Published private(set) var because: [DiscoveryRail] = []
    @Published private(set) var failure: String?
    @Published var anchor: String?
    private var refreshTask: Task<Void, Never>?

    // Keep an in-flight refresh when moving between Library and Discovery.
    func refresh(_ api: PultraAPI) async {
        if let refreshTask { await refreshTask.value; return }
        let task = Task {
            async let personalized: [DiscoveryRail]? = try? api.get("api/media/discover/because")
            async let saved: Void = loadPreferences(api)
            do {
                home = try await api.get("api/media/discover/rails")
                failure = nil
            } catch {
                failure = error.localizedDescription
            }
            if let personalized = await personalized { because = personalized }
            await saved
            refreshTask = nil
        }
        refreshTask = task
        await task.value
    }

    func loadPreferences(_ api: PultraAPI) async {
        let initialRevision = revision
        guard let list: [DiscoveryTitle] = try? await api.get("api/media/preferences"),
              !Task.isCancelled, revision == initialRevision else { return }
        preferredTitles = list
    }

    func status(_ item: DiscoveryTitle) -> String? { preferredTitles?.first { $0.id == item.id }?.status }
    func isVisible(_ item: DiscoveryTitle) -> Bool {
        let saved = status(item)
        return saved != "hidden" && saved != "disliked"
    }

    func update(_ item: DiscoveryTitle, status: String?, api: PultraAPI) async throws {
        guard saving.insert(item.id).inserted else { return }
        defer { saving.remove(item.id) }
        var updated = item
        updated.status = status
        if status != nil {
            updated = try await api.post("api/media/preferences", body: JSONEncoder().encode(updated))
        } else {
            try await api.delete("api/media/preferences/\(item.kind.rawValue)/\(item.tmdbId)")
        }
        revision += 1
        var list = preferredTitles ?? []
        list.removeAll { $0.id == item.id }
        if status != nil { list.insert(updated, at: 0) }
        preferredTitles = list
    }
}

struct NativeDiscoveryView: View {
    let api: PultraAPI
    @EnvironmentObject private var store: DiscoveryStore

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if let home = store.home, home.configured {
                        if let hero = home.hero, store.isVisible(hero) {
                            DiscoveryHero(api: api, item: hero, width: proxy.size.width).id("hero")
                        }
                        searchLink.id("search")
                        if !home.genres.movie.isEmpty || !home.genres.series.isEmpty {
                            NavigationLink(value: DiscoveryRoute.genres) {
                                Label("Жанры фильмов и сериалов", systemImage: "square.grid.2x2")
                            }
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 18).id("genres")
                        }
                        let shelves = shelves(for: home)
                        ForEach(shelves) { rail in
                            shelf(rail, width: proxy.size.width).id(rail.key)
                        }
                        if shelves.isEmpty && home.hero == nil {
                            ContentUnavailableView("Пока нет подборок", systemImage: "sparkles.tv")
                        }
                    } else if let home = store.home, home.error == nil && store.failure == nil {
                        ContentUnavailableView("Дискавери не настроено", systemImage: "sparkles.tv",
                            description: Text("Для подборок и поиска подключите TMDB в настройках Pultra."))
                            .padding(.top, 48)
                    } else if store.home == nil && store.failure == nil {
                        ProgressView("Загружаем подборки…").frame(maxWidth: .infinity).padding(.top, 80)
                    }
                    if store.failure != nil || store.home?.error != nil {
                        DiscoveryRetry(message: store.failure ?? "Сервер не смог загрузить подборки.") {
                            Task { await store.refresh(api) }
                        }.padding(.horizontal, 18)
                    }
                }.scrollTargetLayout().padding(.bottom, 20)
            }
            .background(MobileTheme.canvas)
            .scrollPosition(id: $store.anchor, anchor: .top)
            .refreshable { await store.refresh(api) }
        }
        .task { if store.home == nil { await store.refresh(api) } }
    }

    private var searchLink: some View {
        NavigationLink(value: DiscoveryRoute.search) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                Text("Поиск фильмов и сериалов")
                Spacer()
            }.font(.subheadline).foregroundStyle(.secondary)
                .padding(.horizontal, 14).frame(minHeight: 44)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
        }.buttonStyle(.plain).padding(.horizontal, 18)
        .accessibilityIdentifier("discovery.search")
    }

    private func shelves(for home: DiscoveryHome) -> [DiscoveryRail] {
        var rails = home.rails + store.because
        if let preferences = store.preferredTitles {
            rails.removeAll { $0.key == "watchlist" }
            let saved = preferences.filter { $0.status == "watchlist" }
            if !saved.isEmpty {
                rails.insert(.init(key: "watchlist", label: "Мой список", kind: "mixed", items: saved), at: 0)
            }
        }
        return rails.compactMap { rail in
            var visible = rail
            visible.items = rail.items.filter(store.isVisible)
            return visible.items.isEmpty ? nil : visible
        }
    }

    private func shelf(_ rail: DiscoveryRail, width: CGFloat) -> some View {
        let route: DiscoveryRoute
        if let genre = rail.genre, let kind = DiscoveryKind(rawValue: rail.kind) { route = .genre(kind, genre) }
        else { route = .shelf(rail) }
        return VStack(alignment: .leading, spacing: 8) {
            NavigationLink(value: route) {
                MediaShelfHeading(title: rail.label, count: rail.genre == nil ? rail.items.count : nil)
                    .frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.horizontal, 18).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(rail.items.prefix(12)) { item in
                        DiscoveryPosterLink(api: api, item: item).frame(width: min(max(width * 0.33, 112), 185))
                    }
                }.scrollTargetLayout()
            }
            .contentMargins(.horizontal, 18, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden)
        }
    }
}

struct DiscoveryArtwork: View {
    let api: PultraAPI
    let image: String?
    var fallback: String?
    var wide = false
    let symbol: String
    let ratio: CGFloat

    var body: some View {
        if let url = api.discoveryArt(image ?? fallback, width: wide ? "w1280" : "w342") {
            MediaArtwork(url: url, fallback: image == nil ? nil : api.discoveryArt(fallback, width: "w780"),
                         symbol: symbol, ratio: ratio)
        } else {
            Rectangle().fill(Color(.secondarySystemFill)).aspectRatio(ratio, contentMode: .fit)
                .overlay { Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary) }
                .accessibilityHidden(true)
        }
    }
}

private struct DiscoveryHero: View {
    let api: PultraAPI
    let item: DiscoveryTitle
    let width: CGFloat
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let height = min(max(width * 0.9, 345), 480) + (typeSize.isAccessibilitySize ? 150 : 0)
        Rectangle().fill(MobileTheme.canvas).frame(height: height)
            .overlay {
                DiscoveryArtwork(api: api, image: item.backdrop, fallback: item.poster, wide: true,
                                 symbol: item.kind.symbol, ratio: max(width, 1) / height)
            }
            .overlay {
                MediaHeroVignette(width: width)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 8) {
                    MediaHeroEyebrow(text: "В тренде сейчас")
                    Text(item.title).font(MobileTheme.display(width < 520 ? 42 : 64))
                        .kerning(-1).lineLimit(3).minimumScaleFactor(0.75).accessibilityAddTraits(.isHeader)
                    HStack(spacing: 10) {
                        Text(item.catalogueSubtitle).font(.caption.monospaced()).foregroundStyle(.white.opacity(0.82))
                        if let rating = item.rating, rating > 0 { MediaRatingBadge(rating: rating) }
                    }
                    if let overview = item.overview, !overview.isEmpty {
                        Text(overview).font(.subheadline).lineLimit(2)
                    }
                    NavigationLink(value: DiscoveryRoute.title(item)) { Text("Подробнее") }
                        .modifier(MediaPlayStyle()).padding(.top, 4)
                        .accessibilityIdentifier("discovery.hero.detail")
                }.foregroundStyle(.white)
                    .frame(maxWidth: max(1, min(width - 36, 650)), alignment: .leading)
                    .padding(.horizontal, width < 520 ? 18 : 32).padding(.bottom, 24)
            }
    }
}

struct DiscoveryPosterLink: View {
    let api: PultraAPI
    let item: DiscoveryTitle
    var character: String? = nil

    var body: some View {
        NavigationLink(value: DiscoveryRoute.title(item)) {
            VStack(alignment: .leading, spacing: 4) {
                MediaPosterCard(title: item.title, subtitle: item.catalogueSubtitle, rating: item.rating) {
                    DiscoveryArtwork(api: api, image: item.poster, symbol: item.kind.symbol, ratio: 2 / 3)
                }
                if let character, !character.isEmpty {
                    Text(character).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }.buttonStyle(.plain).accessibilityIdentifier("discovery.title." + item.id)
    }
}

struct DiscoveryRetry: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message).font(.callout).foregroundStyle(.secondary)
            Button("Повторить", action: retry)
        }
    }
}
