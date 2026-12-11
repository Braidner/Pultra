import SwiftUI

enum OfflineRoute: Hashable {
    case downloads
    case play(OfflineVideo)
}

struct OfflineLibraryLink: View {
    @EnvironmentObject private var downloads: MobileOfflineStore

    var body: some View {
        NavigationLink(value: OfflineRoute.downloads) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle").font(.headline).foregroundStyle(MobileTheme.accent)
                Text("Загрузки").font(.subheadline.weight(.semibold))
                Spacer(minLength: 6)
                if !downloads.entries.isEmpty {
                    Text(downloads.entries.count.formatted())
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .frame(minHeight: 44).padding(.horizontal, 14)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("offline.library")
    }
}

struct OfflineDownloadButton: View {
    enum Style { case label, icon, hero }
    let video: OfflineVideo
    var style: Style = .label
    @EnvironmentObject private var downloads: MobileOfflineStore

    var body: some View {
        let entry = downloads.entry(for: video.id)
        Group {
            switch entry?.phase {
            case nil:
                Button { downloads.start(video) } label: {
                    buttonLabel(video.seriesTitle != nil && style == .label ? "Скачать серию" : "Скачать", icon: "arrow.down.to.line")
                }
                .accessibilityLabel("Скачать на устройство: " + video.title)
                .accessibilityIdentifier("offline.start." + video.id)
            case .downloading:
                NavigationLink(value: OfflineRoute.downloads) {
                    let percent = entry?.fraction.formatted(.percent) ?? ""
                    buttonLabel(percent, icon: "arrow.down.circle")
                }
                .accessibilityLabel("Открыть текущие загрузки")
                .accessibilityValue(entry?.fraction.formatted(.percent) ?? "")
                .accessibilityIdentifier("offline.downloading." + video.id)
            case .ready:
                NavigationLink(value: OfflineRoute.downloads) {
                    buttonLabel("Скачано", icon: "checkmark.circle")
                }
                .accessibilityLabel("Скачано. Открыть загрузки")
                .accessibilityIdentifier("offline.ready." + video.id)
            case .failed:
                Button { downloads.start(video) } label: {
                    buttonLabel("Повторить", icon: "arrow.clockwise")
                }
                .accessibilityLabel("Повторить загрузку: " + video.title)
                .accessibilityIdentifier("offline.retry." + video.id)
            }
        }.buttonStyle(.plain)
    }

    @ViewBuilder private func buttonLabel(_ title: String, icon: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        let label = HStack(spacing: 7) {
            Image(systemName: icon)
            if style != .icon { Text(title) }
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, style == .icon ? 0 : 10)
        .padding(.vertical, 6)
        .frame(minWidth: style == .icon ? 44 : nil, maxWidth: style == .hero ? .infinity : nil, minHeight: 46)
        .contentShape(shape)

        if style == .hero {
            #if compiler(>=6.2)
            if #available(iOS 26, *) {
                label.glassEffect(.regular.tint(.black.opacity(0.32)).interactive(), in: shape)
            } else {
                label.background(.thinMaterial, in: shape)
                    .overlay { shape.strokeBorder(.white.opacity(0.2)) }
            }
            #else
            label.background(.thinMaterial, in: shape)
                .overlay { shape.strokeBorder(.white.opacity(0.2)) }
            #endif
        } else {
            label.overlay { shape.strokeBorder(.white.opacity(0.26)) }
        }
    }

}

struct MobileDownloadsView: View {
    @EnvironmentObject private var downloads: MobileOfflineStore
    @State private var pendingRemoval: OfflineVideo?

    var body: some View {
        List {
            if !downloads.entries.isEmpty {
                rows(label: "Скачиваются", entries: downloads.entries.filter { $0.phase == .downloading })
                rows(label: "На устройстве", entries: downloads.entries.filter { $0.phase == .ready })
                rows(label: "Не удалось скачать", entries: downloads.entries.filter { $0.phase == .failed })
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(MobileTheme.canvas)
        .overlay {
            if downloads.entries.isEmpty {
                ContentUnavailableView("Загрузок пока нет", systemImage: "arrow.down.circle",
                    description: Text("Нажмите «Скачать» в карточке фильма или у нужной серии. Скачанное можно смотреть без сети."))
            }
        }
        .navigationTitle("Загрузки").navigationBarTitleDisplayMode(.inline)
        .alert("Удалить загрузку?", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { video in
            Button("Удалить", role: .destructive) { downloads.remove(id: video.id) }
            Button("Отмена", role: .cancel) {}
        } message: { video in
            Text("«\(video.title)» будет удалено с этого устройства.")
        }
    }

    @ViewBuilder private func rows(label: String, entries: [OfflineEntry]) -> some View {
        if !entries.isEmpty {
            Section(label) {
                ForEach(entries) { entry in
                    row(entry).listRowBackground(Color.white.opacity(0.045))
                }
            }
        }
    }

    private func row(_ entry: OfflineEntry) -> some View {
        HStack(spacing: 8) {
            if entry.phase == .ready {
                NavigationLink(value: OfflineRoute.play(entry.video)) {
                    HStack(spacing: 12) {
                        Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(MobileTheme.accent)
                        details(entry)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("offline.play." + entry.video.id)
            } else {
                details(entry).frame(maxWidth: .infinity, alignment: .leading)
            }
            switch entry.phase {
            case .downloading:
                iconButton("Отменить загрузку", icon: "xmark.circle", id: "offline.cancel." + entry.video.id) {
                    downloads.cancel(id: entry.video.id)
                }
            case .failed:
                iconButton("Повторить", icon: "arrow.clockwise", id: "offline.retry." + entry.video.id) {
                    downloads.start(entry.video)
                }
                removeButton(entry.video)
            case .ready:
                removeButton(entry.video)
            }
        }.padding(.vertical, 4)
    }

    private func details(_ entry: OfflineEntry) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let series = entry.video.seriesTitle {
                Text(series).font(.caption).foregroundStyle(.secondary)
            }
            Text(entry.video.title).font(.headline).multilineTextAlignment(.leading)
            if entry.phase == .downloading {
                HStack(spacing: 8) {
                    ProgressView(value: entry.fraction)
                    Text(entry.fraction, format: .percent)
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            } else if entry.phase == .failed, let message = entry.message {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
        }.accessibilityElement(children: .combine)
    }

    private func removeButton(_ video: OfflineVideo) -> some View {
        iconButton("Удалить с устройства", icon: "trash", id: "offline.remove." + video.id) {
            pendingRemoval = video
        }
    }

    private func iconButton(_ label: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.borderless).accessibilityLabel(label).accessibilityIdentifier(id)
    }
}
