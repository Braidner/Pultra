import SwiftUI

private enum MediaCatalogueRoute: Hashable {
    case library, search, series
}

struct MobileSeasonRoute: Hashable {
    let series: LibraryTitle
    let season: MediaSeason
}

struct NativeMediaView: View {
    let api: PultraAPI

    @State private var library: [LibraryTitle]?
    @State private var resumes: [MobileResumeItem] = []
    @State private var failure: String?
    @State private var request = UUID()
    @EnvironmentObject private var video: MobileMediaPlayback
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
            let items = library ?? []
            MediaLibraryCatalogue(api: api, titles: route == .series ? items.filter { $0.type == .series } : items,
                                  heading: route == .series ? "Сериалы" : "Медиатека",
                                  showSearchOnOpen: route == .search)
        }
        .navigationDestination(for: MobileSeasonRoute.self) { route in
            MobileSeasonView(api: api, route: route, resumes: resumes, revision: video.revision)
        }
        .task(id: video.revision) {
            if loadedRevision != video.revision || library == nil { await refresh() }
        }
    }

    @ViewBuilder
    private func cinema(library: [LibraryTitle], width: CGFloat) -> some View {
        let spotlight = MediaSpotlight(library: library, resume: resumes.first)
        let remaining = resumes.filter { $0.id != spotlight?.resume?.id }
        let movies = library.filter { $0.type == .movie }
        let series = library.filter { $0.type == .series }
        LazyVStack(alignment: .leading, spacing: 24) {
            if let spotlight {
                MediaFeature(api: api, item: spotlight, width: width, play: { video.item = $0 })
            }
            if !library.isEmpty {
                posterShelf("В медиатеке", titles: mixedShelf(movies, series), route: .library, width: width)
            } else {
                ContentUnavailableView("Медиатека пуста", systemImage: "film",
                    description: Text("Здесь появятся фильмы и сериалы из Jellyfin."))
            }
            if !remaining.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Продолжить просмотр").font(.title3.bold()).padding(.horizontal, 18)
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
            if !movies.isEmpty && !series.isEmpty {
                posterShelf("Сериалы", titles: Array(series.prefix(12)), route: .series, width: width)
            }
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 18)
            }
        }.padding(.bottom, 20)
    }

    // The server groups series before movies. Mix the two kinds on the first shelf.
    private func mixedShelf(_ movies: [LibraryTitle], _ series: [LibraryTitle]) -> [LibraryTitle] {
        let count = min(max(movies.count, series.count), 12)
        return (0..<count).flatMap { index in
            [index < movies.count ? movies[index] : nil, index < series.count ? series[index] : nil].compactMap { $0 }
        }.prefix(12).map { $0 }
    }

    private func posterShelf(_ heading: String, titles: [LibraryTitle], route: MediaCatalogueRoute, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(heading).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                NavigationLink(value: route) {
                    HStack(spacing: 4) {
                        Text("Все")
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }.font(.subheadline).frame(minHeight: 44)
                }
            }.padding(.horizontal, 18)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(titles) { title in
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
            let titles = try await api.library()
            guard !Task.isCancelled, request == id else { return }
            library = titles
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

    init?(library: [LibraryTitle], resume: MobileResumeItem?) {
        self.resume = resume
        if let resume {
            title = resume.title
            let coverID = resume.seriesId ?? resume.id
            artworkID = coverID
            detail = library.first { $0.id == coverID }
        } else if let selected = library.first(where: { $0.type == .movie && !$0.played }) ?? library.first {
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
                    else { ContentUnavailableView("Пока пусто", systemImage: "film") }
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
