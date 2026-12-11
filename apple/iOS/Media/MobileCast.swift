import SwiftUI

struct MediaCastMember: Decodable, Hashable, Identifiable {
    let id: Int
    let name: String
    let character: String?
    let profile: String?
}

private struct MediaPerson: Decodable {
    let id: Int
    let name: String
    let profile: String?
    let biography: String?
    let birthday: String?
    let deathday: String?
    let placeOfBirth: String?
    let filmography: [Credit]

    struct Credit: Decodable, Identifiable {
        let title: DiscoveryTitle
        let character: String?
        var id: String { title.id }
        private enum Keys: CodingKey { case character }

        init(from decoder: Decoder) throws {
            title = try DiscoveryTitle(from: decoder)
            character = try decoder.container(keyedBy: Keys.self).decodeIfPresent(String.self, forKey: .character)
        }
    }
}

private extension PultraAPI {
    func cast(for source: MediaTitleProvider) async throws -> [MediaCastMember] {
        struct Reply: Decodable { let configured: Bool; let cast: [MediaCastMember] }
        let path = "api/media/cast/\(source.kind.rawValue)/\(source.id)"
        let reply: Reply = try await get(path, query: [.init(name: "idType", value: source.idType)])
        return reply.configured ? reply.cast : []
    }

    func person(_ id: Int) async throws -> MediaPerson {
        guard id > 0 else { throw PultraAPIError.invalidID }
        let person: MediaPerson = try await get("api/media/person/\(id)")
        guard person.id == id else { throw PultraAPIError.malformedResponse }
        return person
    }
}

struct MobileCastShelf: View {
    let api: PultraAPI
    let source: MediaTitleProvider?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @ScaledMetric(relativeTo: .body) private var portraitWidth: CGFloat = 103
    @State private var loaded: MediaTitleProvider?
    @State private var members: [MediaCastMember] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if source == loaded && !members.isEmpty {
                let inset: CGFloat = sizeClass == .regular ? 52 : 20
                VStack(alignment: .leading, spacing: 12) {
                    MediaDetailHeading("В ролях")
                        .padding(.horizontal, inset).accessibilityIdentifier("media.cast")
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(members) { member in
                                NavigationLink(value: member) {
                                    VStack(alignment: .leading, spacing: 5) {
                                        DiscoveryArtwork(api: api, image: member.profile, symbol: "person.fill", ratio: 4 / 5)
                                            .clipShape(RoundedRectangle(cornerRadius: 10))
                                        Text(member.name).font(.subheadline.weight(.semibold))
                                            .fixedSize(horizontal: false, vertical: true)
                                        if let role = member.character, !role.isEmpty {
                                            Text(role).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                        }
                                    }
                                    .frame(width: portraitWidth, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel([member.name, member.character].compactMap { $0 }.joined(separator: ", "))
                                .accessibilityIdentifier("cast.person.\(member.id)")
                            }
                        }.scrollTargetLayout()
                    }
                    .scrollIndicators(.hidden)
                    .scrollTargetBehavior(.viewAligned)
                    .contentMargins(.horizontal, inset, for: .scrollContent)
                }
            }
        }
        .task(id: source) {
            guard let source, loaded != source else { return }
            guard let members = try? await api.cast(for: source), !Task.isCancelled else { return }
            self.members = members
            loaded = source
        }
    }
}

struct MobilePersonScreen: View {
    let api: PultraAPI
    let member: MediaCastMember
    @State private var person: MediaPerson?
    @State private var failure: String?
    @State private var expanded = false
    @State private var retry = 0
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var posterWidth: CGFloat = 120
    private var inset: CGFloat { sizeClass == .regular ? 52 : 20 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header
                if let person {
                    if let bio = person.biography, !bio.isEmpty { biography(bio) }
                    if !person.filmography.isEmpty { films(person.filmography) }
                } else if let failure {
                    DiscoveryRetry(message: failure) { retry += 1 }
                } else {
                    ProgressView("Загружаем информацию…").frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, inset).padding(.vertical, 20)
        }
        .background(MobileTheme.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: [member.id, retry]) {
            guard person?.id != member.id else { return }
            person = nil
            expanded = false
            failure = nil
            do {
                let value = try await api.person(member.id)
                try Task.checkCancellation()
                person = value
            } catch {
                guard !Task.isCancelled else { return }
                switch (error as? PultraAPIError)?.statusCode {
                case 404: failure = "Профиль недоступен."
                case 503: failure = "Источник сведений об актёрах сейчас недоступен."
                default: failure = "Не удалось загрузить профиль. Проверьте подключение и повторите."
                }
            }
        }
    }

    private var header: some View {
        let wide = sizeClass == .regular
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
            : AnyLayout(HStackLayout(alignment: .bottom, spacing: wide ? 27 : 16))
        return layout {
            DiscoveryArtwork(api: api, image: person?.profile ?? member.profile, symbol: "person.fill", ratio: 2 / 3)
                .frame(width: wide ? 154 : 96)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.1)) }
            VStack(alignment: .leading, spacing: 10) {
                Text(person?.name ?? member.name)
                    .font(MobileTheme.display(wide ? 52 : 36, relativeTo: .title))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("person.name")
                if let person {
                    if let date = displayDate(person.birthday) { fact("Дата рождения", date) }
                    if let place = person.placeOfBirth, !place.isEmpty { fact("Место рождения", place) }
                    if let date = displayDate(person.deathday) { fact("Дата смерти", date) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func fact(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline)
        }.accessibilityElement(children: .combine)
    }

    private func biography(_ bio: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            MediaDetailHeading("Биография")
            let collapsible = bio.count > 450
            Text(bio).font(.body).foregroundStyle(.white.opacity(0.86)).lineSpacing(5)
                .lineLimit(collapsible && !expanded ? 6 : nil)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled).accessibilityIdentifier("person.biography")
            if collapsible {
                Button(expanded ? "Свернуть" : "Читать полностью") { expanded.toggle() }
                    .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
            }
        }
        .frame(maxWidth: 780, alignment: .leading)
    }

    private func films(_ credits: [MediaPerson.Credit]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: posterWidth), spacing: 12, alignment: .topLeading)],
                  alignment: .leading, spacing: 20) {
            Section {
                ForEach(credits) { credit in
                    DiscoveryPosterLink(api: api, item: credit.title, character: credit.character)
                }
            } header: { MediaDetailHeading("Фильмография").frame(maxWidth: .infinity, alignment: .leading) }
        }
    }

    private func displayDate(_ value: String?) -> String? {
        guard let value,
              let day = try? Date(value, strategy: .iso8601.year().month().day().dateSeparator(.dash)) else { return nil }
        let format = Date.FormatStyle(date: .long, time: .omitted, locale: Locale(identifier: "ru_RU"),
                                      timeZone: TimeZone(secondsFromGMT: 0)!)
        return day.formatted(format)
    }
}
