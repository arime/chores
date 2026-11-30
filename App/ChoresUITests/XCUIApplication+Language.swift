import XCTest

extension XCUIApplication {
    /// Pins English, since the tests assert English labels.
    func launchInEnglish(_ arguments: String...) {
        launch(inLanguage: "en", locale: "en_US", arguments: arguments)
    }

    /// Any language, for the screenshots.
    func launch(inLanguage language: String, locale: String, arguments: [String]) {
        launchArguments = arguments + ["-AppleLanguages", "(\(language))", "-AppleLocale", locale]
        launch()
    }
}
