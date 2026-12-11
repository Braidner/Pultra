import AVKit
import Combine
import SwiftUI

struct TVPlayerScreen: View {
    let api: PultraAPI
    let selection: TVSelection
    @EnvironmentObject private var session: PultraSession
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = NativeVideoController()
    @State private var retry = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let failure = controller.failure {
                VStack(spacing: 28) {
                    TVStatusMessage(title: selection.name, detail: failure)
                    HStack {
                        Button("Повторить") { retry += 1 }
                        Button("Назад") { dismiss() }
                    }
                }
            } else if let playback = controller.playback {
                VideoPlayer(player: controller.player)
                    .ignoresSafeArea()
                    .onReceive(controller.player.publisher(for: \.timeControlStatus)) { status in
                        if status == .playing { controller.playing(api: api) }
                    }
                    .onReceive(playback.item.publisher(for: \.status)) { status in
                        if status == .failed { showStreamError() }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: playback.item)) { _ in
                        showStreamError()
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: playback.item)) { _ in
                        dismiss()
                    }
            } else {
                ProgressView("Открываем «\(selection.name)»…")
            }
        }
        .task(id: retry) {
            do {
                try await controller.open(api: api, itemID: selection.id)
            } catch {
                guard !Task.isCancelled else { return }
                if !session.handleExpiredSession(error, from: api) { controller.failure = error.localizedDescription }
            }
        }
        .onDisappear { controller.stop(api: api) }
    }

    private func showStreamError() {
        controller.stop(api: api)
        controller.failure = "Плеер не смог прочитать поток. Проверьте доступность сервера и повторите."
    }
}
