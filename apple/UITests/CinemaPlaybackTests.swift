import XCTest

final class CinemaPlaybackTests: XCTestCase {
    @MainActor
    private func openLibrary() throws -> XCUIApplication {
        continueAfterFailure = false
        let origin = try XCTUnwrap(ProcessInfo.processInfo.environment["PULTRA_TEST_ORIGIN"])
        let app = XCUIApplication()
        app.launchArguments = ["-pultra.server", origin, "-pultra.nativeLoginInitialized", "YES"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let login = app.textFields["Логин"]
        let library = app.buttons["media.library"]
        if library.waitForExistence(timeout: 3) { return app }
        XCTAssertTrue(login.waitForExistence(timeout: 12))
        login.tap()
        login.typeText("tester")
        let password = app.secureTextFields["Пароль"]
        password.tap()
        password.typeText("cinema-test\n")

        XCTAssertTrue(library.waitForExistence(timeout: 15))
        // Reopen with the persisted login after the system password keyboard closes.
        app.terminate()
        app.launch()
        XCTAssertTrue(library.waitForExistence(timeout: 15))
        return app
    }

    @MainActor
    func testDiscoveryNavigation() throws {
        let app = try openLibrary()
        let discovery = app.buttons["media.discovery"]
        discovery.tap()
        // SwiftUI links can be represented as a button or a link depending on the OS.
        let controls = app.descendants(matching: .any)
        let hero = controls["discovery.hero.detail"].firstMatch
        XCTAssertTrue(hero.waitForExistence(timeout: 12))
        let search = controls["discovery.search"].firstMatch
        for _ in 0..<2 where !search.isHittable { app.swipeUp() }
        XCTAssertTrue(search.isHittable, app.debugDescription)
        search.tap()
        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 8))
        searchField.tap()
        searchField.typeText("Matrix")
        let result = controls["discovery.title.movie:7"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        result.tap()
        XCTAssertTrue(controls["discovery.preference"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(controls["media.play"].firstMatch.waitForExistence(timeout: 8))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        // On iOS 26 the active system search field replaces the Back button with Close.
        let searchBar = app.navigationBars["Поиск"]
        let close = searchBar.buttons.matching(NSPredicate(format: "label IN %@", ["Закрыть", "Отменить", "Close", "Cancel"])).firstMatch
        if close.isHittable { close.tap() }
        if !hero.exists {
            let back = searchBar.buttons.firstMatch
            XCTAssertTrue(back.waitForExistence(timeout: 8))
            back.tap()
        }
        XCTAssertTrue(hero.waitForExistence(timeout: 8))
        app.buttons["media.library"].tap()
        discovery.tap()
        XCTAssertTrue(hero.waitForExistence(timeout: 8))
    }

    @MainActor
    func testInlineFullscreenAndSimilarTitles() throws {
        let app = try openLibrary()
        let controls = app.descendants(matching: .any)
        let featured = controls["media.feature.play"].firstMatch
        XCTAssertTrue(featured.waitForExistence(timeout: 12))
        featured.tap()

        let play = app.buttons["video.playPause"]
        let full = app.buttons["video.fullscreen"]
        let surface = app.buttons["video.surface"]
        func reveal() {
            if !full.isHittable { surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap() }
        }
        func awaitLabel(_ element: XCUIElement, _ label: String) -> Bool {
            let match = NSPredicate(format: "exists == true AND label == %@", label)
            return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: match, object: element)], timeout: 12) == .completed
        }
        XCTAssertTrue(surface.waitForExistence(timeout: 12))
        reveal()
        XCTAssertTrue(awaitLabel(play, "Пауза"))
        play.tap()
        XCTAssertTrue(awaitLabel(play, "Воспроизвести"))
        app.buttons["video.seekForward"].tap()
        let timeline = app.sliders["video.timeline"]
        let position = NSPredicate(format: "value MATCHES %@", #"0:(1[5-9]|[2-5][0-9]) из .+"#)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: position, object: timeline)], timeout: 8), .completed)
        let pausedAt = try XCTUnwrap(timeline.value as? String)

        func awaitOrientation(landscape: Bool) -> Bool {
            let geometry = NSPredicate { _, _ in (app.frame.width > app.frame.height) == landscape }
            return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: geometry, object: nil)], timeout: 8) == .completed
        }

        full.tap()
        XCTAssertTrue(awaitLabel(full, "Свернуть плеер"))
        XCTAssertTrue(awaitOrientation(landscape: true))
        XCTAssertEqual(timeline.value as? String, pausedAt)
        XCTAssertEqual(play.label, "Воспроизвести")
        full.tap()
        XCTAssertTrue(awaitLabel(full, "Во весь экран"))
        XCTAssertTrue(awaitOrientation(landscape: false))
        XCTAssertEqual(timeline.value as? String, pausedAt)

        app.buttons["video.stop"].tap()
        XCTAssertTrue(app.buttons["media.play"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["media.synopsis"].exists)
        let similar = controls["discovery.title.movie:8"].firstMatch
        for _ in 0..<3 where !similar.isHittable { app.swipeUp() }
        XCTAssertTrue(similar.isHittable)
        similar.tap()
        let nextSynopsis = app.staticTexts["media.synopsis"]
        XCTAssertTrue(awaitLabel(nextSynopsis, "Сюжет второго фильма."))
    }
}
