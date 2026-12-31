//
//  XCUIApplication+Launch.swift
//  SunHatUITests
//

import XCTest

extension XCUIApplication {
    /// An app set to open on the main tabs. The fixed open count keeps the
    /// every-fifth-open alert and the review prompt from covering the screen.
    static func pastOnboarding() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "-hasCompletedOnboarding", "YES",
            "-hasCreatedFirstReminder", "YES",
            "-appLifecyclePrompt.appOpenCount", "1",
            "-sunhatDisableAdSDK",
        ]
        return app
    }

    static func launchedToHome(file: StaticString = #filePath, line: UInt = #line) -> XCUIApplication {
        let app = pastOnboarding()
        app.launch()
        XCTAssertTrue(
            app.tabBars.buttons["Home"].waitForExistence(timeout: 20),
            "App should reach the main tab bar",
            file: file,
            line: line
        )
        return app
    }
}
