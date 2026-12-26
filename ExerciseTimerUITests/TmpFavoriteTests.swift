import XCTest

final class TmpFavoriteTests: XCTestCase {
    @MainActor func testStar() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        func snap(_ n: String) {
            Thread.sleep(forTimeInterval: 1.5)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/shots/\(n).png"))
        }
        func star(_ prefix: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label ENDSWITH 'Favorites'", prefix)).firstMatch
        }
        for scene in ["manualSet", "superset", "videoSet"] {
            app.launchArguments = ["-screenshotMode", "-screenshotScene", scene]
            app.launch()
            XCTAssertTrue(star("Add").waitForExistence(timeout: 60) || star("Remove").exists, "no star in \(scene)")
            snap("\(scene)-1")
            let adding = star("Add").exists
            star(adding ? "Add" : "Remove").tap()
            XCTAssertTrue(star(adding ? "Remove" : "Add").waitForExistence(timeout: 10), "star didn't flip in \(scene)")
            snap("\(scene)-2")
        }
    }
}
