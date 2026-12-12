import XCTest

final class ScreenshotTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    func testCaptureMainScreens() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing-screenshots"]
        app.launch()

        sleep(2)
        attachScreenshot(name: "01_Home", app: app)

        let tabBar = app.tabBars.firstMatch
        if tabBar.buttons["Search"].exists {
            tabBar.buttons["Search"].tap()
            sleep(1)
            attachScreenshot(name: "02_Search", app: app)
        }

        if tabBar.buttons["Library"].exists {
            tabBar.buttons["Library"].tap()
            sleep(1)
            attachScreenshot(name: "03_Library", app: app)
        }

        if tabBar.buttons["Settings"].exists {
            tabBar.buttons["Settings"].tap()
            sleep(1)
            attachScreenshot(name: "04_Settings", app: app)
        }

        if tabBar.buttons["Home"].exists {
            tabBar.buttons["Home"].tap()
            sleep(1)
        }

        // Open MiniPlayer -> NowPlayingView
        let miniTitle = app.staticTexts["Go Easy"]
        if miniTitle.waitForExistence(timeout: 3) {
            miniTitle.tap()
            sleep(1)
            attachScreenshot(name: "05_NowPlaying", app: app)

            let lyricsBtn = app.buttons["Immersive Lyrics"]
            if lyricsBtn.waitForExistence(timeout: 3) {
                lyricsBtn.tap()
                sleep(1)
                attachScreenshot(name: "06_ImmersiveLyrics", app: app)
            }
        }
    }

    private func attachScreenshot(name: String, app: XCUIApplication) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
