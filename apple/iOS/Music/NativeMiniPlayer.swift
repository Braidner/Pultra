import SwiftUI

struct NativeMiniPlayer: View {
    let openPlayer: () -> Void

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            TabAudioAccessory(openPlayer: openPlayer)
        } else {
            fallback
        }
        #else
        fallback
        #endif
    }

    private var fallback: some View {
        AudioAccessoryRow(compact: false, openPlayer: openPlayer)
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            .background(.regularMaterial)
            .overlay(alignment: .top) { Divider() }
    }
}

#if compiler(>=6.2)
@available(iOS 26, *)
private struct TabAudioAccessory: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let openPlayer: () -> Void

    var body: some View {
        AudioAccessoryRow(compact: placement == .inline, openPlayer: openPlayer)
            .padding(.leading, placement == .inline ? 4 : 8)
            .padding(.trailing, 6)
    }
}
#endif

private struct AudioAccessoryRow: View {
    @EnvironmentObject private var audio: NativeAudioPlayer
    let compact: Bool
    let openPlayer: () -> Void

    var body: some View {
        if let track = audio.currentTrack {
            HStack(spacing: compact ? 2 : 5) {
                Button(action: openPlayer) {
                    HStack(spacing: 10) {
                        PlayerArtwork(image: audio.artwork, corner: 6)
                            .frame(width: compact ? 30 : 40, height: compact ? 30 : 40)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(track.title).font(.subheadline.weight(.semibold))
                            if !compact {
                                Text(audio.problem == nil ? track.artist : "Ошибка воспроизведения")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Открыть плеер, \(track.title), \(track.artist)")
                AudioControl(label: audio.isPlaying ? "Пауза" : "Воспроизвести",
                             symbol: audio.isPlaying ? "pause.fill" : "play.fill", action: audio.toggle)
                if !compact {
                    AudioControl(label: "Следующий трек", symbol: "forward.fill", action: audio.next)
                        .disabled(!audio.hasNext)
                }
            }
        }
    }
}

private struct AudioControl: View {
    let label: String
    let symbol: String
    var size = 18.0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct PlayerArtwork: View {
    let image: UIImage?
    var corner: CGFloat = 12

    var body: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: corner).fill(.secondary.opacity(0.14))
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    Image(systemName: "music.note").font(.title2).foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: corner))
        }
        .accessibilityHidden(true)
    }
}

struct NativeNowPlayingView: View {
    @EnvironmentObject private var audio: NativeAudioPlayer
    @State private var scrubPosition: Double?

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                if let track = audio.currentTrack {
                    let wide = geometry.size.width >= 700
                    let layout = wide ? AnyLayout(HStackLayout(alignment: .center, spacing: 40)) :
                        AnyLayout(VStackLayout(alignment: .center, spacing: 30))
                    layout {
                        PlayerArtwork(image: audio.artwork)
                            .aspectRatio(1, contentMode: .fit)
                            .frame(maxWidth: wide ? geometry.size.width * 0.4 : 400)
                            .shadow(color: .black.opacity(0.27), radius: 17, y: 6)
                        controls(track)
                            .frame(maxWidth: 490, alignment: .leading)
                    }
                    .frame(maxWidth: 1060)
                    .padding(wide ? 32 : 22)
                    .frame(minHeight: geometry.size.height, alignment: .center)
                    .frame(maxWidth: .infinity)
                } else {
                    ContentUnavailableView("Очередь пуста", systemImage: "music.note.list")
                }
            }
        }
        .background {
            if let image = audio.artwork {
                GeometryReader { geo in
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height).clipped()
                        .blur(radius: 60)
                        .opacity(0.17)
                }
                .ignoresSafeArea()
                .accessibilityHidden(true)
            }
        }
        .onChange(of: audio.index) { scrubPosition = nil }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink { AudioQueueScreen() } label: { Label("Очередь", systemImage: "list.bullet") }
                    .disabled(audio.queue.isEmpty)
            }
        }
        .navigationTitle("Плеер")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func controls(_ track: AudioQueueTrack) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 5) {
                Text(track.title).font(.largeTitle.bold())
                Text(track.artist).font(.title3.weight(.medium))
                if !track.album.isEmpty { Text(track.album).font(.subheadline).foregroundStyle(.secondary) }
            }
            VStack(spacing: 2) {
                Slider(value: Binding(get: { min(scrubPosition ?? audio.elapsed, max(1, audio.duration)) },
                                      set: { scrubPosition = $0 }), in: 0...max(1, audio.duration)) { editing in
                    if !editing, let value = scrubPosition {
                        audio.seek(to: value)
                        scrubPosition = nil
                    }
                }
                .disabled(audio.duration <= 0)
                .accessibilityLabel("Позиция воспроизведения")
                .accessibilityValue(timeText(scrubPosition ?? audio.elapsed))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: audio.seek(to: audio.elapsed + 10)
                    case .decrement: audio.seek(to: audio.elapsed - 10)
                    @unknown default: break
                    }
                }
                HStack {
                    Text(timeText(scrubPosition ?? audio.elapsed))
                    Spacer()
                    Text("−" + timeText(audio.duration - (scrubPosition ?? audio.elapsed)))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            HStack(spacing: 26) {
                AudioControl(label: "Предыдущий трек", symbol: "backward.fill", size: 24, action: audio.previous)
                AudioControl(label: audio.isPlaying ? "Пауза" : "Воспроизвести",
                             symbol: audio.isPlaying ? "pause.circle.fill" : "play.circle.fill",
                             size: 64, action: audio.toggle)
                AudioControl(label: "Следующий трек", symbol: "forward.fill", size: 24, action: audio.next)
                    .disabled(!audio.hasNext)
            }
            .frame(maxWidth: .infinity)
            if let problem = audio.problem {
                VStack(alignment: .leading, spacing: 8) {
                    Text(problem).font(.subheadline)
                    Button("Повторить", action: audio.toggle)
                }
            } else if audio.isLoading {
                ProgressView("Загрузка аудио").frame(maxWidth: .infinity)
            }
        }
    }
}

private struct AudioQueueScreen: View {
    @EnvironmentObject private var audio: NativeAudioPlayer

    var body: some View {
        List(audio.queue.indices, id: \.self) { index in
            let queued = audio.queue[index]
            Button { audio.select(index) } label: {
                HStack(spacing: 12) {
                    if index == audio.index {
                        Image(systemName: "speaker.wave.2.fill").foregroundStyle(.tint).frame(width: 30)
                    } else {
                        Text("\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 30)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(queued.title).font(.body.weight(.medium))
                        Text(queued.artist).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(timeText(queued.duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .frame(minHeight: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(index == audio.index ? .isSelected : [])
        }
        .navigationTitle("Очередь")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private func timeText(_ seconds: Double) -> String {
    let safeSeconds = seconds.isFinite && seconds < Double(Int.max) ? Int(max(0, seconds)) : 0
    let hours = safeSeconds / 3600
    let minutes = safeSeconds / 60 % 60
    let remainder = safeSeconds % 60
    return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, remainder) :
        String(format: "%d:%02d", minutes, remainder)
}
