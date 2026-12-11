import AVFoundation
import SwiftUI

private final class VideoLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var videoLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

private struct VideoLayer: UIViewRepresentable {
    let player: AVPlayer
    let fill: Bool

    func makeUIView(context: Context) -> VideoLayerView { VideoLayerView() }

    func updateUIView(_ view: VideoLayerView, context: Context) {
        view.videoLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        if view.videoLayer.player !== player { view.videoLayer.player = player }
    }

    static func dismantleUIView(_ view: VideoLayerView, coordinator: ()) {
        view.videoLayer.player = nil
    }
}

struct PultraVideoSurface: View {
    @ObservedObject var controller: NativeVideoController
    let title: String
    let kindLabel: String?
    let facts: [String]
    let genres: [String]
    let posterURL: URL?
    let backdropURL: URL?
    let sectionTitle: String?
    let fullscreen: Bool
    let previous: (() -> Void)?
    let next: (() -> Void)?
    let togglePlayback: () -> Void
    let seek: (Double) -> Void
    let toggleFullscreen: () -> Void
    let stop: () -> Void
    let retry: () -> Void

    @AppStorage("pultra.videoFill") private var fill = true
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var controlsVisible = true
    @State private var activity = 0
    @State private var status: AVPlayer.TimeControlStatus = .paused
    @State private var muted = false
    @State private var scrubPosition: Double?
    @State private var scrubbing = false
    @State private var seekFeedback: String?
    @State private var seekCount = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoLayer(player: controller.player, fill: fill)
                .ignoresSafeArea(edges: fullscreen ? .all : [])
                .allowsHitTesting(false).accessibilityHidden(true)
            if controller.failure != nil || controller.playback == nil {
                waiting
            } else {
                Button {
                    if controlsVisible && !voiceOver && status == .playing {
                        controlsVisible = false
                    } else { reveal() }
                } label: {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(controlsVisible ? "Скрыть управление" : "Показать управление")
                .accessibilityIdentifier("video.surface")

                if status == .waitingToPlayAtSpecifiedRate {
                    ProgressView().tint(.white).padding(14)
                        .background(.black.opacity(0.55), in: Circle())
                        .accessibilityLabel("Загрузка видео").allowsHitTesting(false)
                }
                if controlsVisible {
                    controls
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 10)))
                }
                if let seekFeedback {
                    Text(seekFeedback).font(.callout.monospacedDigit().bold())
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(.black.opacity(0.75), in: Capsule())
                        .overlay { Capsule().strokeBorder(.white.opacity(0.18)) }
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .tint(MobileTheme.accent)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: controlsVisible)
        .onReceive(controller.player.publisher(for: \.timeControlStatus).removeDuplicates()) { value in
            guard value != status else { return }
            status = value
            reveal()
        }
        .onReceive(controller.player.publisher(for: \.isMuted).removeDuplicates()) { muted = $0 }
        .onChange(of: voiceOver) { _, _ in reveal() }
        .onChange(of: title) { _, _ in
            scrubbing = false
            scrubPosition = nil
            reveal()
        }
        .task(id: activity) {
            guard status == .playing, !scrubbing, !voiceOver else { return }
            try? await Task.sleep(for: .milliseconds(2800))
            if !Task.isCancelled { controlsVisible = false }
        }
        .task(id: seekCount) {
            guard seekFeedback != nil else { return }
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { seekFeedback = nil }
        }
        .accessibilityAction(.escape) { if fullscreen { toggleFullscreen() } else { stop() } }
    }

    private var waiting: some View {
        ZStack {
            if let url = backdropURL ?? posterURL {
                GeometryReader { geometry in
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                    } placeholder: { Color.clear }
                }
                .opacity(0.42).accessibilityHidden(true)
            }
            LinearGradient(colors: [.black.opacity(0.12), .black.opacity(0.78)], startPoint: .top, endPoint: .bottom)
            VStack(spacing: 10) {
                if let failure = controller.failure {
                    Text("Видео недоступно").font(MobileTheme.display(23, relativeTo: .title3))
                    Text(failure).font(.footnote).multilineTextAlignment(.center)
                    HStack(spacing: 16) {
                        Button("Повторить", action: retry).fontWeight(.bold)
                        Button("Закрыть", action: stop)
                    }.buttonStyle(.bordered)
                } else {
                    ProgressView().tint(.white)
                    Text("Открываем видео…").font(.callout.weight(.medium))
                    Button("Отменить", action: stop).font(.footnote).frame(minHeight: 44)
                }
            }.padding()
        }
    }

    private var controls: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let wide = size.width >= 760
            let margin: CGFloat = wide ? 52 : 20
            let railMargin: CGFloat = wide ? margin : 8
            let railWidth = size.width - 2 * railMargin
            ZStack(alignment: .bottom) {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.08), location: 0.36),
                    .init(color: .black.opacity(0.78), location: 1)
                ], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: fullscreen ? .all : [])
                .allowsHitTesting(false).accessibilityHidden(true)

                VStack(alignment: .leading, spacing: size.height >= 340 ? 16 : 7) {
                    identity(size: size, wide: wide)
                        .padding(.horizontal, margin).allowsHitTesting(false)
                    rail(width: railWidth)
                        .padding(.horizontal, railMargin)
                }
                .padding(.bottom, wide ? 16 : 7)
            }
        }
    }

    private func identity(size: CGSize, wide: Bool) -> some View {
        let roomy = size.height >= 265
        let largeTitle: CGFloat = wide && size.height >= 425 ? 68 : (roomy ? 46 : 25)
        let subtitle = sectionTitle.flatMap { title.localizedCaseInsensitiveContains($0) ? nil : $0 }
        return HStack(alignment: .bottom, spacing: 20) {
            VStack(alignment: .leading, spacing: roomy ? 7 : 3) {
                HStack(spacing: 7) {
                    Canvas { context, size in
                        for inset in [1.0, 3.75, 6.4] {
                            let rect = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
                            context.stroke(Path(ellipseIn: rect), with: .color(MobileTheme.accent), lineWidth: 1.25)
                        }
                    }.frame(width: 17, height: 17).accessibilityHidden(true)
                    let state = status == .paused ? "ПАУЗА" : (status == .playing ? "ВОСПРОИЗВОДИТСЯ" : "ЗАГРУЗКА")
                    Text([kindLabel?.uppercased(), state].compactMap { $0 }.joined(separator: "  ·  "))
                        .font(.caption2.monospaced().weight(.semibold)).tracking(1.6)
                }.foregroundStyle(.white.opacity(0.84))
                if let subtitle, roomy {
                    Text(subtitle).font(.caption.weight(.semibold)).lineLimit(1).foregroundStyle(.white.opacity(0.82))
                }
                Text(title)
                    .font(MobileTheme.display(largeTitle, relativeTo: .title)).tracking(-0.9)
                    .lineLimit(roomy ? 2 : 1).minimumScaleFactor(0.7)
                    .shadow(color: .black.opacity(0.34), radius: 4, y: 1)
                if !facts.isEmpty && size.height >= 220 {
                    Text(facts.joined(separator: "   ·   "))
                        .font(.caption.monospaced().weight(.medium))
                        .lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(.white.opacity(0.76))
                }
                if !genres.isEmpty && roomy {
                    MobileDetailGenreChips(genres: Array(genres.prefix(wide ? 4 : 2)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if wide && roomy, let posterURL {
                AsyncImage(url: posterURL) { image in
                    image.resizable().scaledToFill()
                        .frame(width: size.height >= 450 ? 115 : 70, height: size.height >= 450 ? 172 : 105)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.17)) }
                        .shadow(color: .black.opacity(0.5), radius: 14, y: 6)
                } placeholder: { Color.clear.frame(width: 0, height: 0) }
                .accessibilityHidden(true)
            }
        }
    }

    private var buttonCount: Int { 7 + (previous == nil ? 0 : 1) + (next == nil ? 0 : 1) }

    private func rail(width: CGFloat) -> some View {
        let inner = width - 14
        let showEpisodeButtons = inner >= CGFloat(buttonCount) * 44
        let singleRow = inner >= CGFloat(buttonCount) * 44 + 235
        return VStack(spacing: 0) {
            if !singleRow { timeline.padding(.horizontal, 8) }
            HStack(spacing: 0) {
                if showEpisodeButtons, let previous {
                    control("backward.end.fill", "Предыдущая серия", "previous", previous)
                }
                control(status == .paused ? "play.fill" : "pause.fill",
                        status == .paused ? "Воспроизвести" : "Пауза", "playPause", togglePlayback)
                if showEpisodeButtons, let next { control("forward.end.fill", "Следующая серия", "next", next) }
                control("gobackward.15", "Назад на 15 секунд", "seekBack") { seekBy(-15) }
                control("goforward.15", "Вперёд на 15 секунд", "seekForward") { seekBy(15) }
                if singleRow { timeline.padding(.horizontal, 12) } else { Spacer(minLength: 0) }
                options(showAll: showEpisodeButtons, showMute: inner >= 7 * 44)
                control(fullscreen ? "arrow.down.forward.and.arrow.up.backward" : "arrow.up.left.and.arrow.down.right",
                        fullscreen ? "Свернуть плеер" : "Во весь экран", "fullscreen", toggleFullscreen)
                control("xmark", "Остановить видео", "stop", stop)
            }
        }
        .padding(.horizontal, 7).padding(.vertical, singleRow ? 4 : 2)
        .modifier(VideoControlsBackground())
    }

    private var timeline: some View {
        TimelineView(.periodic(from: .now, by: 0.4)) { _ in
            let current = controller.player.currentTime().seconds
            let item = controller.player.currentItem
            let length = item?.duration.seconds ?? 0
            let duration = length.isFinite ? max(length, 0) : 0
            let elapsed = scrubPosition ?? (current.isFinite ? max(current, 0) : 0)
            let bufferEnd = item?.loadedTimeRanges.map { CMTimeRangeGetEnd($0.timeRangeValue).seconds }
                .filter(\.isFinite).max() ?? 0
            HStack(spacing: 9) {
                Text(Self.clock(elapsed) + " / " + (duration > 0 ? Self.clock(duration) : "–:––"))
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white.opacity(0.77)).fixedSize().accessibilityHidden(true)
                GeometryReader { track in
                    let width = track.size.width
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.21))
                        Capsule().fill(.white.opacity(0.33)).frame(width: width * fraction(bufferEnd, of: duration))
                        Capsule().fill(MobileTheme.accent).frame(width: width * fraction(elapsed, of: duration))
                        if scrubbing {
                            Circle().fill(.white).frame(width: 9, height: 9)
                                .offset(x: max(0, width - 9) * fraction(elapsed, of: duration))
                        }
                    }
                    .frame(height: 4)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { touch in
                        guard duration > 0, width > 0 else { return }
                        if !scrubbing { scrubbing = true; reveal() }
                        scrubPosition = duration * fraction(touch.location.x, of: width)
                    }.onEnded { touch in
                        if duration > 0, width > 0 { seek(duration * fraction(touch.location.x, of: width)) }
                        scrubbing = false
                        scrubPosition = nil
                        reveal()
                    })
                }
                .frame(height: 44)
                .accessibilityRepresentation {
                    Slider(value: Binding(get: { min(elapsed, max(duration, 1)) }, set: { value in
                        seek(value)
                        reveal()
                    }), in: 0...max(duration, 1), step: 1)
                    .disabled(duration <= 0)
                    .accessibilityLabel("Позиция воспроизведения")
                    .accessibilityValue(Self.clock(elapsed) + " из " + Self.clock(duration))
                    .accessibilityAdjustableAction { direction in
                        seek(elapsed + (direction == .increment ? 15 : -15))
                        reveal()
                    }
                }
                .accessibilityIdentifier("video.timeline")
            }
        }
    }

    private func fraction(_ value: Double, of total: Double) -> Double {
        total > 0 ? min(1, max(0, value / total)) : 0
    }

    @ViewBuilder private func options(showAll: Bool, showMute: Bool) -> some View {
        if showMute {
            control(muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    muted ? "Включить звук" : "Выключить звук", "mute") { controller.player.isMuted.toggle() }
        }
        if showAll {
            control("aspectratio", fill ? "Оригинальные пропорции" : "Заполнить экран", "fit") { fill.toggle() }
        } else {
            Menu {
                if !showMute {
                    Button(muted ? "Включить звук" : "Выключить звук", systemImage: "speaker.wave.2") {
                        controller.player.isMuted.toggle()
                    }
                }
                Button { fill.toggle(); reveal() } label: {
                    Label(fill ? "Оригинальные пропорции" : "Заполнить экран", systemImage: "aspectratio")
                }
                if let previous { Button("Предыдущая серия", systemImage: "backward.end.fill", action: previous) }
                if let next { Button("Следующая серия", systemImage: "forward.end.fill", action: next) }
            } label: { icon("ellipsis") }
            .accessibilityLabel("Параметры плеера").accessibilityIdentifier("video.more")
        }
    }

    private func control(_ symbol: String, _ title: String, _ id: String, _ action: @escaping () -> Void) -> some View {
        Button {
            reveal()
            action()
        } label: { icon(symbol) }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("video." + id)
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 35, height: 35)
            .background(.white.opacity(0.1), in: Circle())
            .overlay { Circle().strokeBorder(.white.opacity(0.15), lineWidth: 1) }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }

    private func reveal() {
        controlsVisible = true
        activity += 1
    }

    private func seekBy(_ delta: Double) {
        let time = controller.player.currentTime().seconds
        if time.isFinite {
            seek(time + delta)
            seekFeedback = delta > 0 ? "+15 с" : "−15 с"
            seekCount += 1
        }
    }

    private static func clock(_ seconds: Double) -> String {
        let value = Int(seconds)
        if value >= 3600 {
            return String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
        }
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}

private struct VideoControlsBackground: ViewModifier {
    private let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

    func body(content: Content) -> some View {
        panel(content)
            .overlay { shape.strokeBorder(.white.opacity(0.13)) }
            .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
    }

    @ViewBuilder private func panel(_ content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            content.glassEffect(.regular.tint(.black.opacity(0.48)), in: shape)
        } else {
            content.background(.black.opacity(0.4), in: shape).background(.ultraThinMaterial, in: shape)
        }
        #else
        content.background(.black.opacity(0.4), in: shape).background(.ultraThinMaterial, in: shape)
        #endif
    }
}
