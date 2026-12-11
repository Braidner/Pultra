import SwiftUI

enum MusicDestination: Hashable {
    case albums, artists, genres, playlists, favorites, search
    case album(String), artist(String), genre(String), playlist(String)
}

struct NativeMusicView: View {
    let api: PultraAPI
    @State private var catalog: MusicCatalog?
    @StateObject private var taste = MusicTasteStore()
    @State private var problem: String?
    @State private var request = UUID()
    @State private var loadedAPI: PultraAPI?

    var body: some View {
        Group {
            if let problem {
                MusicLoadError(message: problem) { await load() }
            } else if let catalog {
                if !catalog.reply.configured {
                    ContentUnavailableView("Музыка не настроена", systemImage: "music.note.house",
                                           description: Text("Подключите Jellyfin на сервере Pultra."))
                } else if !catalog.reply.linked {
                    ContentUnavailableView("Подключите Jellyfin", systemImage: "person.crop.circle.badge.exclamationmark",
                                           description: Text("Привяжите профиль Jellyfin в настройках Pultra и войдите снова."))
                } else {
                    storefront(catalog)
                }
            } else {
                ProgressView("Загружаем фонотеку…")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { MobileBrand(section: "Музыка") }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: MusicDestination.search) {
                    Label("Поиск музыки", systemImage: "magnifyingglass")
                }
                .disabled(catalog == nil || catalog?.reply.linked != true)
            }
            ToolbarItem(placement: .topBarTrailing) { MobileAccountButton() }
        }
        .navigationDestination(for: MusicDestination.self) { destination in
            if let catalog {
                switch destination {
                case .albums:
                    MusicAlbumGroup(api: api, name: "Альбомы", albums: catalog.reply.albums)
                case .artists:
                    directory(catalog, names: catalog.artists, artist: true)
                case .genres:
                    directory(catalog, names: catalog.genres, artist: false)
                case .playlists:
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            MusicPlaylists(api: api, catalog: catalog, store: taste)
                        }
                        .padding()
                    }
                    .navigationTitle("Плейлисты")
                case .favorites:
                    MusicFavorites(api: api, tracks: catalog.likedTracks(taste.value?.likes ?? []))
                case let .playlist(name):
                    if let playlist = taste.value?.playlists.first(where: { $0.name == name }) {
                        MusicPlaylistDetail(api: api, playlist: playlist, catalog: catalog)
                    } else {
                        ContentUnavailableView("Плейлист недоступен", systemImage: "music.note.list")
                    }
                case .search:
                    MusicSearchScreen(catalog: catalog, api: api)
                case let .album(id):
                    if let album = catalog.albumsByID[id] {
                        MusicAlbumDetail(api: api, album: album)
                    } else {
                        ContentUnavailableView("Альбом недоступен", systemImage: "opticaldisc")
                    }
                case let .artist(name):
                    MusicAlbumGroup(api: api, name: name, albums: catalog.artistAlbums[name] ?? [])
                case let .genre(name):
                    MusicAlbumGroup(api: api, name: name, albums: catalog.genreAlbums[name] ?? [])
                }
            }
        }
        .task(id: api) {
            if loadedAPI != api { loadedAPI = api; catalog = nil; taste.value = nil; problem = nil }
            if catalog == nil { await load() }
        }
    }

    private func load() async {
        let id = UUID()
        request = id
        problem = nil
        do {
            let result: MusicLibraryReply = try await api.get("api/music/library")
            guard !Task.isCancelled, request == id else { return }
            catalog = MusicCatalog(reply: result, api: api)
            taste.value = nil
        } catch {
            guard !Task.isCancelled, request == id else { return }
            problem = error.localizedDescription
        }
    }

    private func storefront(_ catalog: MusicCatalog) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                if let feature = catalog.featuredAlbum {
                    MusicFeature(api: api, album: feature)
                    let others = catalog.reply.albums.filter { $0.id != feature.id }
                    if !others.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            sectionLink("Альбомы", to: .albums)
                            ScrollView(.horizontal) {
                                LazyHStack(alignment: .top, spacing: 12) {
                                    ForEach(others.prefix(16)) { album in
                                        MusicAlbumCard(album: album, api: api).frame(width: 146)
                                    }
                                }
                                .scrollTargetLayout()
                            }
                            .contentMargins(.horizontal, 16, for: .scrollContent)
                            .scrollTargetBehavior(.viewAligned)
                            .scrollIndicators(.hidden)
                        }
                    }
                    let queue = feature.entries(for: api)
                    if !queue.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            sectionLink("Треки альбома", to: .album(feature.id))
                            ForEach(0..<min(3, queue.count), id: \.self) { i in
                                MusicPlayRow(queue: queue, index: i, api: api, number: i + 1)
                                    .padding(.horizontal)
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        sectionLink("Исполнители", to: .artists)
                        ForEach(catalog.artists.prefix(4), id: \.self) { name in
                            MusicGroupLink(name: name, albums: catalog.artistAlbums[name] ?? [], artist: true, api: api)
                                .padding(.horizontal)
                        }
                    }
                    if !catalog.genres.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            sectionLink("Жанры", to: .genres)
                            ScrollView(.horizontal) {
                                LazyHStack(spacing: 8) {
                                    ForEach(catalog.genres.prefix(12), id: \.self) { name in
                                        NavigationLink(name, value: MusicDestination.genre(name))
                                            .font(.subheadline.weight(.medium))
                                            .buttonStyle(.bordered)
                                            .buttonBorderShape(.capsule)
                                    }
                                }
                            }
                            .contentMargins(.horizontal, 16, for: .scrollContent)
                            .scrollIndicators(.hidden)
                        }
                    }
                } else {
                    ContentUnavailableView("В фонотеке пока пусто", systemImage: "opticaldisc")
                }
                sectionLink("Мои плейлисты", to: .playlists)
            }
            .padding(.bottom, 24)
        }
        .refreshable { await load() }
    }

    private func sectionLink(_ title: String, to destination: MusicDestination) -> some View {
        NavigationLink(value: destination) {
            HStack {
                Text(title).font(.title2.bold())
                Spacer()
                Image(systemName: "chevron.right").font(.callout.bold()).foregroundStyle(.secondary)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal)
    }

    private func directory(_ catalog: MusicCatalog, names: [String], artist: Bool) -> some View {
        List(names, id: \.self) { name in
            let collection = (artist ? catalog.artistAlbums : catalog.genreAlbums)[name] ?? []
            MusicGroupLink(name: name, albums: collection, artist: artist, api: api)
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .navigationTitle(artist ? "Исполнители" : "Жанры")
        .overlay {
            if names.isEmpty {
                ContentUnavailableView(artist ? "Нет исполнителей" : "Нет жанров", systemImage: "music.note.list")
            }
        }
    }
}

private struct MusicGroupLink: View {
    let name: String
    let albums: [MusicAlbum]
    let artist: Bool
    let api: PultraAPI

    var body: some View {
        NavigationLink(value: artist ? MusicDestination.artist(name) : .genre(name)) {
            HStack(spacing: 14) {
                MusicCover(url: albums.first?.coverId.map { api.posterURL(itemID: $0) }, seed: name)
                    .frame(width: 48, height: 48)
                Text(name).font(.body.weight(.semibold))
                Spacer()
                Text("\(albums.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .accessibilityLabel("Альбомы: \(albums.count)")
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct MusicFeature: View {
    let api: PultraAPI
    let album: MusicAlbum
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var audio: NativeAudioPlayer
    @EnvironmentObject private var navigation: MobileNavigation

    var body: some View {
        let sideBySide = width == .regular && !typeSize.isAccessibilitySize
        Group {
            if sideBySide {
                HStack(spacing: 32) { sleeve.frame(maxWidth: 265); copy }
                    .frame(maxWidth: 840)
            } else {
                VStack(spacing: 16) { sleeve.frame(maxWidth: 225); copy }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 18).padding(.bottom, 24)
        .frame(maxWidth: .infinity)
        .background {
            GeometryReader { geometry in
                ZStack {
                    Color(red: 0.12, green: 0.10, blue: 0.13)
                    MusicCover(url: album.coverId.map { api.posterURL(itemID: $0) }, seed: album.id)
                        .scaledToFill().blur(radius: 40).opacity(0.55)
                    LinearGradient(colors: [.black.opacity(0.2), Color(white: 0.04)], startPoint: .top, endPoint: .bottom)
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
            }
        }
        .foregroundStyle(.white)
    }

    private var sleeve: some View {
        NavigationLink(value: MusicDestination.album(album.id)) {
            MusicCover(url: album.coverId.map { api.posterURL(itemID: $0) }, seed: album.id)
                .shadow(color: .black.opacity(0.38), radius: 12, y: 6)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Открыть альбом \(album.title)")
    }

    private var copy: some View {
        VStack(spacing: 6) {
            NavigationLink(album.artist, value: MusicDestination.artist(album.artist))
                .font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.84))
            Text(album.title)
                .font(MobileTheme.display(43))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            let metadata = album.genres.prefix(2) + [album.year.map(String.init)].compactMap { $0 }
            if !metadata.isEmpty {
                Text(metadata.joined(separator: " · ")).font(.subheadline).foregroundStyle(.white.opacity(0.73))
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { actions }
                VStack(spacing: 8) { actions }
            }
            .padding(.top, 8)
        }
    }

    @ViewBuilder private var actions: some View {
        Button {
            audio.play(tracks: album.entries(for: api), at: 0, api: api)
            navigation.showPlayer()
        } label: {
            Label("Слушать", systemImage: "play.fill")
        }
        .buttonStyle(.borderedProminent)
        .disabled(album.tracks.isEmpty)
        NavigationLink(value: MusicDestination.album(album.id)) {
            Label("Треклист", systemImage: "list.bullet")
        }
        .buttonStyle(.bordered)
        .tint(.white)
    }
}
struct MusicLoadError: View {
    let message: String
    let retry: () async -> Void
    var body: some View {
        ContentUnavailableView {
            Label("Не удалось загрузить музыку", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
        } description: {
            Text(message)
        } actions: {
            Button("Повторить") { Task { await retry() } }
        }
    }
}

private struct MusicShuffleButton: View {
    let queue: [AudioQueueTrack]
    let api: PultraAPI
    @EnvironmentObject private var player: NativeAudioPlayer
    @EnvironmentObject private var navigation: MobileNavigation

    var body: some View {
        Button {
            player.play(tracks: queue.shuffled(), at: 0, api: api)
            navigation.showPlayer()
        } label: {
            Label("Слушать вперемешку", systemImage: "shuffle")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 12))
        .disabled(queue.isEmpty)
    }
}


private struct MusicAlbumGroup: View {
    let api: PultraAPI
    let name: String
    let albums: [MusicAlbum]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                MusicShuffleButton(queue: albums.flatMap { $0.entries(for: api) }, api: api)
                MusicAlbumGrid(albums: albums, api: api)
            }
            .padding()
        }
        .navigationTitle(name)
    }
}

private struct MusicAlbumGrid: View {
    let albums: [MusicAlbum]
    let api: PultraAPI

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 144, maximum: 240), spacing: 14)], alignment: .leading, spacing: 20) {
            ForEach(albums) { album in MusicAlbumCard(album: album, api: api) }
        }
    }
}

private struct MusicAlbumCard: View {
    let album: MusicAlbum
    let api: PultraAPI

    var body: some View {
        NavigationLink(value: MusicDestination.album(album.id)) {
            VStack(alignment: .leading, spacing: 5) {
                MusicCover(url: album.coverId.map { api.posterURL(itemID: $0) }, seed: album.id)
                    .padding(.bottom, 3)
                Text(album.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(album.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

struct MusicCover: View {
    let url: URL?
    let seed: String

    var body: some View {
        Rectangle().fill(Color(uiColor: .secondarySystemFill))
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        sleeveFallback
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .accessibilityHidden(true)
    }

    private var sleeveFallback: some View {
        Canvas { context, size in
            let hash = seed.utf8.reduce(UInt32(5381)) { ($0 &* 33) ^ UInt32($1) }
            let hue = Double(hash % 360) / 360
            let box = CGRect(origin: .zero, size: size)
            context.fill(Path(box), with: .color(Color(hue: hue, saturation: 0.49, brightness: 0.78)))
            let ink = Color(hue: (hue + 0.08).truncatingRemainder(dividingBy: 1), saturation: 0.8, brightness: 0.31)
            let offset = CGFloat((hash >> 10) % 100) / 100
            for i in 0..<17 {
                let t = CGFloat(i) / 16
                let ring = CGRect(x: size.width * (0.03 + t * 0.62),
                                  y: size.height * (0.08 + (1 - t) * offset * 0.4),
                                  width: size.width * (0.68 - t * 0.4), height: size.height * 0.72)
                context.stroke(Path(ellipseIn: ring), with: .color(ink), lineWidth: max(1, size.width / 150))
            }
        }
    }
}

private struct MusicSearchScreen: View {
    let catalog: MusicCatalog
    let api: PultraAPI
    @State private var text = ""

    var body: some View {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if query.isEmpty {
                    ContentUnavailableView("Поиск по фонотеке", systemImage: "magnifyingglass",
                                           description: Text("Введите название трека, альбома или имя исполнителя."))
                } else {
                    MusicSearchResults(catalog: catalog, query: query, api: api)
                }
            }
            .padding()
        }
        .navigationTitle("Поиск музыки")
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Альбом, исполнитель или трек")
    }
}
private struct MusicSearchResults: View {
    let catalog: MusicCatalog
    let query: String
    let api: PultraAPI

    var body: some View {
        let albums = catalog.reply.albums.filter { $0.title.localizedCaseInsensitiveContains(query) }
        let artists = catalog.artists.filter { $0.localizedCaseInsensitiveContains(query) }
        let tracks = catalog.allTracks.filter { $0.title.localizedCaseInsensitiveContains(query) || $0.artist.localizedCaseInsensitiveContains(query) }
        if albums.isEmpty && artists.isEmpty && tracks.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            if !artists.isEmpty {
                Text("Исполнители").font(.title2.bold())
                ForEach(artists, id: \.self) { name in
                    NavigationLink(name, value: MusicDestination.artist(name)).font(.headline)
                }
            }
            if !albums.isEmpty {
                Text("Альбомы").font(.title2.bold())
                MusicAlbumGrid(albums: albums, api: api)
            }
            if !tracks.isEmpty {
                Text("Треки").font(.title2.bold())
                ForEach(tracks.indices, id: \.self) { index in
                    MusicPlayRow(queue: tracks, index: index, api: api)
                }
            }
        }
    }
}
