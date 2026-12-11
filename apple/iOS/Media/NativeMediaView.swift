import SwiftUI

private enum MediaCatalogueRoute: Hashable {
    case library, search, continueWatching
    case section(MobileLibrarySection)
    case genres
    case genre(id: String, name: String)
}

struct MobileSeasonRoute: Hashable {
    let series: LibraryTitle
    let season: MediaSeason
}

struct NativeMediaView: View {
    let api: PultraAPI

    @State private var library: MobileLibraryIndex?
    @State private var resumes: [MobileResumeItem] = []
    @State private var failure: String?
    @State private var request = UUID()
    @EnvironmentObject private var video: MobileMediaPlayback
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var loadedRevision = -1

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                if let library {
                    cinema(library: library, width: geometry.size.width)
                } else if let failure {
                    ContentUnavailableView {
                        Label("Медиатека недоступна", systemImage: "film")
                    } description: {
                        Text(failure)
                    } actions: {
                        Button("Повторить") { Task { await refresh() } }
                    }.padding(.top, 60)
                } else {
                    ProgressView("Загружаем медиатеку…").padding(.top, 100)
                }
            }
            .refreshable { await refresh() }
            .background(MobileTheme.canvas)
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { MobileBrand(section: "Медиа") }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: MediaCatalogueRoute.search) {
                    Label("Поиск по медиатеке", systemImage: "magnifyingglass")
                }
                .disabled(library == nil)
            }
            ToolbarItem(placement: .topBarTrailing) { MobileAccountButton() }
        }
        .navigationDestination(for: LibraryTitle.self) { title in
            MobileMediaDetail(api: api, title: title, resumes: resumes,
                              progressRevision: video.revision, play: { video.item = $0 })
        }
        .navigationDestination(for: MediaCatalogueRoute.self) { route in
            if let library {
                switch route {
                case .library, .search:
                    MediaLibraryCatalogue(api: api, titles: library.all, showSearchOnOpen: route == .search)
                case .continueWatching:
                    MediaContinueCatalogue(api: api, items: resumes, play: { video.item = $0 })
                case let .section(section):
                    MediaLibraryCatalogue(api: api, titles: library.sections[section] ?? [], heading: section.heading,
                                          emptyDescription: emptyDescription(for: section, library: library))
                case .genres:
                    MediaGenreDirectory(genres: library.genres, hasGroupMetadata: library.hasGroupMetadata)
                case let .genre(id, name):
                    MediaLibraryCatalogue(api: api, titles: library.genresByID[id]?.titles ?? [], heading: name)
                }
            }
        }
        .navigationDestination(for: MobileSeasonRoute.self) { route in
            MobileSeasonView(api: api, route: route, resumes: resumes, revision: video.revision)
        }
        .task(id: video.revision) {
            if loadedRevision != video.revision || library == nil { await refresh() }
        }
    }

    @ViewBuilder
    private func cinema(library: MobileLibraryIndex, width: CGFloat) -> some View {
        let spotlight = MediaSpotlight(library: library, resume: resumes.first)
        let remaining = resumes.filter { $0.id != spotlight?.resume?.id }
        LazyVStack(alignment: .leading, spacing: 24) {
            if let spotlight {
                MediaFeature(api: api, item: spotlight, width: width, play: { video.item = $0 })
            }
            catalogueShortcuts(library, width: width)
            if library.all.isEmpty {
                ContentUnavailableView("Медиатека пуста", systemImage: "film",
                    description: Text("Здесь появятся фильмы и сериалы из Jellyfin."))
            }
            if !remaining.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    sectionHeading("Продолжить просмотр", count: resumes.count, route: .continueWatching)
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 12) {
                            ForEach(remaining) { item in
                                Button {
                                    video.item = .init(id: item.id, title: item.title, start: item.positionSeconds ?? 0)
                                } label: {
                                    VStack(alignment: .leading, spacing: 7) {
                                        MediaArtwork(url: api.backdropURL(itemID: item.seriesId ?? item.id),
                                                     fallback: api.posterURL(itemID: item.seriesId ?? item.id),
                                                     symbol: "film", ratio: 16 / 9)
                                            .overlay(alignment: .bottom) { MediaProgress(percent: item.positionPct) }
                                            .clipShape(RoundedRectangle(cornerRadius: 8))
                                        Text(item.title).font(.subheadline.weight(.semibold))
                                            .lineLimit(2).multilineTextAlignment(.leading)
                                    }.frame(width: min(width * 0.58, 270), alignment: .leading)
                                }
                                .buttonStyle(.plain)
                            }
                        }.scrollTargetLayout()
                    }
                    .contentMargins(.horizontal, 18, for: .scrollContent)
                    .scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden)
                }
            }
            ForEach(MobileLibrarySection.allCases, id: \.self) { section in
                if let titles = library.sections[section], !titles.isEmpty {
                    posterShelf(section.heading, titles: titles, route: .section(section), width: width)
                }
            }
            if !library.genres.isEmpty { genreShelf(library) }
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 18)
            }
        }.padding(.bottom, 20)
    }

    private func catalogueShortcuts(_ library: MobileLibraryIndex, width: CGFloat) -> some View {
        let columns = typeSize.isAccessibilitySize ? 1 : (width >= 1080 ? 6 : (width >= 580 ? 3 : 2))
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns),
                         alignment: .leading, spacing: 8) {
            shortcut("Вся медиатека", count: library.all.count, route: .library, expanded: true)
            shortcut("Жанры", count: library.hasGroupMetadata ? library.genres.count : nil, route: .genres, expanded: true)
            ForEach([MobileLibrarySection.movies, .series, .animation, .anime], id: \.self) { section in
                let known = section == .movies || section == .series || library.hasGroupMetadata
                shortcut(section.heading, count: known ? (library.sections[section]?.count ?? 0) : nil,
                         route: .section(section), expanded: true)
            }
        }.padding(.horizontal, 18)
    }

    private func shortcut(_ name: String, count: Int?, route: MediaCatalogueRoute, expanded: Bool = false) -> some View {
        NavigationLink(value: route) {
            HStack(spacing: 6) {
                Text(name).font(.subheadline.weight(.medium))
                if expanded { Spacer(minLength: 0) }
                if let count { Text(count.formatted()).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
            .frame(minHeight: 44).padding(.horizontal, 12)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: expanded ? 11 : 22))
        }
        .buttonStyle(.plain)
    }

    private func emptyDescription(for section: MobileLibrarySection, library: MobileLibraryIndex) -> String {
        if !library.hasGroupMetadata && !library.all.isEmpty && (section == .animation || section == .anime) {
            return "Сервер пока не передал категории медиатеки."
        }
        return "В этой подборке пока нет тайтлов."
    }

    private func genreShelf(_ library: MobileLibraryIndex) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeading("Жанры", count: library.genres.count, route: .genres)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(library.featuredGenres) { genre in
                        shortcut(genre.name, count: genre.titles.count, route: .genre(id: genre.id, name: genre.name))
                    }
                }
            }
            .contentMargins(.horizontal, 18, for: .scrollContent)
            .scrollIndicators(.hidden)
        }
    }

    private func sectionHeading(_ name: String, count: Int, route: MediaCatalogueRoute) -> some View {
        NavigationLink(value: route) {
            HStack(spacing: 8) {
                Text(name).font(.title3.bold()).foregroundStyle(.primary)
                Spacer()
                Text(count.formatted()).font(.subheadline.monospacedDigit())
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .padding(.horizontal, 18)
    }

    private func posterShelf(_ heading: String, titles: [LibraryTitle], route: MediaCatalogueRoute, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading(heading, count: titles.count, route: route)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(titles.prefix(12)) { title in
                        NavigationLink(value: title) {
                            MediaPoster(api: api, title: title).frame(width: min(max(width * 0.33, 112), 185))
                        }.buttonStyle(.plain).accessibilityIdentifier("media.title.\(title.id)")
                    }
                }.scrollTargetLayout()
            }
            .contentMargins(.horizontal, 18, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden)
        }
    }

    private func refresh() async {
        let id = UUID()
        request = id
        async let continued = api.continueWatching()
        do {
            let catalog = try await MobileLibraryIndex.load(using: api)
            guard !Task.isCancelled, request == id else { return }
            library = catalog
            loadedRevision = video.revision
            failure = nil
        } catch {
            guard !Task.isCancelled, request == id else { return }
            failure = error.localizedDescription
        }
        if let recent = try? await continued, !Task.isCancelled, request == id { resumes = recent }
    }
}

private struct MediaSpotlight {
    let title: String
    let artworkID: String
    let detail: LibraryTitle?
    let resume: MobileResumeItem?

    init?(library: MobileLibraryIndex, resume: MobileResumeItem?) {
        self.resume = resume
        if let resume {
            title = resume.title
            let coverID = resume.seriesId ?? resume.id
            artworkID = coverID
            detail = library.byID[coverID]
        } else if let selected = library.featuredTitle {
            title = selected.name
            artworkID = selected.id
            detail = selected
        } else { return nil }
    }
}

private struct MediaFeature: View {
    let api: PultraAPI
    let item: MediaSpotlight
    let width: CGFloat
    let play: (MobileVideoSelection) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    private var height: CGFloat {
        let base = width < 520 ? min(max(340, width * 0.98), 470) : min(max(340, width * 0.53), 480)
        return typeSize.isAccessibilitySize ? base + 140 : base
    }

    var body: some View {
        Rectangle().fill(MobileTheme.canvas)
            .frame(height: height)
            .overlay {
                MediaArtwork(url: api.backdropURL(itemID: item.artworkID), fallback: api.posterURL(itemID: item.artworkID),
                             symbol: "film", ratio: width / height)
            }
            .overlay {
                LinearGradient(stops: [.init(color: .clear, location: 0.1),
                                       .init(color: .black.opacity(0.22), location: 0.48),
                                       .init(color: .black.opacity(0.92), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(item.title.uppercased())
                        .font(MobileTheme.display(width < 520 ? 45 : 66))
                        .kerning(-1.5).lineSpacing(-4).lineLimit(typeSize.isAccessibilitySize ? 4 : 3)
                        .minimumScaleFactor(0.72).accessibilityAddTraits(.isHeader)
                    if let detail = item.detail {
                        Text(detail.subtitle).font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.88))
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { actions }
                        VStack(alignment: .leading, spacing: 6) { actions }
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, width < 520 ? 18 : 32).padding(.bottom, 26)
            }
            .overlay(alignment: .bottom) {
                if let resume = item.resume {
                    MediaProgress(percent: resume.positionPct).padding(.horizontal, width < 520 ? 18 : 32)
                }
            }
    }

    @ViewBuilder private var actions: some View {
        if let resume = item.resume {
            Button {
                play(.init(id: resume.id, title: resume.title, start: resume.positionSeconds ?? 0))
            } label: { Label("Продолжить", systemImage: "play.fill") }
                .modifier(MediaPlayStyle())
        } else if let title = item.detail, title.type == .movie {
            Button { play(.init(id: title.id, title: title.name, start: 0)) } label: {
                Label("Смотреть", systemImage: "play.fill")
            }.modifier(MediaPlayStyle())
        }
        if let title = item.detail {
            NavigationLink(value: title) { Label(title.type == .series ? "О сериале" : "О фильме", systemImage: "info.circle") }
                .modifier(MediaDetailActionStyle())
        }
    }
}

struct MediaPlayStyle: ViewModifier {
    func body(content: Content) -> some View {
        let button = content.font(.subheadline.bold()).controlSize(.large)
            .tint(MobileTheme.accent).foregroundStyle(.black)
        #if compiler(>=6.2)
        if #available(iOS 26, *) { button.buttonStyle(.glassProminent) }
        else { button.buttonStyle(.borderedProminent) }
        #else
        button.buttonStyle(.borderedProminent)
        #endif
    }
}

private struct MediaDetailActionStyle: ViewModifier {
    func body(content: Content) -> some View {
        let button = content.font(.subheadline.weight(.semibold)).tint(.white).controlSize(.large)
        #if compiler(>=6.2)
        if #available(iOS 26, *) { button.buttonStyle(.glass) }
        else { button.buttonStyle(.bordered) }
        #else
        button.buttonStyle(.bordered)
        #endif
    }
}

extension LibraryTitle {
    var subtitle: String {
        [type == .movie ? "Фильм" : "Сериал", year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
    }
}

struct MediaProgress: View {
    let percent: Int
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Color.white.opacity(0.25)
                Color.accentColor.frame(width: proxy.size.width * CGFloat(max(0, min(percent, 100))) / 100)
            }
        }
        .frame(height: 3)
        .accessibilityLabel("Просмотрено \(percent) процентов")
    }
}

struct MediaPoster: View {
    let api: PultraAPI
    let title: LibraryTitle

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            MediaArtwork(url: api.posterURL(itemID: title.id), symbol: title.type == .series ? "tv" : "film", ratio: 2 / 3)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .bottomTrailing) {
                    if title.played {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.white, .black.opacity(0.7)).padding(6).accessibilityLabel("Просмотрено")
                    }
                }
            Text(title.name).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
            Text(title.subtitle).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}

struct MediaArtwork: View {
    let url: URL
    var fallback: URL?
    let symbol: String
    let ratio: CGFloat

    var body: some View {
        Rectangle().fill(Color(.secondarySystemFill)).aspectRatio(ratio, contentMode: .fit)
            .overlay {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else if case .failure = phase, let fallback {
                        AsyncImage(url: fallback) { fallbackPhase in
                            if let image = fallbackPhase.image { image.resizable().scaledToFill() }
                            else { placeholder }
                        }
                    } else { placeholder }
                }
            }.clipped().accessibilityHidden(true)
    }

    private var placeholder: some View {
        Image(systemName: symbol).font(.largeTitle.weight(.light)).foregroundStyle(.secondary)
    }
}

private struct MediaLibraryCatalogue: View {
    let api: PultraAPI
    let titles: [LibraryTitle]
    var heading = "Медиатека"
    var showSearchOnOpen = false
    var emptyDescription = "В этой подборке пока нет тайтлов."
    @State private var query = ""
    @State private var filter: LibraryTitleKind?
    @State private var searching = false
    @State private var didAutofocus = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var visible: [LibraryTitle] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return titles.filter { title in
            (filter == nil || title.type == filter) && (search.isEmpty || title.name.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if titles.contains(where: { $0.type == .movie }) && titles.contains(where: { $0.type == .series }) {
                    Picker("Тип", selection: $filter) {
                        Text("Все").tag(nil as LibraryTitleKind?)
                        Text("Фильмы").tag(LibraryTitleKind.movie as LibraryTitleKind?)
                        Text("Сериалы").tag(LibraryTitleKind.series as LibraryTitleKind?)
                    }.pickerStyle(.segmented)
                }
                if visible.isEmpty {
                    if !query.isEmpty { ContentUnavailableView.search(text: query) }
                    else { ContentUnavailableView("Пока пусто", systemImage: "film", description: Text(emptyDescription)) }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: sizeClass == .regular ? 152 : 132),
                                                spacing: 12, alignment: .top)], alignment: .leading, spacing: 18) {
                        ForEach(visible) { title in
                            NavigationLink(value: title) { MediaPoster(api: api, title: title) }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("media.title.\(title.id)")
                        }
                    }
                }
            }.padding(18)
        }
        .background(MobileTheme.canvas)
        .navigationTitle(heading)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, isPresented: $searching, prompt: "Название фильма или сериала")
        .onAppear {
            if showSearchOnOpen && !didAutofocus {
                didAutofocus = true
                searching = true
            }
        }
    }
}


private struct MediaContinueCatalogue: View {
    let api: PultraAPI
    let items: [MobileResumeItem]
    let play: (MobileVideoSelection) -> Void
    @State private var query = ""

    private var visible: [MobileResumeItem] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return search.isEmpty ? items : items.filter { $0.title.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List(visible) { item in
            Button {
                play(.init(id: item.id, title: item.title, start: item.positionSeconds ?? 0))
            } label: {
                HStack(spacing: 12) {
                    MediaArtwork(url: api.posterURL(itemID: item.seriesId ?? item.id), symbol: "film", ratio: 2 / 3)
                        .frame(width: 48).clipShape(RoundedRectangle(cornerRadius: 5))
                    VStack(alignment: .leading, spacing: 8) {
                        Text(item.title).multilineTextAlignment(.leading)
                        MediaProgress(percent: item.positionPct)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "play.circle").accessibilityHidden(true)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .overlay {
            if visible.isEmpty {
                if !items.isEmpty { ContentUnavailableView.search(text: query) }
                else { ContentUnavailableView("Пока пусто", systemImage: "play.circle") }
            }
        }
        .scrollContentBackground(.hidden).background(MobileTheme.canvas)
        .navigationTitle("Продолжить просмотр").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Название фильма или серии")
    }
}

private struct MediaGenreDirectory: View {
    let genres: [MobileGenreShelf]
    let hasGroupMetadata: Bool
    @State private var query = ""

    private var visible: [MobileGenreShelf] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return search.isEmpty ? genres : genres.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List(visible) { genre in
            NavigationLink(value: MediaCatalogueRoute.genre(id: genre.id, name: genre.name)) {
                HStack {
                    Text(genre.name)
                    Spacer()
                    Text(genre.titles.count.formatted()).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }.padding(.vertical, 5)
            }
        }
        .overlay {
            if visible.isEmpty {
                if !genres.isEmpty { ContentUnavailableView.search(text: query) }
                else {
                    ContentUnavailableView("Жанры пока не указаны", systemImage: "tag", description:
                        Text(hasGroupMetadata ? "В медиатеке пока нет тайтлов с жанрами." : "Сервер пока не передал жанры медиатеки."))
                }
            }
        }
        .scrollContentBackground(.hidden).background(MobileTheme.canvas)
        .navigationTitle("Жанры").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Название жанра")
    }
}
