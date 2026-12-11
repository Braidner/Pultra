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
    let fullscreen: Bool
    let previous: (() -> Void)?
    let next: (() -> Void)?
    let togglePlayback: () -> Void
    let seek: (Double) -> Void
    let toggleFullscreen: () -> Void
    let stop: () -> Void
    let retry: () -> Void

    @AppStorage("pultra.videoFill") private var fill = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var controlsVisible = true
    @State private var activity = 0
    @State private var status: AVPlayer.TimeControlStatus = .paused
    @State private var muted = false
    @State private var scrubPosition: Double?
    @State private var scrubbing = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoLayer(player: controller.player, fill: fill)
                .ignoresSafeArea(edges: fullscreen ? .all : [])
                .allowsHitTesting(false).accessibilityHidden(true)
            if let failure = controller.failure {
                VStack(spacing: 8) {
                    Text("Видео недоступно").font(.headline)
                    Text(failure).font(.footnote).multilineTextAlignment(.center)
                    HStack {
                        Button("Повторить", action: retry)
                        Button("Закрыть", action: stop)
                    }.buttonStyle(.bordered)
                }.padding()
            } else if controller.playback == nil {
                VStack(spacing: 12) {
                    ProgressView("Открываем видео…")
                    Button("Отменить", action: stop).font(.footnote)
                }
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
                    ProgressView().accessibilityLabel("Загрузка видео").allowsHitTesting(false)
                }
                if controlsVisible {
                    controls
                        .transition(.opacity)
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
        .accessibilityAction(.escape) { if fullscreen { toggleFullscreen() } else { stop() } }
    }

    private var controls: some View {
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(MobileTheme.display(fullscreen ? 28 : 21, relativeTo: .headline))
                    .lineLimit(1).shadow(color: .black, radius: 3).padding(.horizontal, 14).padding(.top, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .allowsHitTesting(false)
                Spacer(minLength: 0)
                VStack(spacing: 0) {
                    timeline
                    buttons(width: geometry.size.width)
                }
                .padding(.horizontal, 6).padding(.bottom, 3)
                .modifier(VideoControlsBackground())
                .padding(.horizontal, fullscreen ? 16 : 6).padding(.bottom, fullscreen ? 10 : 5)
            }
        }
    }

    private var timeline: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let current = controller.player.currentTime().seconds
            let length = controller.player.currentItem?.duration.seconds ?? 0
            let duration = length.isFinite ? max(length, 0) : 0
            let elapsed = scrubPosition ?? (current.isFinite ? max(current, 0) : 0)
            HStack(spacing: 10) {
                Text(Self.clock(elapsed) + " / " + (duration > 0 ? Self.clock(duration) : "–:––"))
                    .font(.caption2.monospacedDigit().weight(.semibold)).foregroundStyle(.white.opacity(0.84))
                    .fixedSize().accessibilityHidden(true)
                Slider(value: Binding(get: { min(elapsed, max(duration, 1)) }, set: { scrubPosition = $0 }),
                       in: 0...max(duration, 1), onEditingChanged: { editing in
                    scrubbing = editing
                    if !editing, let seconds = scrubPosition {
                        seek(seconds)
                        scrubPosition = nil
                    }
                    reveal()
                })
                .disabled(duration <= 0)
                .accessibilityLabel("Позиция воспроизведения")
                .accessibilityValue(Self.clock(elapsed) + " из " + Self.clock(duration))
                .accessibilityAdjustableAction { direction in
                    seek(elapsed + (direction == .increment ? 15 : -15))
                    reveal()
                }
                .accessibilityIdentifier("video.timeline")
            }
            .padding(.horizontal, 7)
        }
    }

    private func buttons(width: CGFloat) -> some View {
        let count = 7 + (previous == nil ? 0 : 1) + (next == nil ? 0 : 1)
        let available = width - (fullscreen ? 44 : 24)
        let allFit = available >= CGFloat(count) * 44
        let muteFits = available >= 7 * 44
        return HStack(spacing: 0) {
            if allFit, let previous { control("backward.end.fill", "Предыдущая серия", "previous", previous) }
            control(status == .paused ? "play.fill" : "pause.fill", status == .paused ? "Воспроизвести" : "Пауза",
                    "playPause", togglePlayback)
            if allFit, let next { control("forward.end.fill", "Следующая серия", "next", next) }
            control("gobackward.15", "Назад на 15 секунд", "seekBack") { seekBy(-15) }
            control("goforward.15", "Вперёд на 15 секунд", "seekForward") { seekBy(15) }
            Spacer(minLength: 0)
            if muteFits {
                control(muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        muted ? "Включить звук" : "Выключить звук", "mute") { controller.player.isMuted.toggle() }
            }
            if allFit {
                control("aspectratio", fill ? "Оригинальные пропорции" : "Заполнить экран", "fit") { fill.toggle() }
            } else {
                Menu {
                    if !muteFits {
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
            control(fullscreen ? "arrow.down.forward.and.arrow.up.backward" : "arrow.up.left.and.arrow.down.right",
                    fullscreen ? "Свернуть плеер" : "Во весь экран", "fullscreen", toggleFullscreen)
            control("xmark", "Остановить видео", "stop", stop)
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
            .frame(width: 32, height: 32)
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
        if time.isFinite { seek(time + delta) }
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
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            content.glassEffect(.regular.tint(.black.opacity(0.45)), in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
        }
        #else
        content.background(.ultraThinMaterial, in: shape)
        #endif
    }
}
