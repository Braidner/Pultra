import SwiftUI

private struct DiscoveryGrid: View {
    let api: PultraAPI
    let items: [DiscoveryTitle]
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let column = GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 200 : sizeClass == .regular ? 152 : 132),
                              spacing: 12, alignment: .top)
        LazyVGrid(columns: [column], alignment: .leading, spacing: 18) {
            ForEach(items) { DiscoveryPosterLink(api: api, item: $0) }
        }
    }
}

struct DiscoveryShelfScreen: View {
    let api: PultraAPI
    let rail: DiscoveryRail
    @ObservedObject var store: DiscoveryStore

    var body: some View {
        let items = rail.key == "watchlist" ? store.preferredTitles?.filter { $0.status == "watchlist" } ?? rail.items
                                            : rail.items.filter(store.isVisible)
        ScrollView {
            if items.isEmpty {
                ContentUnavailableView("В подборке пока пусто", systemImage: "film")
            } else {
                DiscoveryGrid(api: api, items: items).padding(18)
            }
        }.background(MobileTheme.canvas).navigationTitle(rail.label).navigationBarTitleDisplayMode(.inline)
    }
}

struct DiscoverySearchScreen: View {
    let api: PultraAPI
    @State private var input = ""
    @State private var results: [DiscoveryTitle] = []
    @State private var completed: String?
    @State private var failure: String?
    @State private var retry = 0
    @State private var focused = false
    @State private var didFocus = false
    private var query: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            if query.isEmpty {
                ContentUnavailableView("Поиск в Дискавери", systemImage: "magnifyingglass",
                                       description: Text("Введите название фильма или сериала."))
            } else if completed != query {
                ProgressView("Ищем…").padding()
            } else if let failure {
                DiscoveryRetry(message: failure) { retry += 1 }.padding()
            } else if results.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                DiscoveryGrid(api: api, items: results).padding(18)
            }
        }
        .background(MobileTheme.canvas)
        .navigationTitle("Поиск").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $input, isPresented: $focused, prompt: "Название фильма или сериала")
        .onAppear { if !didFocus { didFocus = true; focused = true } }
        .task(id: [query, String(retry)]) {
            let requested = query
            guard !requested.isEmpty else { completed = nil; results = []; return }
            if completed == requested && failure == nil { return }
            completed = nil
            do {
                try await Task.sleep(for: .milliseconds(300))
                let items: [DiscoveryTitle] = try await api.get("api/media/tmdb/search", query: [
                    .init(name: "q", value: requested)
                ])
                guard !Task.isCancelled, requested == query else { return }
                results = items
                failure = nil
            } catch {
                guard !Task.isCancelled, requested == query else { return }
                failure = error.localizedDescription
            }
            completed = requested
        }
    }
}

private enum DiscoveryOrder: String, CaseIterable {
    case popular = "По популярности"
    case rating = "По рейтингу"
    case newest = "По дате выхода"

    func parameter(for kind: DiscoveryKind) -> String {
        switch self {
        case .popular: return "popularity.desc"
        case .rating: return "vote_average.desc"
        case .newest: return kind == .movie ? "primary_release_date.desc" : "first_air_date.desc"
        }
    }
}

struct DiscoveryGenreScreen: View {
    let api: PultraAPI
    let kind: DiscoveryKind
    let genre: DiscoveryGenre
    @ObservedObject var store: DiscoveryStore
    @State private var order = DiscoveryOrder.popular
    @State private var page = 1
    @State private var retry = 0
    @State private var items: [DiscoveryTitle] = []
    @State private var lastLoadedPage = 0
    @State private var hasMore = false
    @State private var loading = true
    @State private var failure: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("Сортировка", selection: $order) {
                    ForEach(DiscoveryOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.menu).accessibilityIdentifier("discovery.genre.sort")
                let visible = items.filter(store.isVisible)
                if !visible.isEmpty {
                    DiscoveryGrid(api: api, items: visible)
                } else if !loading && failure == nil {
                    ContentUnavailableView("В этом жанре пока пусто", systemImage: kind.symbol)
                }
                if loading {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical)
                } else if let failure {
                    DiscoveryRetry(message: failure) { retry += 1 }
                } else if hasMore {
                    Button("Показать ещё") {
                        loading = true
                        page += 1
                    }.frame(maxWidth: .infinity).controlSize(.large).buttonStyle(.bordered)
                    .accessibilityIdentifier("discovery.genre.more")
                }
            }.padding(18)
        }
        .background(MobileTheme.canvas)
        .navigationTitle(genre.name).navigationBarTitleDisplayMode(.inline)
        .onChange(of: order) {
            page = 1
            lastLoadedPage = 0
            items = []
            loading = true
            hasMore = false
            failure = nil
        }
        .task(id: [order.rawValue, String(page), String(retry)]) {
            if page == lastLoadedPage && failure == nil { return }
            let requestedPage = page
            let requestedOrder = order
            loading = true
            do {
                let fetched: [DiscoveryTitle] = try await api.get("api/media/discover/genre/\(kind.rawValue)/\(genre.id)", query: [
                    .init(name: "page", value: String(requestedPage)),
                    .init(name: "sort", value: requestedOrder.parameter(for: kind))
                ])
                guard !Task.isCancelled, page == requestedPage, order == requestedOrder else { return }
                var current = requestedPage == 1 ? [] : items
                var seen = Set(current.map(\.id))
                current.append(contentsOf: fetched.filter { seen.insert($0.id).inserted })
                items = current
                lastLoadedPage = requestedPage
                // Pultra filters hidden items on each page, so a short page can still have successors.
                hasMore = !fetched.isEmpty && requestedPage < 500
                failure = nil
            } catch {
                guard !Task.isCancelled, page == requestedPage, order == requestedOrder else { return }
                failure = error.localizedDescription
            }
            loading = false
        }
    }
}

struct DiscoveryDetailScreen: View {
    let api: PultraAPI
    let item: DiscoveryTitle
    @ObservedObject var store: DiscoveryStore
    @State private var detail: DiscoveryDetail?
    @State private var loading = true
    @State private var failure: String?
    @State private var actionFailure: String?
    @State private var retry = 0
    var body: some View {
        Group {
            if let title = detail?.libraryTitle(for: item) {
                MobileMediaDetail(api: api, title: title)
            } else {
                GeometryReader { viewport in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            MobileTitleHero(
                                title: detailTitle, kindLabel: item.kind.label, facts: facts, overview: overview,
                                genres: detail?.genres ?? [],
                                posterURL: api.discoveryArt(detail?.posterRemote ?? item.poster, width: "w342"),
                                backdropURL: api.discoveryArt(detail?.backdropRemote ?? item.backdrop, width: "w1280"),
                                viewport: viewport.size
                            ) {
                                if store.preferredTitles != nil {
                                    let saved = store.status(item) == "watchlist"
                                    Button { setPreference(saved ? nil : "watchlist") } label: {
                                        Label(saved ? "Убрать из списка" : "В мой список",
                                              systemImage: saved ? "bookmark.slash" : "bookmark")
                                    }
                                    .buttonStyle(MobileDetailPlayButton()).disabled(store.saving.contains(item.id))
                                }
                            }
                            MobileTitleAbout(item: item, detail: detail)
                            Group {
                                if loading {
                                    ProgressView().frame(maxWidth: .infinity)
                                } else if let failure {
                                    DiscoveryRetry(message: failure) { retry += 1 }
                                } else {
                                    Label("Пока нет в медиатеке", systemImage: "film")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            }.padding(.horizontal, viewport.size.width >= 760 ? 52 : 20)
                            MobileCastShelf(api: api, source: MediaTitleProvider(item))
                            MobileSimilarTitles(api: api, item: item)
                        }.padding(.bottom, 24)
                    }
                }.background(MobileTheme.canvas)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if store.preferredTitles == nil {
                        Button("Загрузить мой список") { Task { await store.loadPreferences(api) } }
                    } else {
                        let current = store.status(item)
                        Button {
                            setPreference(current == "watchlist" ? nil : "watchlist")
                        } label: {
                            Label(current == "watchlist" ? "Убрать из списка" : "В мой список",
                                  systemImage: current == "watchlist" ? "bookmark.slash" : "bookmark")
                        }
                        Button {
                            setPreference(current == "hidden" ? nil : "hidden")
                        } label: {
                            Label(current == "hidden" ? "Вернуть в подборки" : "Скрыть из подборок",
                                  systemImage: current == "hidden" ? "eye" : "eye.slash")
                        }
                    }
                } label: {
                    if store.saving.contains(item.id) { ProgressView() }
                    else { Label("Действия с подборками", systemImage: "ellipsis.circle") }
                }
                .disabled(store.saving.contains(item.id))
                .accessibilityIdentifier("discovery.preference")
            }
        }
        .alert("Не удалось изменить список", isPresented: Binding(get: { actionFailure != nil },
                                                                  set: { if !$0 { actionFailure = nil } })) {
            Button("Закрыть", role: .cancel) {}
        } message: {
            Text(actionFailure ?? "")
        }
        .task {
            if store.preferredTitles == nil { await store.loadPreferences(api) }
        }
        .task(id: retry) {
            if detail != nil { return }
            loading = true
            do {
                let metadata: DiscoveryDetail = try await api.get("api/media/discover/detail/\(item.kind.rawValue)/\(item.tmdbId)",
                                                                   query: [.init(name: "idType", value: "tmdb")])
                guard !Task.isCancelled else { return }
                detail = metadata
                failure = nil
            } catch {
                guard !Task.isCancelled else { return }
                failure = error.localizedDescription
            }
            loading = false
        }
    }

    private var detailTitle: String {
        guard let name = detail?.title, !name.isEmpty, name != "—" else { return item.title }
        return name
    }

    private var overview: String? {
        detail?.overview.flatMap { $0.isEmpty ? nil : $0 } ?? item.overview
    }

    private var facts: [String] {
        var values: [String] = []
        if let year = item.year { values.append(String(year)) }
        if let runtime = detail?.runtime, runtime > 0 {
            values.append(item.kind == .series ? "\(runtime) мин / эп." : "\(runtime) мин")
        }
        if let rating = item.rating, rating > 0 {
            values.append("★ " + rating.formatted(.number.precision(.fractionLength(1))))
        }
        return values
    }

    private func setPreference(_ status: String?) {
        Task {
            do { try await store.update(item, status: status, api: api) }
            catch { actionFailure = error.localizedDescription }
        }
    }
}
