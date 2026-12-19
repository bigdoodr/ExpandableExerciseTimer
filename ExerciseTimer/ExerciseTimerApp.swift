import SwiftUI

@main
struct ExerciseTimerApp: App {
    init() {
#if DEBUG
        // `-screenshotMode`: seed isolated demo data before any view reads it.
        ScreenshotMode.prepareIfNeeded()
#endif
        // Set before launch finishes so tapping a Plan reminder that launched the app opens the Plan tab.
        NotificationRouter.shared.install()
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
        }
    }
}
