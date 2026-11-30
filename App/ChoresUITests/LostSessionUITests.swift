import XCTest

/// A device that remembers being set up but no longer maps to a profile. Launched
/// with `-ui-testing-lost-session`, which pins that state.
final class LostSessionUITests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func launchLost() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchInEnglish("-ui-testing-lost-session")
        XCTAssertTrue(app.staticTexts["This device isn't set up"].waitForExistence(timeout: 10),
                      "a claimed device with no profile should not show plain onboarding")
        return app
    }

    func testEnteringACodeIsOfferedFirst() {
        let app = launchLost()

        app.buttons["lostSession.reclaim"].tap()
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 5),
                      "the claim-code screen should be one tap away")
    }

    /// If the family is genuinely gone no code can exist, so signing in as a
    /// parent is the way out.
    func testSigningInIsOfferedSecond() {
        let app = launchLost()

        app.buttons["lostSession.signIn"].tap()

        XCTAssertTrue(app.buttons["parentSignIn.button"].waitForExistence(timeout: 5),
                      "signing in should reach the parent sign-in screen, not leave the device stuck")
    }

    /// Both escapes have no back button, so Cancel must return here.
    func testCancellingSignInReturnsToLostSession() {
        let app = launchLost()

        app.buttons["lostSession.signIn"].tap()
        XCTAssertTrue(app.buttons["parentSignIn.button"].waitForExistence(timeout: 5),
                      "should have reached the parent sign-in screen before cancelling")

        app.buttons["Cancel"].tap()

        XCTAssertTrue(app.buttons["lostSession.reclaim"].waitForExistence(timeout: 5),
                      "cancelling sign-in should return to the lost-session screen, not strand the device")
    }

    func testCancellingReclaimReturnsToLostSession() {
        let app = launchLost()

        app.buttons["lostSession.reclaim"].tap()
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 5),
                      "should have reached the claim-code screen before cancelling")

        app.buttons["Cancel"].tap()

        XCTAssertTrue(app.buttons["lostSession.signIn"].waitForExistence(timeout: 5),
                      "cancelling the claim-code screen should return to the lost-session screen, not strand the device")
    }
}
