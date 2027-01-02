import XCTest

final class TmpPlanLengthTests: XCTestCase {
    @MainActor func testPlanLength() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-screenshotMode", "-screenshotScene", "createPlan"]
        app.launch()
        func shot(_ name: String) throws {
            sleep(1)
            try app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/shots/\(name).png"))
        }
        let custom = app.buttons["Custom"]
        for _ in 0..<5 where !(custom.exists && custom.isHittable) { app.swipeUp() }
        app.swipeUp()
        app.buttons["12 Weeks"].tap()
        try shot("build12")
        custom.tap()
        XCTAssertTrue(app.steppers.firstMatch.waitForExistence(timeout: 5))
        try shot("buildCustom")
        app.buttons["6 Weeks"].tap()
        app.buttons["Create"].tap()
        sleep(1)
        app.swipeUp(); app.swipeUp()
        try shot("plan6")
    }
}
