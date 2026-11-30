import XCTest

/// The App Store screenshots, run by `tools/screenshots.sh` once per language.
/// Skipped unless `SCREENSHOTS=1`. Navigates by identifier, never by label.
final class ScreenshotTests: XCTestCase {

    /// Prefix numbers set the order they appear in on the App Store: the upload
    /// script sorts by filename.
    private enum Shot: String {
        case kidToday = "01-kid-today"
        case kidWeek = "02-kid-week"
        case parentToday = "03-parent-today"
        case parentWeek = "04-parent-week"
        case parentSchedule = "05-parent-schedule"
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SCREENSHOTS"] == "1",
                          "screenshot captures run only under tools/screenshots.sh")
    }

    // MARK: The child's side

    func testKidScreens() throws {
        let app = launch(AppEnvironmentFlag.screenshotKid)

        // Kid mode is one screen, landing on today. The second shot is the same
        // screen with another day of the week selected.
        XCTAssertTrue(app.buttons["kidWeek.day.1"].waitForExistence(timeout: 30),
                      "the kid fixture should land straight in kid mode")
        capture(app, as: .kidToday)

        app.buttons["kidWeek.day.\(otherDayOfWeek)"].tap()
        XCTAssertTrue(app.buttons["kidDay.backToToday"].waitForExistence(timeout: 5),
                      duplicateShotMessage)
        capture(app, as: .kidWeek)
    }

    // MARK: The parent's side

    func testParentScreens() throws {
        let app = launch(AppEnvironmentFlag.screenshotParent)

        // Parent mode has two tabs: Family, then Manage. Family lands on today;
        // the second shot is the same screen with another day selected.
        XCTAssertTrue(app.manageTab.waitForExistence(timeout: 30),
                      "the parent fixture should land in parent mode")
        XCTAssertTrue(app.buttons["family.day.1"].waitForExistence(timeout: 10))
        capture(app, as: .parentToday)

        app.buttons["family.day.\(otherDayOfWeek)"].tap()
        XCTAssertTrue(app.buttons["family.backToToday"].waitForExistence(timeout: 5),
                      duplicateShotMessage)
        capture(app, as: .parentWeek)

        app.manageTab.tap()
        let schedule = app.buttons["manage.schedule"]
        XCTAssertTrue(schedule.waitForExistence(timeout: 10))
        schedule.tap()

        // Monday, so the shot is the same on every day of the week it is taken.
        let monday = app.buttons["schedule.day.1"]
        XCTAssertTrue(monday.waitForExistence(timeout: 10))
        monday.tap()
        capture(app, as: .parentSchedule)
    }

    // MARK: Another day than today

    /// The day for the second shot of each pair: Monday, or Tuesday when today
    /// is Monday, so it never repeats the first shot.
    private var otherDayOfWeek: Int {
        // The identifiers are ISO weekdays, Monday 1 ... Sunday 7. `Calendar`
        // counts Sunday 1 ... Saturday 7, which is the shift.
        let today = ((Calendar.current.component(.weekday, from: Date()) + 5) % 7) + 1
        return today == 1 ? 2 : 1
    }

    /// `backToToday` shows only when another day is selected.
    private let duplicateShotMessage =
        "the second shot must be a day other than today, or it is a copy of the first"

    // MARK: Plumbing

    /// From the runner's environment; English when unset.
    private func launch(_ flag: String) -> XCUIApplication {
        let environment = ProcessInfo.processInfo.environment
        let language = environment["SCREENSHOT_LANGUAGE"] ?? "en"
        let locale = environment["SCREENSHOT_LOCALE"] ?? "en_US"

        let app = XCUIApplication()
        app.launch(inLanguage: language, locale: locale, arguments: [flag])
        return app
    }

    /// The whole screen at device resolution, as PNG. `.keepAlways`, or passing
    /// tests would discard the attachment.
    private func capture(_ app: XCUIApplication, as shot: Shot) {
        // Let animations settle: a shot mid-transition is the one failure mode
        // here that no assertion catches.
        _ = app.wait(for: .runningForeground, timeout: 5)
        Thread.sleep(forTimeInterval: 1)

        let attachment = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation,
                                       uniformTypeIdentifier: "public.png")
        attachment.name = "\(shot.rawValue).png"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/// The launch flags `AppEnvironment` reads. Repeated here as literals because the
/// UI test target does not link the app.
private enum AppEnvironmentFlag {
    static let screenshotParent = "-screenshots-parent"
    static let screenshotKid = "-screenshots-kid"
}
