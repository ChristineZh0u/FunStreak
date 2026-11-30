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
