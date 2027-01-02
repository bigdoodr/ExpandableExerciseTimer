import SwiftUI

/// A marketing version plus build number, ordered so What's New can show only newer slides.
/// The version is compared first, then the build.
struct AppRelease: Comparable, Equatable {
    let version: [Int]
    let build: Int

    /// The App Store release that all What's New content is measured against.
    static let baseline = AppRelease(version: [2, 0], build: 0)

    init(version: [Int], build: Int) {
        self.version = version
        self.build = build
    }

    init(versionString: String, build: Int) {
        self.init(version: versionString.split(separator: ".").compactMap { Int($0) }, build: build)
    }

    static func < (lhs: AppRelease, rhs: AppRelease) -> Bool {
        let count = max(lhs.version.count, rhs.version.count)
        for index in 0..<count {
            let l = index < lhs.version.count ? lhs.version[index] : 0
            let r = index < rhs.version.count ? rhs.version[index] : 0
            if l != r { return l < r }
        }
        return lhs.build < rhs.build
    }

    static func == (lhs: AppRelease, rhs: AppRelease) -> Bool {
        !(lhs < rhs) && !(rhs < lhs)
    }
}

private struct OnboardingStep {
    let symbol: String
    let color: Color
    let title: String
    let description: String
}

struct OnboardingView: View {
    enum Mode: Equatable {
        /// The full walkthrough shown on first launch, or on demand from the main screen.
        case full
        /// A condensed set of steps highlighting only what changed in the latest update.
        case whatsNew
    }

    var mode: Mode = .full

    /// Only used for `.whatsNew`: slides introduced after this release are shown.
    var lastSeen: AppRelease = .baseline

    @Environment(\.dismiss) private var dismiss
    @State private var currentPage = 0

    private var steps: [OnboardingStep] {
        switch mode {
        case .full: return Self.fullSteps
        case .whatsNew: return Self.whatsNewSteps(since: lastSeen)
        }
    }

    /// True when at least one What's New slide was introduced after `release`.
    static func hasWhatsNew(since release: AppRelease) -> Bool {
        !whatsNewItems.filter { $0.introducedIn > release }.isEmpty
    }

    private static var fullSteps: [OnboardingStep] {
        // On Mac there's no Health tracking, Apple Watch, or screen-lock behavior, and input is
        // pointer-based — so wording and feature mentions differ from iPhone/iPad.
        #if os(macOS)
        let welcomeDescription = "Five tabs. Exercises builds workouts with weight and target reps. Timers runs plain countdowns and prompts for anything that isn't a workout. Plan, Routines and Library help you decide what to train."
        let buildDescription = "Click \"Add Exercise\", then click the row to set the name, sets and duration. Start typing a name to pick from the exercise list, and click the info button beside it for how-to and a video. Choose Time-Based (automatic countdown) or Rep-Based (you mark each set done). Right-click an exercise and choose \"Superset with Previous\" to chain it with the one above."
        let planDescription = "Plan builds a progressive plan, as many weeks as you like, from your goal, training days and equipment, or runs a program like a classic 5×5, and each session adjusts to what you logged. Library lists hundreds of exercises with demo videos, the muscles they work and form cues, plus your own exercises, ready to add to your workout. Right-click one to add it to Favorites."
        let routinesDescription = "The Routines tab holds your programs and saved routines, and Browse Routines adds more from the website: search, or filter by goal. Click \"Save as Routine…\" to keep your list, click a saved routine to edit it, or right-click it to export. Siri and Shortcuts can start saved routines hands-free."
        let readyDescription = "Click \"Start Workout\" to begin. Log the reps and weight you actually did, and next time each exercise shows what you did before. A sound plays when each exercise or rest ends. Settings (the gear on the Exercises tab) has videos, Plan reminders and iCloud sync, and reopens this guide."
        #else
        let welcomeDescription = "Five tabs. Exercises builds workouts that track weight and reps and save to the Health app. Timers runs plain countdowns and prompts for anything else, like stretching or study intervals, and never records to Health. Plan, Routines and Library help you decide what to train."
        let buildDescription = "Tap \"Add Exercise\", then tap the row to set the name, sets and duration. Start typing a name to pick from the exercise list, and tap the info button beside it for how-to and a video. Choose Time-Based (automatic countdown) or Rep-Based (you mark each set done). Swipe an exercise right and tap \"Superset\" to chain it with the one above."
        let planDescription = "Plan builds a progressive plan, as many weeks as you like, from your goal, training days and equipment, or runs a program like a classic 5×5, and each session adjusts to what you logged. Library lists hundreds of exercises with demo videos, the muscles they work and form cues, plus your own exercises, ready to add to your workout. Swipe one right to add it to Favorites."
        let routinesDescription = "The Routines tab holds your programs and saved routines, and Browse Routines adds more from the website: search, or filter by goal. Tap \"Save as Routine…\" to keep your list, tap a saved routine to edit it, or swipe it to export. Siri and Shortcuts can start saved routines hands-free."
        let readyDescription = "Tap \"Start Workout\" to begin, and log the reps and weight you actually did; next time each exercise shows what you did before. On Apple Watch, press and hold \"Reps Complete\" to confirm a set. Settings (the gear on the Exercises tab) has Heart Rate Zones, videos, Plan reminders, iCloud sync and this guide."
        #endif

        return [
            OnboardingStep(
                symbol: "star.circle.fill",
                color: .blue,
                title: "Welcome to Exercise Timer",
                description: welcomeDescription
            ),
            OnboardingStep(
                symbol: "plus.circle.fill",
                color: .green,
                title: "Build & Link Exercises",
                description: buildDescription
            ),
            OnboardingStep(
                symbol: "calendar",
                color: .orange,
                title: "Plans & the Exercise Library",
                description: planDescription
            ),
            OnboardingStep(
                symbol: "folder.fill",
                color: .teal,
                title: "Save, Share & Launch Routines",
                description: routinesDescription
            ),
            OnboardingStep(
                symbol: "play.circle.fill",
                color: .green,
                title: "Ready to Train!",
                description: readyDescription
            )
        ]
    }

    /// One What's New slide plus the release that introduced it, so returning users only see
    /// what changed since the last release they saw.
    private struct WhatsNewItem {
        let introducedIn: AppRelease
        let step: OnboardingStep
    }

    /// Add new slides to the end, tagged with the version/build that introduces them. Everything
    /// here is newer than the App Store's 2.0 baseline.
    ///
    /// TestFlight and App Store builds take their build number from Xcode Cloud, which keeps
    /// counting up across versions (3.1 has been built as 77, 83, 86 and 87), not from the project's
    /// CURRENT_PROJECT_VERSION. Within a version, tag a slide with the Xcode Cloud build number it
    /// will first ship in, or a tester who already ran an earlier build of that version won't see it.
    private static var whatsNewItems: [WhatsNewItem] {
        #if os(macOS)
        let tabsDescription = "Exercises, Timers, Routines, and Settings are now tabs instead of toolbar buttons and sheets. The Timers tab runs plain countdown or prompt-based timers — no weight or rep prompts — for anything that isn't a workout."
        let foldersDescription = "Built-in programs and your saved routines now drill into folders from the Routines tab. Click a saved routine — or right-click it and choose Edit or Export — to rename it or change its exercises without starting over."
        let progressDescription = "Click weight or target reps during a workout to adjust them on the fly — edits save back to the routine too. Recaps now break down Active vs. Rest time and any exercises or rests you skipped."
        #else
        let tabsDescription = "Exercises, Timers, Routines, and Settings are now tabs instead of toolbar buttons and sheets. The Timers tab runs plain countdown or prompt-based timers — no Health tracking, no weight or rep prompts — for anything that isn't a workout."
        let foldersDescription = "Built-in programs and your saved routines now drill into folders from the Routines tab. Tap a saved routine — or swipe it and tap Edit — to rename it or change its exercises without starting over."
        let progressDescription = "Tap weight or target reps during a workout to adjust them on the fly — edits save back to the routine too. Recaps now break down Active vs. Rest time and any exercises or rests you skipped, plus a \"Resting\" heart-rate tier pulled from Health."
        #endif

        var items: [WhatsNewItem] = [
            WhatsNewItem(
                introducedIn: AppRelease(version: [2, 1], build: 1),
                step: OnboardingStep(
                    symbol: "dumbbell.fill",
                    color: .purple,
                    title: "Mid-Session Edits & Deeper Recaps",
                    description: progressDescription
                )
            ),
            WhatsNewItem(
                introducedIn: AppRelease(version: [2, 2], build: 1),
                step: OnboardingStep(
                    symbol: "square.grid.2x2.fill",
                    color: .green,
                    title: "Tabs, Plus a New Timers Tab",
                    description: tabsDescription
                )
            ),
            WhatsNewItem(
                introducedIn: AppRelease(version: [2, 2], build: 1),
                step: OnboardingStep(
                    symbol: "folder.fill",
                    color: .teal,
                    title: "Routine Folders & In-Place Editing",
                    description: foldersDescription
                )
            ),
            WhatsNewItem(
                introducedIn: AppRelease(version: [2, 3], build: 1),
                step: OnboardingStep(
                    symbol: "link",
                    color: .pink,
                    title: "Timed Supersets Get a Whole-Chain Budget",
                    description: "A chain's first exercise can carry a shared Time Budget — choose \"Per Round\" to re-arm it every round, or the new \"Whole Chain\" option to run one deadline across every round, perfect for an AMRAP-style MetCon like 15 minutes for 10 rounds of burpees and goblet squats. Chains can also rest between individual exercises now, not just after the last one each round."
                )
            )
        ]

        // Mac has no Health tracking or Apple Watch, so these two are iPhone/iPad only.
        #if !os(macOS)
        items.append(
            WhatsNewItem(
                introducedIn: AppRelease(version: [2, 1], build: 1),
                step: OnboardingStep(
                    symbol: "heart.text.square.fill",
                    color: .red,
                    title: "Deeper Heart Rate Zone Controls",
                    description: "Settings > Heart Rate Zones shows the age Health provides for your estimate (or explains why it can't), lists the resulting five zones, and lets you override them manually. The app now defers to whatever zones you've set in Health, matching what you'd see there."
                )
            )
        )
        items.append(
            WhatsNewItem(
                introducedIn: AppRelease(version: [2, 3], build: 3),
                step: OnboardingStep(
                    symbol: "applewatch",
                    color: .indigo,
                    title: "Hold to Confirm on Apple Watch",
                    description: "\"Reps Complete\" on the Watch now needs a press-and-hold, so a stray tap from a wrist-wrapped glove or sweaty wrist can't skip your set."
                )
            )
        )
        #endif

        // 3.0: rebuilt session engine + Fitness+-inspired logging and progression.
        items.append(contentsOf: [
            WhatsNewItem(
                introducedIn: AppRelease(version: [3, 0], build: 1),
                step: OnboardingStep(
                    symbol: "gearshape.2.fill",
                    color: .orange,
                    title: "A Rebuilt, Steadier Timer",
                    description: "Sessions run on a brand-new engine. Supersets and Timed Supersets loop rounds correctly every time, pausing now freezes a superset's time budget too, Undo works for any step, and the timer catches up exactly if your phone was locked."
                )
            ),
            WhatsNewItem(
                introducedIn: AppRelease(version: [3, 0], build: 1),
                step: OnboardingStep(
                    symbol: "chart.line.uptrend.xyaxis",
                    color: .green,
                    title: "Log Sets, See Last Time",
                    description: "Log the reps and weight you actually did for each set. Next time, each exercise shows what you did before and suggests when to go heavier, and the recap calls out new personal bests."
                )
            ),
            WhatsNewItem(
                introducedIn: AppRelease(version: [3, 0], build: 1),
                step: OnboardingStep(
                    symbol: "list.bullet.rectangle.fill",
                    color: .blue,
                    title: "Preview, Swap, Skip & Add",
                    description: "Preview a routine block by block before you start. Mid-workout, the ••• menu lets you swap an exercise when equipment is taken, skip the rest of an exercise or superset, or add a set or round."
                )
            ),
            WhatsNewItem(
                introducedIn: AppRelease(version: [3, 0], build: 1),
                step: OnboardingStep(
                    symbol: "calendar",
                    color: .green,
                    title: "4-Week Plans",
                    description: "The new Plan tab builds a progressive four-week plan from your goal, training days and equipment — or runs a program like the Perfect Home Workout or a classic 5×5. Each week builds on the last, and every session adjusts to the reps and weight you logged."
                )
            ),
            WhatsNewItem(
                introducedIn: AppRelease(version: [3, 0], build: 1),
                step: OnboardingStep(
                    symbol: "folder.fill.badge.plus",
                    color: .purple,
                    title: "More Built-In Routines",
                    description: "New in Routines: Athlean-X's Perfect Chest, Back, Shoulder, Leg and Biceps workouts, the Perfect Home Workout (beginner and advanced), a classic 5×5, the Bodyweight Recommended Routine, and a 6-minute bodyweight chest finisher."
                )
            ),
        ])

        // 3.1: the shared exercise list, its videos, and name suggestions.
        items.append(contentsOf: [
            WhatsNewItem(
                introducedIn: AppRelease(version: [3, 1], build: 1),
                step: OnboardingStep(
                    symbol: "books.vertical.fill",
                    color: .indigo,
                    title: "Exercise Library",
                    description: "The new Library tab lists hundreds of exercises by movement, with demo videos, the muscles each one works, the equipment it needs and how to do it. Add any of them straight to your workout. Settings moved to the gear at the top of the Exercises tab to make room."
                )
            ),
            WhatsNewItem(
                introducedIn: AppRelease(version: [3, 1], build: 1),
                step: OnboardingStep(
                    symbol: "text.magnifyingglass",
                    color: .teal,
                    title: "Name Suggestions",
                    description: "Start typing an exercise name and pick from matching exercises. Anything that isn't in the list is saved as your own exercise and suggested next time. Find them at the top of the Library, or manage them in Settings > My Exercises."
                )
            ),
        ])

        // 3.2: plan lengths. Shown after the 3.1 slides, as the list is sorted by release.
        items.append(
            WhatsNewItem(
                introducedIn: AppRelease(version: [3, 2], build: 1),
                step: OnboardingStep(
                    symbol: "calendar.badge.clock",
                    color: .green,
                    title: "Plans as Long as You Like",
                    description: "Make a plan 4, 6 or 12 weeks long, or choose Custom for any length up to \(TrainingPlan.maximumWeeks) weeks. Longer plans keep building, with lighter Deload weeks to recover, and each new block starts from the weights you worked up to."
                )
            )
        )

        // Later 3.1 builds: workout videos, Library filters, Plan reminders, iCloud sync and history,
        // and favorites with My Exercises in the Library.
        // Tagged 88, the first Xcode Cloud build after 87 (Dec 19), so internal testers see them too.
        #if os(macOS)
        let videoDescription = "When an exercise has a demo video, the workout screen plays it with the countdown and progress over it. Click How to Do It there to read the steps as you go. On the Exercises tab, click the info button beside an exercise for its instructions and video. Choose Stream, Download or Off in Settings > Videos."
        let remindersDescription = "Turn on Plan Day Reminders in Settings for a notification on each day your plan has a workout, at the time you pick. It names the session that's up next, and clicking it opens the Plan tab. Click your plan's name to rename it."
        let syncDescription = "Turn on Sync with iCloud in Settings to keep your logged workouts and your plan the same on every iPhone, iPad and Mac signed in to your Apple Account. It stays off until you turn it on. Settings > Workout History lists every workout; right-click one to delete it."
        let favoritesDescription = "Right-click any exercise in the Library, or click the star on its page or beside its name during a workout, to add it to Favorites, then pick Favorites above the list to see only those. Your own exercises now sit at the top of the Library under My Exercises, ready to add to a workout, and you can star them there or in Settings > My Exercises."
        #else
        let videoDescription = "When an exercise has a demo video, the workout screen plays it with the countdown, heart rate and progress over it. Tap How to Do It there to read the steps as you go. On the Exercises tab, tap the info button beside an exercise for its instructions and video. Choose Stream, Download or Off in Settings > Videos."
        let remindersDescription = "Turn on Plan Day Reminders in Settings for a notification on each day your plan has a workout, at the time you pick. It names the session that's up next, and tapping it opens the Plan tab. Tap your plan's name to rename it."
        let syncDescription = "Turn on Sync with iCloud in Settings to keep your logged workouts and your plan the same on every iPhone, iPad and Mac signed in to your Apple Account. It stays off until you turn it on. Settings > Workout History lists every workout; swipe one to delete it."
        let favoritesDescription = "Swipe any exercise in the Library to the right, or tap the star on its page or beside its name during a workout, to add it to Favorites, then pick Favorites above the list to see only those. Your own exercises now sit at the top of the Library under My Exercises, ready to add to a workout, and you can star them there or in Settings > My Exercises."
        #endif
        let laterRelease = AppRelease(version: [3, 1], build: 88)
        items.append(contentsOf: [
            WhatsNewItem(
                introducedIn: laterRelease,
                step: OnboardingStep(
                    symbol: "play.rectangle.fill",
                    color: .red,
                    title: "Videos in Your Workout",
                    description: videoDescription
                )
            ),
            WhatsNewItem(
                introducedIn: laterRelease,
                step: OnboardingStep(
                    symbol: "line.3.horizontal.decrease.circle.fill",
                    color: .indigo,
                    title: "Library Filters, Cues & Series",
                    description: "Narrow the Library by category (Push, Pull, Legs, Core, Conditioning, Stretch & Mobility) or with the Filter menu: your equipment, With Video Only, and Show Cues to see form cues right in the list. In Routines, Browse Routines groups routines by series, and Add Entire Series copies a whole set at once."
                )
            ),
            WhatsNewItem(
                introducedIn: laterRelease,
                step: OnboardingStep(
                    symbol: "bell.badge.fill",
                    color: .orange,
                    title: "Plan Day Reminders",
                    description: remindersDescription
                )
            ),
            WhatsNewItem(
                introducedIn: laterRelease,
                step: OnboardingStep(
                    symbol: "icloud.fill",
                    color: .blue,
                    title: "iCloud Sync & Workout History",
                    description: syncDescription
                )
            ),
            WhatsNewItem(
                introducedIn: laterRelease,
                step: OnboardingStep(
                    symbol: "star.fill",
                    color: .yellow,
                    title: "Favorites & My Exercises",
                    description: favoritesDescription
                )
            ),
        ])

        // Tagged 122, the first Xcode Cloud build after 121 (Dec 30), the branch build that had these
        // features but no slides, so internal testers see them too.
        #if os(macOS)
        let click = "click"
        #else
        let click = "tap"
        #endif
        let setTimerRelease = AppRelease(version: [3, 1], build: 122)
        items.append(contentsOf: [
            WhatsNewItem(
                introducedIn: setTimerRelease,
                step: OnboardingStep(
                    symbol: "stopwatch.fill",
                    color: .purple,
                    title: "Set Timer & Untimed Rest",
                    description: "Turn on Count-Up Timer for a rep-based exercise to see how long each set takes. Need a breather? Choose Start Rest at any point and rest as long as you like. Your set waits, and End Rest picks up where you left off."
                )
            ),
            WhatsNewItem(
                introducedIn: setTimerRelease,
                step: OnboardingStep(
                    symbol: "chart.xyaxis.line",
                    color: .blue,
                    title: "Exercise History",
                    description: "See how one exercise has gone over time, with a chart and every set you've logged. During a workout, \(click) Last time, or open an exercise in the Library and choose Your History."
                )
            ),
        ])
        #if os(iOS)
        items.append(
            WhatsNewItem(
                introducedIn: setTimerRelease,
                step: OnboardingStep(
                    symbol: "applewatch",
                    color: .green,
                    title: "Touch Lock on Apple Watch",
                    description: "Training in gloves or wraps? Scroll down on the Watch workout screen and tap Lock. The screen stops scrolling, and its buttons need a press and hold. It stays locked for later workouts until you unlock it."
                )
            )
        )
        #endif

        return items.sorted { $0.introducedIn < $1.introducedIn }
    }

    private static func whatsNewSteps(since release: AppRelease) -> [OnboardingStep] {
        let newItems = whatsNewItems.filter { $0.introducedIn > release }
        let intro = OnboardingStep(
            symbol: "sparkles",
            color: .blue,
            title: "What's New",
            description: release == .baseline
                ? "A lot has changed since version 2.0 — here's a look at everything new."
                : "Here's what's changed since the last version you used."
        )
        return [intro] + newItems.map(\.step)
    }

    var body: some View {
        NavigationStack {
            #if os(macOS)
            // TabView's automatic style injects a native segmented page
            // switcher above the content whose visibility depends on how
            // tall the current page's text is, which shifts the Next button.
            // Switching pages by hand instead avoids that control entirely.
            // The button is then pinned via an overlay rather than sequential
            // VStack layout, because a page's own Spacer-driven centering can
            // still consume a different amount of total height depending on
            // how many lines its description wraps to — an overlay anchors
            // the button to a fixed position regardless of what the page
            // above it does with its space.
            OnboardingPageView(step: steps[currentPage])
                .id(currentPage)
                .transition(.opacity)
                // Reserves room so the overlaid button below never sits on
                // top of a long description.
                .padding(.bottom, 90)
                .frame(width: 480, height: 500)
                .overlay(alignment: .bottom) {
                    actionButton
                        .padding(.horizontal, 32)
                        .padding(.bottom, 32)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(mode == .whatsNew ? "Close" : "Skip") {
                            dismiss()
                        }
                        .foregroundStyle(.secondary)
                    }
                }
            #else
            VStack(spacing: 0) {
                TabView(selection: $currentPage) {
                    ForEach(steps.indices, id: \.self) { index in
                        OnboardingPageView(step: steps[index])
                            .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .always))

                actionButton
                    .padding(.horizontal, 32)
                    .padding(.bottom, 32)
                    .padding(.top, 16)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(mode == .whatsNew ? "Close" : "Skip") {
                        dismiss()
                    }
                    .foregroundStyle(.secondary)
                }
            }
            #endif
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        if currentPage < steps.count - 1 {
            Button {
                withAnimation {
                    currentPage += 1
                }
            } label: {
                Text("Next")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        } else {
            Button {
                dismiss()
            } label: {
                Text(mode == .whatsNew ? "Done" : "Get Started")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }
}

private struct OnboardingPageView: View {
    let step: OnboardingStep

    var body: some View {
        VStack(spacing: 32) {
            Spacer()

            ZStack {
                Circle()
                    .fill(step.color.opacity(0.12))
                    .frame(width: 150, height: 150)

                Image(systemName: step.symbol)
                    .font(.system(size: 70))
                    .foregroundStyle(step.color)
                    .symbolRenderingMode(.hierarchical)
            }

            VStack(spacing: 16) {
                Text(step.title)
                    .font(.title2)
                    .fontWeight(.bold)
                    .multilineTextAlignment(.center)

                Text(step.description)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
            }

            Spacer()
            Spacer()
        }
        .padding(.horizontal, 28)
    }
}

