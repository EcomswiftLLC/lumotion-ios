import XCTest

/// Opens the editor the way a person does and checks that its top bar sits below the status bar.
final class ImportLayoutUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launchHome() -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-lm.hasOnboarded", "YES", "-lmNoAds", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["New from photo"].waitForExistence(timeout: 40), "Home did not appear")
        return app
    }

    private func checkTopBar(_ app: XCUIApplication, _ name: String) {
        let export = app.buttons["Export"]
        XCTAssertTrue(export.waitForExistence(timeout: 60), "\(name): the editor did not open")
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "layout-\(name)"
        shot.lifetime = .keepAlways
        add(shot)
        let close = app.buttons["Close editor"]
        print("LAYOUT \(name) exportMinY=\(export.frame.minY) closeMinY=\(close.frame.minY) window=\(app.windows.firstMatch.frame.height)")
        // On a phone the status bar is at least 44 points tall, on an iPad about 24.
        let statusBar: CGFloat = app.windows.firstMatch.frame.width < 600 ? 44 : 20
        XCTAssertGreaterThanOrEqual(export.frame.minY, statusBar + 8, "\(name): Export crowds the status bar")
        XCTAssertGreaterThanOrEqual(close.frame.minY, statusBar, "\(name): Close is under the status bar")
        XCTAssertTrue(export.isHittable, "\(name): Export cannot be tapped")
    }

    func testPickedPhoto() throws {
        let app = launchHome()
        app.buttons["New from photo"].tap()
        // The system picker's grid items; the simulator ships with a few photos.
        let grid = app.images.matching(identifier: "PXGGridLayout-Info")
        if grid.firstMatch.waitForExistence(timeout: 20) {
            // The grid belongs to another process and reports as not hittable, so tap where it is.
            grid.element(boundBy: 0).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        } else {
            RunLoop.current.run(until: Date().addingTimeInterval(3))
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.17, dy: 0.32)).tap()
        }
        checkTopBar(app, "picked-photo")
    }

    func testPickedPhotoThenReopened() throws {
        let app = launchHome()
        let sample = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Sample photo")).firstMatch
        if !sample.isHittable { app.swipeUp() }
        XCTAssertTrue(sample.waitForExistence(timeout: 20), "No sample photo on Home")
        sample.tap()
        checkTopBar(app, "sample-photo")

        // A preset brings its speed dial and a way to take it off again.
        let preset = app.buttons["Waterfall"].firstMatch
        XCTAssertTrue(preset.waitForExistence(timeout: 20), "No Waterfall preset")
        // Where the tile sits is inside the panel; scrolling starts there even after the tile has gone off screen.
        let inPanel = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: preset.frame.midX, dy: preset.frame.midY))
        preset.tap()
        let remove = app.buttons["Remove preset"]
        for _ in 0..<10 where !(remove.exists && remove.isHittable) {
            inPanel.press(forDuration: 0.05, thenDragTo: inPanel.withOffset(CGVector(dx: 0, dy: -150)))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "preset-applied"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertTrue(remove.exists, "No way to remove the preset")
        app.buttons["Close editor"].tap()
    }
}
