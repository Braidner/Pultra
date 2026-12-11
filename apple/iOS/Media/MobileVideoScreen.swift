import AVKit
import SwiftUI

@MainActor
final class MobileMediaPlayback: ObservableObject {
    @Published var item: MobileVideoSelection?
    @Published var revision = 0
}

private struct MobileVideoPresentation: ViewModifier {
    let api: PultraAPI
    @StateObject private var video = MobileMediaPlayback()

    func body(content: Content) -> some View {
        content.environmentObject(video)
            .fullScreenCover(item: $video.item) { selection in
                MobileVideoScreen(api: api, selection: selection) { video.revision += 1 }
            }
    }
}

extension View {
    func mobileVideoPresentation(api: PultraAPI) -> some View {
        modifier(MobileVideoPresentation(api: api))
    }
}

private struct MobileVideoScreen: View {
    let api: PultraAPI
    let selection: MobileVideoSelection
    let didStop: () async -> Void

    @StateObject private var controller = NativeVideoController()
    @State private var retry = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            if let failure = controller.failure {
                ContentUnavailableView {
                    Label("Видео недоступно", systemImage: "film")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Повторить") { retry += 1 }.buttonStyle(.borderedProminent)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let playback = controller.playback {
                VideoPlayer(player: controller.player)
                    .onReceive(controller.player.publisher(for: \.timeControlStatus)) { status in
                        if status == .playing { controller.playing(api: api) }
                    }
                    .onReceive(playback.item.publisher(for: \.status)) { status in
                        if status == .failed { streamFailed() }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: playback.item)) { _ in
                        streamFailed()
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: playback.item)) { _ in
                        dismiss()
                    }
            } else {
                ProgressView(selection.title)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.headline)
                    .frame(width: 44, height: 44).background(.black.opacity(0.65), in: Circle())
            }
            .accessibilityLabel("Закрыть плеер")
            .padding(.leading, 12).padding(.top, 6)
        }
        .preferredColorScheme(.dark)
        .foregroundStyle(.white)
        .task(id: retry) {
            do {
                try await controller.open(api: api, itemID: selection.id, resumeAt: selection.start) {
                    NotificationCenter.default.post(name: .pultraVideoWillPlay, object: nil)
                    let session = AVAudioSession.sharedInstance()
                    try session.setCategory(.playback, mode: .moviePlayback)
                    try session.setActive(true)
                }
            } catch {
                guard !Task.isCancelled else { return }
                controller.failure = error.localizedDescription
            }
        }
        .onChange(of: scene) { _, phase in
            if phase == .background { controller.player.pause() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .pultraAudioWillPlay)) { _ in dismiss() }
        .onDisappear {
            let pendingReport = controller.stop(api: api)
            Task {
                await pendingReport?.value
                await didStop()
            }
        }
    }

    private func streamFailed() {
        controller.stop(api: api)
        controller.failure = "Плеер не смог прочитать поток с сервера. Проверьте подключение и повторите."
    }
}
