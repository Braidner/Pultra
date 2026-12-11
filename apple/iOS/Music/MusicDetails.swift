import SwiftUI

struct MusicAlbumDetail: View {
    let api: PultraAPI
    let album: MusicAlbum
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        let queue = album.entries(for: api)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if width == .regular {
                    HStack(spacing: 24) {
                        cover.frame(width: 190)
                        header(queue)
                    }
                } else {
                    cover.frame(maxWidth: 230).frame(maxWidth: .infinity)
                    header(queue)
                }
                Divider()
                ForEach(Array(album.tracks.enumerated()), id: \.element.id) { index, track in
                    if album.tracks.first?.disc != album.tracks.last?.disc,
                       (index == 0 || album.tracks[index - 1].disc != track.disc) {
                        Text("Диск \(track.disc)").font(.headline)
                    }
                    MusicPlayRow(queue: queue, index: index, api: api,
                                 number: track.number > 0 ? track.number : nil, subtitle: musicSubtitle(track))
                }
            }
            .padding()
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Альбом")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var cover: some View {
        MusicCover(url: album.coverId.map { api.posterURL(itemID: $0) }, seed: album.id)
    }

    private func header(_ queue: [AudioQueueTrack]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(album.title).font(.title.bold())
            NavigationLink(album.artist, value: MusicDestination.artist(album.artist))
                .font(.title3.weight(.medium))
            let detail = ([album.year.map(String.init)].compactMap { $0 } + album.genres).joined(separator: " · ")
            if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
            MusicPlayControls(queue: queue, api: api).padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func musicSubtitle(_ track: MusicTrack) -> String {
        var parts = [track.artist]
        if let codec = track.codec { parts.append(codec.uppercased()) }
        if let bits = track.bitDepth, bits > 0 { parts.append("\(bits) бит") }
        if let rate = track.sampleRate, rate > 0 {
            let khz = (Double(rate) / 1000).formatted(.number.precision(.fractionLength(0...3)))
            parts.append(khz + " кГц")
        }
        return parts.joined(separator: " · ")
    }
}

struct MusicPlayControls: View {
    let queue: [AudioQueueTrack]
    let api: PultraAPI
    @EnvironmentObject private var audio: NativeAudioPlayer
    @EnvironmentObject private var navigation: MobileNavigation

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { buttons }
            VStack(alignment: .leading) { buttons }
        }
        .disabled(queue.isEmpty)
    }

    @ViewBuilder
    private var buttons: some View {
        Button {
            audio.play(tracks: queue, at: 0, api: api)
            navigation.showPlayer()
        } label: {
            Label("Слушать", systemImage: "play.fill")
        }
        .buttonStyle(.borderedProminent)
        Button {
            audio.play(tracks: queue.shuffled(), at: 0, api: api)
            navigation.showPlayer()
        } label: {
            Label("Вперемешку", systemImage: "shuffle")
        }
        .buttonStyle(.bordered)
    }
}

struct MusicPlayRow: View {
    let queue: [AudioQueueTrack]
    let index: Int
    let api: PultraAPI
    var number: Int? = nil
    var subtitle: String? = nil
    @EnvironmentObject private var audio: NativeAudioPlayer
    @EnvironmentObject private var navigation: MobileNavigation

    var body: some View {
        let track = queue[index]
        Button {
            audio.play(tracks: queue, at: index, api: api)
            navigation.showPlayer()
        } label: {
            MusicTrackLabel(title: track.title, subtitle: subtitle ?? track.artist,
                            number: number, duration: track.duration, active: audio.currentTrack?.id == track.id)
        }
        .buttonStyle(.plain)
    }
}

struct MusicTrackLabel: View {
    let title: String
    let subtitle: String
    var number: Int? = nil
    var duration: Double? = nil
    var active = false

    var body: some View {
        HStack(spacing: 12) {
            if active {
                Image(systemName: "waveform").foregroundStyle(Color.accentColor).frame(width: 26)
                    .accessibilityLabel("Текущий трек")
            } else if let number {
                Text("\(number)").font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(minWidth: 26)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.medium)).lineLimit(2)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            if let duration, duration.isFinite, duration > 0 {
                Text(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

@MainActor
final class MusicTasteStore: ObservableObject {
    // Pushed destinations and the playlist directory share the same asynchronously loaded lists.
    @Published var value: MusicTaste?
}

struct MusicPlaylists: View {
    let api: PultraAPI
    let catalog: MusicCatalog
    @ObservedObject var store: MusicTasteStore
    @State private var problem: String?

    var body: some View {
        Group {
            if let problem {
                MusicLoadError(message: problem) { await load() }
            } else if let taste = store.value {
                let liked = catalog.likedTracks(taste.likes)
                if taste.playlists.isEmpty && liked.isEmpty {
                    ContentUnavailableView("Нет плейлистов", systemImage: "music.note.list",
                                           description: Text("Сохранённые в Pultra плейлисты появятся здесь."))
                } else {
                    if !liked.isEmpty {
                        NavigationLink(value: MusicDestination.favorites) {
                            playlistLabel("Любимые треки", symbol: "heart.fill", count: liked.count)
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(taste.playlists) { list in
                        NavigationLink(value: MusicDestination.playlist(list.name)) {
                            playlistLabel(list.name, symbol: "music.note.list", count: list.tracks.count)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                ProgressView("Загружаем плейлисты…")
            }
        }
        .task(id: api) { if store.value == nil { await load() } }
    }

    private func playlistLabel(_ name: String, symbol: String, count: Int) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.title3).foregroundStyle(Color.accentColor)
                .frame(width: 52, height: 52)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.headline)
                Text("Треки · \(count)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }

    private func load() async {
        problem = nil
        do {
            let result: MusicTaste = try await api.get("api/music/taste")
            if !Task.isCancelled { store.value = result }
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }
}

struct MusicFavorites: View {
    let api: PultraAPI
    let tracks: [AudioQueueTrack]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                MusicPlayControls(queue: tracks, api: api)
                ForEach(tracks.indices, id: \.self) { i in MusicPlayRow(queue: tracks, index: i, api: api) }
            }
            .padding()
        }
        .navigationTitle("Любимые треки")
    }
}

struct MusicPlaylistDetail: View {
    let api: PultraAPI
    let playlist: MusicPlaylist
    let catalog: MusicCatalog

    var body: some View {
        let list = ResolvedMusicPlaylist(playlist, catalog: catalog)
        List {
            if !list.rows.isEmpty {
                Section {
                    MusicPlayControls(queue: list.queue, api: api)
                } footer: {
                    Text("В фонотеке: \(list.queue.count) из \(list.rows.count)")
                }
            }
            ForEach(list.rows) { row in
                if let index = row.queueIndex {
                    MusicPlayRow(queue: list.queue, index: index, api: api, number: row.id + 1)
                } else {
                    MusicTrackLabel(title: row.song.title, subtitle: row.song.artist + " · Нет в фонотеке", number: row.id + 1)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(list.name)
        .overlay {
            if list.rows.isEmpty { ContentUnavailableView("Плейлист пуст", systemImage: "music.note.list") }
        }
    }
}
