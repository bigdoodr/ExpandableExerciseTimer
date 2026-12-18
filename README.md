# Expandable Exercise Timer
A flexible xOS workout timer app that lets you create custom exercise routines with timed or rep-based exercises, configurable rest periods, and audio alerts.
Features

- Custom Exercise Routines - Add, remove, and rearrange exercises to build your perfect workout
- Flexible Exercise Types - Set each exercise as time-based or rep-based
- Configurable Rest Periods - Specify how long to rest after each exercise
- Timer Controls - Pause, resume, or cancel your routine at any time
- Audio Alerts - Get notified with sound when each timer expires
- Screen Wake - Keep your device screen active during workouts
- Import/Export - Save and share your workout routines
- Completion Notifications - Receive a notification when your routine finishes
- Supersets & Timed Supersets - Link exercises into circuits with per-round or whole-chain time budgets
- Set Logging & Progression - Log actual reps and weight; see last time and get "go heavier" suggestions
- 4-Week Plans - Progressive plans built from your goal, days and equipment, or from built-in programs; each session adapts to what you logged
- Workout Preview - See the whole session block by block, with an estimated time, before you start
- Swap / Skip / Add Mid-Workout - Change plans on the fly when equipment is taken
- Plan Day Reminders - An optional notification on each day your plan has a workout, at the time you choose
- iCloud Sync - Optionally keep logged workouts and your plan the same on every iPhone, iPad and Mac, so you pick up where you left off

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
- visionOS 26.2 or later

## Installation
[![Download on the App Store](https://tools.applemediaservices.com/api/badges/download-on-the-app-store/black/en-us?size=250x83)](https://apps.apple.com/us/app/expandableexercisetimer/id6756544631)

## Support
If you encounter any issues or have feature requests, you can leave a review in the App Store, message me on [Mastadon](https://mastodon.social/@bigdoodr), email me at the address below. Or if you have a GitHub account, you can open an issue on this repository.

## Privacy
Expandable Exercise Timer does not transmit any data to the developer or to any third party. There are no accounts, no analytics, and no advertising.

**Health data (HealthKit).** With your permission, the app reads your heart rate, active energy burned, and date of birth (used only to calculate your maximum heart rate for heart-rate-zone display) during a workout. When a workout finishes, it writes that workout session to the Health app. This data is read from and written to Apple Health only — it never leaves your device or your iCloud account, and the developer has no access to it. You can revoke this access at any time in Settings > Privacy & Security > Health.

**Workout routines.** Your custom exercise routines are stored locally on your device using standard iOS storage, and are only included in iCloud/device backups you've configured yourself. They are not sent to the developer or any third party.

**Workout history and plans.** Sets you log (exercise name, reps, weight, timing) and your 4-week plan are kept in files on your device so the app can show "last time", suggest progression and track the plan. You can clear history in Settings.

**iCloud sync (optional, off by default).** If you turn on Sync with iCloud in Settings, your logged workouts and your plan are also saved to your own private iCloud database (Apple CloudKit), so your other devices signed in to the same Apple Account can read them. Only your Apple Account can see that data; the developer has no access to it. Turning sync off stops it; clearing history with sync on clears it on all your devices.

**Reminders.** Plan Day Reminders are scheduled locally on your device. Nothing is sent to a server.

**Watch connectivity.** Data exchanged between the iPhone and Watch apps (timer state, heart rate readings) stays on your paired devices via Apple's WatchConnectivity framework and is never transmitted externally.

## License
MIT

## Contact
bigdoodr@scruggsfam.rocks