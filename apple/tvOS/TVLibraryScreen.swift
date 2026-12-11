import SwiftUI

struct TVSelection: Identifiable {
    let id: String
    let name: String
}

private enum LibraryFilter: String, CaseIterable {
    case all = "Все"
    case movies = "Фильмы"
    case series = "Сериалы"
}

struct TVLibraryScreen: View {
    let api: PultraAPI
    @EnvironmentObject private var session: PultraSession
    @State private var filter = LibraryFilter.all
    @State private var selection: TVSelection?
    @State private var revision = 0

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 26) {
                HStack {
                    TVBrand()
                    Spacer()
                    Button("Обновить") { revision += 1 }
                    Button("Выйти") { session.signOut() }
                }
                if let notice = session.notice { Text(notice).font(.callout) }
                HStack {
                    Text("Медиатека").font(.largeTitle.bold())
                    Spacer()
                    Picker("Каталог", selection: $filter) {
                        ForEach(LibraryFilter.allCases, id: \.self) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 680)
                }
                TVLoadedContent(revision: revision, load: { try await api.library() }) { titles in
                    let visible = titles.filter { title in
                        switch filter {
                        case .all: return true
                        case .movies: return title.type == .movie
                        case .series: return title.type == .series
                        }
                    }
                    if visible.isEmpty {
                        TVStatusMessage(title: "Здесь пока пусто", detail: "В выбранном разделе нет доступных фильмов или сериалов.")
                    } else {
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 310), spacing: 30)], spacing: 44) {
                                ForEach(visible) { title in
                                    if title.type == .series {
                                        NavigationLink(value: title) { poster(title) }
                                            .buttonStyle(.card)
                                    } else {
                                        Button {
                                            selection = TVSelection(id: title.id, name: title.name)
                                        } label: { poster(title) }
                                        .buttonStyle(.card)
                                    }
                                }
                            }
                            .padding(30)
                        }
                    }
                }
            }
            .padding(.horizontal, 64)
            .padding(.vertical, 38)
            .navigationDestination(for: LibraryTitle.self) { title in
                TVSeriesScreen(api: api, title: title)
            }
            .fullScreenCover(item: $selection) { item in TVPlayerScreen(api: api, selection: item) }
        }
    }

    private func poster(_ title: LibraryTitle) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Color(white: 0.13)
                .aspectRatio(2 / 3, contentMode: .fit)
                .overlay {
                    AsyncImage(url: api.posterURL(itemID: title.id)) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            Image(systemName: title.type == .series ? "tv" : "film")
                                .font(.largeTitle).foregroundStyle(.secondary)
                        }
                    }
                }
                .clipped()
            VStack(alignment: .leading, spacing: 5) {
                Text(title.name).font(.headline).lineLimit(1)
                HStack {
                    Text(title.type == .series ? "Сериал" : "Фильм")
                    if let year = title.year { Text(String(year)) }
                    if title.played { Image(systemName: "checkmark.circle").accessibilityLabel("Просмотрено") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct TVSeriesScreen: View {
    let api: PultraAPI
    let title: LibraryTitle
    @State private var selection: TVSelection?

    var body: some View {
        TVLoadedContent(load: { try await api.seasons(seriesID: title.id) }) { seasons in
            if seasons.allSatisfy({ $0.episodes.isEmpty }) {
                TVStatusMessage(title: "Нет доступных серий", detail: title.name)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        Text(title.name).font(.largeTitle.bold())
                        ForEach(seasons) { season in
                            Text(season.seasonNumber == 0 ? "Спецвыпуски" : "Сезон \(season.seasonNumber)")
                                .font(.title3).padding(.top, 28)
                            ForEach(season.episodes) { episode in
                                Button {
                                    selection = TVSelection(id: episode.id, name: episode.name)
                                } label: {
                                    HStack {
                                        Image(systemName: "play.fill")
                                        if let number = episode.episodeNumber {
                                            Text("\(number).").monospacedDigit()
                                        }
                                        Text(episode.name)
                                        Spacer()
                                        if episode.played {
                                            Image(systemName: "checkmark.circle")
                                                .accessibilityLabel("Просмотрено")
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(55)
                }
            }
        }
        .fullScreenCover(item: $selection) { item in TVPlayerScreen(api: api, selection: item) }
    }
}

struct TVStatusMessage: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 16) {
            Text(title).font(.title2.weight(.semibold))
            Text(detail).font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 960)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct TVLoadedContent<Value, Content: View>: View {
    var revision = 0
    let load: () async throws -> Value
    @ViewBuilder let content: (Value) -> Content
    @EnvironmentObject private var session: PultraSession
    @State private var value: Value?
    @State private var failure: String?
    @State private var retry = 0

    var body: some View {
        Group {
            if let failure {
                VStack(spacing: 24) {
                    TVStatusMessage(title: "Не удалось загрузить медиатеку", detail: failure)
                    Button("Повторить") { retry += 1 }
                }
                .frame(maxHeight: .infinity)
            } else if let value {
                content(value)
            } else {
                ProgressView("Загрузка медиатеки…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: [revision, retry]) {
            let source = session.api
            failure = nil
            do {
                let loaded = try await load()
                try Task.checkCancellation()
                value = loaded
            } catch {
                guard !Task.isCancelled else { return }
                if !session.handleExpiredSession(error, from: source) { failure = error.localizedDescription }
            }
        }
    }
}
