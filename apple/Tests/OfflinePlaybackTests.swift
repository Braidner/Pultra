import AVFoundation
import XCTest
@testable import Pultra

final class OfflinePlaybackTests: XCTestCase {
    @MainActor
    func testSavedFilmPlaysWithServerUnavailable() async throws {
        let origin = try XCTUnwrap(ProcessInfo.processInfo.environment["PULTRA_TEST_ORIGIN"])
        let server = try ServerAddress(origin)
        let api = PultraAPI(server: server, token: "offline-fixture")
        let store = MobileOfflineStore(api: api)
        let video = OfflineVideo(id: String(repeating: "2", count: 32), title: "Тест без сети")
        let other = MobileOfflineStore(api: PultraAPI(server: server, token: "different-test-account"))
        store.start(video)
        defer { store.remove(id: video.id) }

        for _ in 0..<240 {
            if store.localURL(for: video.id) != nil { break }
            if let entry = store.entry(for: video.id), entry.phase == .failed {
                XCTFail(entry.message ?? "Загрузка завершилась ошибкой")
                return
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        let package = try XCTUnwrap(store.localURL(for: video.id))
        XCTAssertTrue(package.isFileURL)
        XCTAssertNil(other.localURL(for: video.id))

        let control = server.url.appendingPathComponent("test/offline/disable")
        var request = URLRequest(url: control)
        request.httpMethod = "POST"
        let (_, reply) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((reply as? HTTPURLResponse)?.statusCode, 200)
        let asset = AVURLAsset(url: package)
        XCTAssertTrue(asset.assetCache?.isPlayableOffline == true)
        let controller = NativeVideoController()
        try await controller.openLocal(package, resumeAt: 0, savePosition: { seconds in
            store.updatePosition(seconds, for: video.id)
        })
        controller.playing(api: nil)
        let player = controller.player
        for _ in 0..<80 {
            if player.currentTime().seconds > 0.5 { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertGreaterThan(player.currentTime().seconds, 0.5)
        player.pause()
        await player.seek(to: CMTime(seconds: 12, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        _ = controller.stop(api: nil)
        XCTAssertEqual(store.persistedPosition(for: video.id), 12, accuracy: 0.5)
        store.remove(id: video.id)
        XCTAssertNil(store.localURL(for: video.id))
    }
}
