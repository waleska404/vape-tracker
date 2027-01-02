import XCTest

/// Walks through the app with the simulated accessory and a database in memory.
@MainActor
final class AppUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
    }

    // MARK: Helpers

    private func launch(
        startsDemo: Bool = true, language: String = "en", region: String = "en_US", arguments: [String] = []
    ) {
        app.launchArguments = [
            "-uiTesting", "-AppleLanguages", "(\(language))", "-AppleLocale", region,
        ] + (startsDemo ? ["-skipWelcome"] : []) + arguments
        app.launch()
        guard startsDemo else { return }
        app.buttons["Try the demo"].tap()
        waitFor(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Last sync'")).firstMatch)
    }

    private func waitFor(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "\(element) not found", file: file, line: line)
    }

    private func open(_ tab: String) {
        app.tabBars.buttons[tab].tap()
        waitFor(app.navigationBars[tab])
    }

    private func button(startingWith text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
    }

    private func text(startingWith text: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
    }

    /// Scrolls down until the element can be tapped.
    private func scroll(to element: XCUIElement, swipes: Int = 25, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<swipes where !(element.exists && element.isHittable) {
            app.swipeUp(velocity: .fast)
        }
        XCTAssertTrue(element.exists && element.isHittable, "\(element) not reached", file: file, line: line)
    }

    private func choose(_ option: String, in picker: String) {
        button(startingWith: picker).tap()
        waitFor(app.buttons[option])
        app.buttons[option].tap()
    }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: Tests

    func testWelcomeLeadsToTheDemo() {
        launch(startsDemo: false)
        waitFor(app.staticTexts["Record and understand your use"])
        attachScreenshot("welcome")
        app.buttons["Try the demo"].tap()
        waitFor(app.navigationBars["Summary"])
        waitFor(app.staticTexts["Demo with invented data"])
        waitFor(text(startingWith: "5, Puffs detected"))
    }

    func testWelcomeCanBeSkipped() {
        launch(startsDemo: false)
        app.buttons["Not now"].tap()
        waitFor(app.staticTexts["No accessory"])
    }

    func testWelcomeFitsLargeTextInSpanish() {
        launch(
            startsDemo: false, language: "es", region: "es_ES",
            arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        )
        waitFor(app.staticTexts["Registra y comprende tu uso"])
        attachScreenshot("welcome-es-large")
        XCTAssertTrue(app.buttons["Probar la demo"].isHittable)
        scroll(to: text(startingWith: "La demo usa un accesorio simulado"), swipes: 6)
        attachScreenshot("welcome-es-large-end")
    }

    func testSummaryLinksToUndatedEvents() {
        launch()
        app.buttons["All"].tap()
        app.buttons["Both"].tap()
        waitFor(text(startingWith: "73, Puffs detected"))
        let link = app.buttons["Show events without a date: 3"]
        scroll(to: link)
        link.tap()
        waitFor(app.navigationBars["History"])
        waitFor(button(startingWith: "No date · power-on"))
    }

    func testHistoryLoadsMoreAndKeepsItsPlace() {
        launch()
        open("History")
        choose("All", in: "Period")
        // Undated events come last, once every page is loaded.
        let undated = button(startingWith: "No date · power-on")
        scroll(to: undated)
        undated.tap()
        waitFor(app.navigationBars["Puff"])
        waitFor(app.staticTexts["Technical details"])
        app.navigationBars.buttons["History"].tap()
        waitFor(app.navigationBars["History"])
        XCTAssertTrue(undated.waitForExistence(timeout: 5) && undated.isHittable)
    }

    func testPuffLeadsToItsSession() {
        launch()
        open("History")
        let puff = app.buttons.matching(NSPredicate(format: "label CONTAINS ', Personal, '")).firstMatch
        waitFor(puff)
        puff.tap()
        waitFor(app.navigationBars["Puff"])
        waitFor(button(startingWith: "Session, "))
        button(startingWith: "Session, ").tap()
        waitFor(app.navigationBars["Session"])
        waitFor(app.staticTexts["Timeline"])
    }

    func testSessionGapInTheAppRegroupsPuffs() {
        launch()
        open("Sessions")
        waitFor(text(startingWith: "A new session starts after 5 min"))
        choose("1 hr", in: "New session after")
        waitFor(text(startingWith: "A new session starts after 1 hr"))
    }

    func testSessionGapIsSavedInTheAccessory() {
        launch()
        open("Device")
        button(startingWith: "Time between sessions").tap()
        waitFor(app.navigationBars["Time between sessions"])
        choose("6", in: "Minutes")
        app.buttons["Save in the accessory"].tap()
        waitFor(app.staticTexts["Saved in the accessory: 6 min"])
        app.navigationBars.buttons["Device"].tap()
        waitFor(app.buttons["Time between sessions, 6 min"])
    }

    func testArchiveRestoreAndDelete() {
        launch()
        open("Device")
        app.buttons["Privacy and data"].tap()
        app.buttons["Archive accessory"].tap()
        waitFor(app.buttons["Archive"])
        app.buttons["Archive"].tap()
        waitFor(app.staticTexts["No accessory"])

        app.navigationBars.buttons["Archived"].tap()
        waitFor(app.buttons["Restore"])
        app.buttons["Restore"].tap()
        waitFor(app.staticTexts["No archived accessories."])
        app.navigationBars.buttons["Device"].tap()
        waitFor(text(startingWith: "Events saved in the app, 73"))

        app.buttons["Privacy and data"].tap()
        app.buttons["Delete data"].tap()
        waitFor(app.buttons["Delete"])
        app.buttons["Delete"].tap()
        waitFor(app.staticTexts["No accessory"])
        XCTAssertFalse(app.navigationBars.buttons["Archived"].exists)
    }

    func testExportCountsTheChosenEvents() {
        launch()
        open("History")
        app.buttons["Export data"].tap()
        waitFor(app.navigationBars["Export"])
        choose("All", in: "Period")
        app.buttons["Prepare file"].tap()
        waitFor(text(startingWith: "Events, 73"))
        waitFor(app.buttons["Share file"])
    }

    func testReplacedMemoryStartsANewHistory() {
        launch(arguments: ["-replacedMemory"])
        open("Device")
        // Renaming reconnects, and this time the records do not match.
        button(startingWith: "Name, ").tap()
        waitFor(app.alerts.buttons["Save"])
        app.alerts.buttons["Save"].tap()
        waitFor(app.buttons["Sync now"])
        app.buttons["Sync now"].tap()
        let start = app.buttons["Start a new history"]
        waitFor(start)
        attachScreenshot("identity-conflict")
        start.tap()
        waitFor(text(startingWith: "The app keeps everything saved so far"))
        attachScreenshot("identity-conflict-confirmation")
        app.buttons.matching(identifier: "Start a new history").allElementsBoundByIndex.last { $0.isHittable }?.tap()
        waitFor(text(startingWith: "Events saved in the app, 74"))
        XCTAssertFalse(start.exists)
    }

    func testAccessibilityAudit() throws {
        continueAfterFailure = true
        launch()
        for tab in ["Summary", "History", "Sessions", "Device"] {
            open(tab)
            try app.performAccessibilityAudit(for: [.elementDetection, .hitRegion, .sufficientElementDescription, .trait]) { issue in
                // Chart bars are read, not tapped, and get narrow with many of them.
                if issue.auditType == .hitRegion, issue.element?.elementType == .other { return true }
                XCTFail("\(tab): \(issue.compactDescription) \(issue.element?.debugDescription.prefix(300) ?? "no element")")
                return true
            }
        }
    }
}
