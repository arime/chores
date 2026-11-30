import XCTest

extension XCUIApplication {
    /// The parent's tabs by position, since tab items carry no identifier.
    var familyTab: XCUIElement { tabBars.buttons.element(boundBy: 0) }
    var manageTab: XCUIElement { tabBars.buttons.element(boundBy: 1) }
}
