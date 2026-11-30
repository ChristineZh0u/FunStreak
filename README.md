# Fun Streak

Keep a daily streak with family and friends. SwiftUI, iOS 17+, no third-party packages, no network.

## Run

Open `FunStreak.xcodeproj` in Xcode, pick an iPhone simulator, press Run.

Command line:

```
xcodebuild test -project FunStreak.xcodeproj -scheme FunStreak \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath build
```

## Done (v1)

- Habits: create, edit, delete (name, emoji, daily).
- Big check-in button, current and best streak.
- Streak rules in `StreakCalculator` (local calendar day; a missed day resets; today still open keeps yesterday's streak). Unit tests in `FunStreakTests`.
- Groups: named placeholder members (you are added automatically), one habit per group, leaderboard. Tap a circle to check in for any member (demo).
- Data behind `FunStreakRepository`. v1 uses a JSON file in Application Support.

## Next

- Shared backend (CloudKit): a second `FunStreakRepository`, real members and invites.
- Daily reminder notifications.
- Home screen and lock screen widgets.
- Per-habit schedules (not only daily), app icon, history calendar.

## Sleep habits and the Screen Time check

A habit can be a Sleep habit (bedtime, wake time, phone-use limit of 5, 10 or 15 minutes).
The evening tap means "going to bed". The night is settled after wake time:

- The `DeviceActivityMonitor` extension (`FunStreakMonitor/`) runs from bedtime to wake time.
  If the limit is reached it writes the night's date to the App Group (`group.com.christinezhou.funstreak`).
  At the end of the interval it writes "night ended".
- `SleepSettler` (pure, tested) turns that into pending, passed or failed. Only settled passes count for the streak.
- The app never sees which apps were used, only that the limit was reached.

Needs a real iPhone and a paid Apple Developer team (Family Controls does not run in the Simulator).
Releasing to TestFlight or the App Store needs Apple's Family Controls (Distribution) approval for the app and for the extension.
