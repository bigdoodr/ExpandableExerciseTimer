# Expandable Exercise Timer
A flexible workout timer for iPhone, iPad, Mac and Apple Watch. Build routines with timed or rep-based exercises, link them into supersets, follow a plan that adapts to what you log, and let the timer move you from set to set with rest exactly where you want it.

## Features

- Custom Exercise Routines - Add, remove, and rearrange exercises to build your perfect workout
- Flexible Exercise Types - Set each exercise as time-based or rep-based
- Configurable Rest Periods - Specify how long to rest after each exercise
- Timer Controls - Pause, resume, or cancel your routine at any time
- Count-Up Timer - Optionally time each rep-based set from 0:00 until you mark it complete, set per exercise
- Untimed Rest - Start a rest at any point, for as long as you need, then pick up where you left off
- Supersets & Timed Supersets - Link exercises into circuits with per-round or whole-chain time budgets
- Set Logging & Progression - Log actual reps and weight; see last time and get "go heavier" suggestions
- Training Plans - Progressive plans of 4, 6 or 12 weeks, or any length up to 24, built from your goal, days and equipment, or from built-in programs; each session adapts to what you logged
- Workout Preview - See the whole session block by block, with an estimated time, before you start
- Swap / Skip / Add Mid-Workout - Change plans on the fly when equipment is taken
- Exercise Library - Hundreds of exercises by movement, with demo videos, the muscles worked, the equipment needed and how to do each one; filter by category, equipment or "With Video Only", and add any of them to a workout
- Exercise Videos - Demo videos play on the workout screen behind the countdown; stream them, download them all for offline use, or turn them off in Settings > Videos
- How to Do It - One tap on the workout screen opens the current exercise's instructions under its video, without leaving the countdown
- Name Suggestions - Matching exercises appear as you type; your own exercises are remembered in Settings > My Exercises
- Favorites & My Exercises - Star any exercise in the Library, or one of your own, and pick Favorites to see only those; your own exercises are listed at the top of the Library, ready to add to a workout
- Built-In & Browse Routines - Ready-made routines and series (full-body, push/pull/legs, 5×5, home workouts and more), plus Browse Routines for new ones from the website; Add Entire Series copies a whole set at once
- Timers Tab - Plain countdowns and prompt-based intervals for Tabata, HIIT and stretching
- Apple Watch Companion - Follow the current exercise, rest countdown, what's next and live heart rate from your wrist
- Touch Lock on Apple Watch - For gloves and wraps: the workout screen stops scrolling and only answers to press-and-hold
- Heart Rate Zones & Apple Health - Live heart rate and zones, time in each zone in your summary, and workouts saved to Apple Health
- Exercise History - See one exercise over time: estimated one-rep max, weight, reps or time, with every logged set
- Workout History - Every logged workout in Settings > Workout History; delete any you don't want
- Plan Day Reminders - An optional notification on each day your plan has a workout, at the time you choose
- iCloud Sync - Optionally keep logged workouts and your plan the same on every iPhone, iPad and Mac, so you pick up where you left off
- Siri & Shortcuts - Start a saved routine by name
- Audio Alerts & Notifications - Sounds when each timer ends, optional background audio while the screen is locked, and a notification when your routine finishes
- Screen Wake - Keep your device screen active during workouts
- Import/Export - Save and share your workout routines

## Use Cases

- HIIT (High-Intensity Interval Training)
- Circuit training
- Strength training routines
- Tabata workouts
- CrossFit WODs
- Custom fitness routines

## Requirements

- iOS/iPadOS 18.6 or later
- macOS 15.6 or later
- watchOS 26.2 or later (Apple Watch app)

## Installation
[![Download on the App Store](https://tools.applemediaservices.com/api/badges/download-on-the-app-store/black/en-us?size=250x83)](https://apps.apple.com/us/app/expandableexercisetimer/id6756544631)

## Support
If you encounter any issues or have feature requests, you can leave a review in the App Store, message me on [Mastodon](https://mastodon.social/@bigdoodr), email me at the address below. Or if you have a GitHub account, you can open an issue on this repository.

## Privacy
Expandable Exercise Timer does not send your data to the developer or to any third party. There are no accounts, no analytics, no tracking and no advertising.

**Health data (HealthKit).** With your permission, the app reads your heart rate, active energy burned, and date of birth (used only to calculate your maximum heart rate for heart-rate-zone display) during a workout. When a workout finishes, it writes that workout session to the Health app. This data is read from and written to Apple Health only — it never leaves your device or your iCloud account, and the developer has no access to it. You can revoke this access at any time in Settings > Privacy & Security > Health.

**Workout routines.** Your custom exercise routines are stored locally on your device using standard iOS storage, and are only included in iCloud/device backups you've configured yourself. They are not sent to the developer or any third party.

**Workout history and plans.** Sets you log (exercise name, reps, weight, timing) and your plan are kept in files on your device so the app can show "last time", suggest progression and track the plan. You can clear history in Settings.

**iCloud sync (optional, off by default).** If you turn on Sync with iCloud in Settings, your logged workouts and your plan are also saved to your own private iCloud database (Apple CloudKit), so your other devices signed in to the same Apple Account can read them. Only your Apple Account can see that data; the developer has no access to it. Turning sync off stops it; clearing history with sync on clears it on all your devices.

**Reminders.** Plan Day Reminders are scheduled locally on your device. Nothing is sent to a server.

**Downloads from the developer's website.** The app checks bigdoodr.github.io at most once a day for a newer copy of the shared exercise list and routine file (used by the Library and Browse Routines), and plays or downloads exercise demo videos from the same site. These are ordinary downloads: nothing about you or your workouts is sent with them. The site is hosted on GitHub Pages, which, like any web host, receives your device's IP address with each request ([GitHub's privacy statement](https://docs.github.com/site-policy/privacy-policies/github-general-privacy-statement)). To stop video downloads, set Settings > Videos to Off. The app works offline with the copies built into it.

**Watch connectivity.** Data exchanged between the iPhone and Watch apps (timer state, heart rate readings) stays on your paired devices via Apple's WatchConnectivity framework and is never transmitted externally.

## License
MIT

## Contact
bigdoodr@scruggsfam.rocks