# Shared Streaks: plan (v1, PLAN ONLY, no code written)

Status: draft for the user. Written while another agent edits the repo, so every file/line named here is from the tree at
commit `9a3e58a` plus the work in progress (History and Groups tabs going away, yes/no confirmations being added).
Nothing was built or run. "UNVERIFIED" marks what needs a real device (see §12).

> My 49-day streak is mine. Our 12-day streak is ours.

## 1. Goals and non-goals

**Goals**
1. A person makes a habit (e.g. "Gym Together", 3x a week) and invites others. Each person keeps their own personal
   streak. The group has a separate shared streak: how many periods in a row the group succeeded.
2. Personal streaks and personal bests are never changed, merged or reset by creating, joining or leaving.
3. Replace the people-groups (`FriendGroup`) with shared streaks.
4. Create it from the habit creation flow, using the existing `Schedule` model.
5. Pure domain code outside SwiftUI, like `StreakCalculator` and `GroupStreakRules`. The UI only shows computed state.
6. One look for every screen (the campfire look of Today), built from one small shared style set (§9).

**Non-goals (v1)**
- No leaderboard, rank, medals, "ahead/behind" words. No XP or coins.
- No rule other than "every active participant meets the target". The model leaves room for "at least N" and "group
  total", but they are not built.
- No vacation logic beyond what exists. Breaks and streak saves stay separate concepts (§4.4).
- No public links. No CloudKit Production (D-S1).
- No chat, pokes or reactions.

## 2. What exists today (read from the code)

| Piece | Where | What it gives us |
|---|---|---|
| Personal streaks | `StreakCalculator`, `DayStreak`, `ScheduleStreak` | The only source of personal numbers (D-S8). Not touched. |
| Schedule | `Schedule.swift` | `daily`, `weekdays`, `timesPerPeriod(week/month/year, N)`, `everyNDays`; `periodStart/nextPeriodStart/periodEnd`; `validated()`. |
| Group rules | `GroupStreakRules` | 36 h finalization (`finalGrace`), 3 quiet days (`inactiveAfterDays`), `notCounted` closure for breaks/saves, write-once ledger, flame fold, `ResultMerge`. |
| Exceptions, saves | `ExceptionRules`, `StreakSaves`, `DayResult.saved` | Excused days per habit; saved days; both already feed `notCounted`. |
| Cloud | `GroupSharing`, `CloudKitBackend`, `InMemoryCloud`, `CloudSharingSheet` | Hub zone (owner writes), per-member read-only zones, invite-only `UICloudSharingController`, inbox/hello, leave/remove/hand-off. |
| Today | `TodayViewModel`, `TodayModeling`, `AppModel+Today`, `HeroStreakView`, `TodayHabitCard`, `FamilyStreakCard` | View model computes, views draw. `FamilyStreakCard` is the slot the Shared Streaks cards replace. |

Key gap: `GroupStreakRules` counts one member on one DAY. A shared streak needs one PERIOD (a day, or a week/month/year)
and a target per member. The new code reuses its pieces (result index, finality, inactivity, excuse closure) but
does not extend it, because the old group code is removed (D-S10).

## 3. Domain model (new file group `FunStreak/SharedStreaks/`, no SwiftUI import)

Names follow the existing style (`Membership`, `GroupLink`, `FlameDay`, `GroupStreakRules`).

```swift
/// How a period is judged. Only .allActive is built. Others are future cases (see §3.5).
enum SharedStreakRule: Codable, Hashable { case allActive }      // later: atLeast(Int), groupTotal(Int)

/// What the group does. Edited only by the owner, effective from a later period (D-S3).
struct SharedStreakGoal: Codable, Hashable {
    var name: String            // "Gym Together"
    var emoji: String           // "🏋️"
    var schedule: Schedule      // reuses the personal model. Target lives in .timesPerPeriod(_, N); day types target 1.
    var rule: SharedStreakRule = .allActive
    var startDay: LocalDay      // user-chosen start date
    var effectiveFrom: LocalDay // first period start this version applies to (== period start of startDay for v1)
}

struct SharedStreakMember: Codable, Hashable, Identifiable {
    var memberID: UUID          // same id scheme as Membership.memberID
    var userID: String?         // iCloud user id (nil for me before sharing)
    var name: String
    var habitID: Habit.ID       // ONE personal habit per shared streak (D-S2). Read only; never written by shared code.
    var joinDay: LocalDay       // day the invite was accepted (creator: startDay)
    var leftDay: LocalDay?
    var timeZoneID: String
    var heartbeatDays: Set<LocalDay> = []
    var id: UUID { memberID }
}

struct SharedStreak: Identifiable, Codable, Hashable {
    var id: UUID
    var goals: [SharedStreakGoal]        // versions, sorted by effectiveFrom. Never edited in place.
    var members: [SharedStreakMember]    // join order (D-S9)
    var ledger: [SharedPeriodRecord]     // write-once finished periods
    var createdDay: LocalDay
    var remote: RemoteGroup?             // reuse the existing cloud bookkeeping struct
    func goal(at periodStart: LocalDay) -> SharedStreakGoal
}

/// One calendar slot the group is judged on.
struct SharedStreakPeriod: Hashable { var start: LocalDay; var end: LocalDay; var target: Int }
```

Output types (all pure values, `Equatable`):

```swift
enum MemberPeriodState: Equatable {
    case joining(activeFrom: LocalDay)  // joined mid-period; not required yet (UI word: "Joining")
    case active
    case excused                        // break or save covers this member (D-S5)
    case inactive                       // 3 quiet days (D-S6). Not required
    case left                           // left before this period
}
struct SharedStreakProgress: Equatable {   // one member, one period
    var memberID: UUID
    var done: Int; var target: Int
    var state: MemberPeriodState
    var met: Bool                          // done >= target (after excused-day discount)
}
enum PeriodOutcome: Equatable { case waiting, open, succeeded, broken, paused }
struct PeriodEvaluation: Equatable {
    var period: SharedStreakPeriod
    var outcome: PeriodOutcome
    var isFinal: Bool
    var progress: [SharedStreakProgress]   // join order
}
struct SharedPeriodRecord: Codable, Hashable {   // like FlameDay: write-once
    var periodStart: LocalDay
    var outcome: FinalOutcome                   // succeeded | broken | paused | waiting
    var requiredMembers: Int
}
enum SharedStreakState: Equatable {
    case waiting(needed: Int)        // fewer than 2 active people (D-S4, D-S7)
    case active
    case paused                      // current period excused for everyone who counts
    case broken(lost: Int)           // last final period failed; next period starts a new run
}
struct SharedStreakStatus: Equatable {
    var state: SharedStreakState
    var current: Int                 // ledger fold, +1 when the open period is already met (provisional)
    var best: Int
    var currentPeriod: PeriodEvaluation?
    var waitingOn: [UUID]            // members not settled yet on the first non-final period
}
```

### 3.1 Pure functions (`struct SharedStreakRules`, same fields as `GroupStreakRules`)

```swift
struct SharedStreakRules {
    var finalGrace: TimeInterval = 36 * 3600     // D-S6
    var inactiveAfterDays = 3                    // D-S6
    var firstWeekday = Calendar.current.firstWeekday
    var excused: (UUID, Habit.ID, LocalDay) -> Bool = { _,_,_ in false }  // break (approved) -> same source as notCounted
    var saved:   (UUID, Habit.ID, LocalDay) -> Bool = { _,_,_ in false }  // streak save

    // Period math (§4)
    func period(containing day: LocalDay, goal: SharedStreakGoal) -> SharedStreakPeriod?   // nil on a non-due day
    func periods(goal: SharedStreakGoal, from: LocalDay, through: LocalDay) -> [SharedStreakPeriod]
    func nextPeriod(after: SharedStreakPeriod, goal: SharedStreakGoal) -> SharedStreakPeriod

    // Membership timing (§5)
    func activeFrom(_ m: SharedStreakMember, in s: SharedStreak) -> LocalDay   // first period start > joinDay (creator: >= startDay)
    func memberState(_ m: SharedStreakMember, in s: SharedStreak, period: SharedStreakPeriod,
                     results: [GroupStreakRules.Key: DayResult]) -> MemberPeriodState
    func progress(_ m: SharedStreakMember, in s: SharedStreak, period: SharedStreakPeriod,
                  results: [GroupStreakRules.Key: DayResult]) -> SharedStreakProgress

    // Judging (§5)
    func evaluate(_ s: SharedStreak, period: SharedStreakPeriod,
                  results: [GroupStreakRules.Key: DayResult], now: Date) -> PeriodEvaluation
    func extendLedger(_ s: SharedStreak, results: [GroupStreakRules.Key: DayResult],
                      now: Date, today: LocalDay) -> [SharedPeriodRecord]      // write-once, stops at first non-final
    static func fold(_ ledger: [SharedPeriodRecord]) -> (current: Int, best: Int)
    func status(_ s: SharedStreak, results: [GroupStreakRules.Key: DayResult], now: Date, today: LocalDay) -> SharedStreakStatus

    // Completion (§7)
    func completion(before: SharedStreakStatus, after: SharedStreakStatus) -> SharedCompletion?
}
enum SharedCompletion: Equatable { case periodMet(streak: Int, unit: TodayViewModel.Unit, newBest: Bool, myBefore: Int, target: Int) }
```

`results` reuses `GroupStreakRules.index(_:)` so `ResultMerge` and the 36 h rule behave the same as today. A member's
"done" for a period = number of days in the period with a successful `DayResult` for `member.habitID`, counted with the
same rule as `ScheduleStreak.countInPeriod`. Sleep habits are not allowed in v1 (their pass/fail comes from Screen Time
and settles late); see open question Q5.

### 3.2 Personal data is read only
The shared code takes `DayResult`s and excused/saved closures in, and returns values out. It has no write path to
`Habit`, check-ins, `saveBalance`, or the personal best. Leaving or joining touches only `SharedStreak.members` and
`SharedStreak.ledger`. This is the guarantee behind D-S8 and is pinned by a test (§10, T-PERSONAL).

### 3.3 Where it lives in `AppData`
`AppData.sharedStreaks: [SharedStreak]` (decodes to `[]` when absent). `groups` stays decodable for one release only to
run the migration (§8), then is ignored. A shared streak stores no personal numbers.

### 3.4 Habit link (D-S2)
A member links ONE compatible habit: `habit.schedule == goal.schedule` and `!habit.sleep`, or the app creates a new
habit with the goal's name, emoji and schedule. Compatibility is a pure function
`SharedStreakRules.isCompatible(_ habit: Habit, _ goal: SharedStreakGoal) -> Bool`. Changing the personal habit's
schedule later does not change the shared goal; the shared code reads check-ins only, so a mismatch just means that
person's progress keeps counting check-ins by the GOAL's period (the habit editor warns: "This habit is part of
Gym Together").

### 3.5 Room for other rules
Judging goes through one function, `SharedStreakRules.isMet(rule:, active:[SharedStreakProgress]) -> Bool`.
`.allActive` is `active.allSatisfy(\.met)`. Adding `.atLeast(n)` or `.groupTotal(t)` is a new case and a new branch
there; nothing else changes (progress already carries `done` and `target`). A rule from a newer phone that this
build cannot decode makes the goal "unsupported": the card shows "Update the app", the ledger is not extended.
The "5/6 workouts" line on a card is a presentation sum of `done` over active members; it is NOT a rule.

## 4. Period math per schedule

A "period" is the slot the group is judged on. Each person's target inside it is the goal's target.

| Schedule | Period | Per-person target | Period start / end | Counts in |
|---|---|---|---|---|
| `daily` | one day | 1 | `[d, d]` | days |
| `weekdays(set)` | one DUE weekday; non-due days are not periods | 1 | `[d, d]` for each due `d` | days (due days) |
| `everyNDays(n, start)` | one due day `start + k*n` | 1 | `[d, d]` | days |
| `timesPerPeriod(.week, N)` | calendar week (user's first weekday) | N (1...6) | `Schedule.periodStart/End(.week)` | weeks |
| `timesPerPeriod(.month, N)` | calendar month | N (1...28) | `periodStart/End(.month)` (28..31 days, leap Feb) | months |
| `timesPerPeriod(.year, N)` | calendar year | N (1...365) | `periodStart/End(.year)` | years |

Rules:
- All boundaries are `LocalDay` dates (no times), so DST never shifts a period. Everyone in a shared streak uses the
  SAME dates; each person's check-in day is their own local day (as today).
- The week boundary uses the OWNER's first weekday, stored in the goal (a new `firstWeekday: Int` on the goal version).
  Today `GroupStreakRules.firstWeekday` is "the group judges all members by one calendar"; same idea. Without this, two
  phones with different locales would disagree on the week.
- Bonus check-ins past the target count once (as `periodMet`). A check-in on a non-due day (weekdays/every-N) does
  not count.
- An excused day inside a period-based period lowers that person's target by one, never below 1 (as `periodMet`). A
  saved day or a break that covers every day of the period makes the person `excused` for that period (§5, D-S5).
  For day types the excused day IS the period, so the person is `excused`.
- A period is FINAL when every counted member is settled, or `end of the period in the latest counted member's time
  zone + 36 h` has passed (D-S6, same as `memberDay`).
- Period of a mid-period goal edit (D-S3): the version with the greatest `effectiveFrom <= periodStart` applies; the
  owner can only choose `effectiveFrom` = the next period start.

### 4.1 Examples
- `Gym Together`, 3x/week, week Mon-Sun. Week 9: Christine 2/3, friend 3/3 -> `open`; Christine checks in -> `succeeded`
  (provisional), final at Sun 24:00 + 36 h or when both settle.
- `Read` daily. Day 5: Christine done, friend not by end of day -> final after 36 h -> `broken`, Together -> 0.
- `weekdays {Mon, Wed, Fri}`. Tuesday has no period; the streak neither grows nor breaks.

### 4.2 Streak units
Day types: "N days together". Weekly: "N weeks together". Monthly/yearly likewise. Reuse `TodayViewModel.Unit`.

### 4.3 What the fold does
Final outcomes: `succeeded` = +1. `broken` = reset to 0. `paused` and `waiting` = no change (neither break nor extend).
`best` = largest run seen in the ledger (never lowered; goal edits do not lower it).

### 4.4 Breaks and saves (kept separate, structure only)
- Planned break (`StreakException`, approved) and streak save (`DayResult.saved`) both reach `SharedStreakRules` only
  through the two closures `excused` and `saved`. They are the same sources `GroupStreakRules.notCounted` uses today.
- Both yield `MemberPeriodState.excused` for the period (D-S5). The UI shows the ice flame, as now.
- No new vacation rule, no group approval for a break in a shared streak in v1 (a member's own approved break is
  published as an `exception` record, as today).
- Note: today a personal save covers a whole missed period for the PERSONAL streak. In a shared streak a save only
  excuses that person; it does not make them "succeed".

## 5. State machine

### 5.1 Member in one period (`MemberPeriodState`)
```
invited -> (accepts, joinDay = d)
   period containing d:         joining(activeFrom: next period start > d)     // not required
   next full period onward:     active
active --break/save covers period--> excused           // not required, not failed
active --3 quiet days (no heartbeat)--> inactive       // not required (D-S6)
active --leftDay set--> left (from the period containing leftDay on)
```
- `activeFrom(member)` (CHANGED, user decision after build 90): a joiner counts from the SAME day they join, in the period that CONTAINS the join day (weekly/monthly joiners count in the current week/month; a non-due weekday waits for the next due day), never earlier than the creator's first period. If the owner says Yes after that period ended, the join day becomes the owner's day, so a finished period is never rewritten. Old rule, for history: first period whose `start > joinDay` ("from the next full period"). For the creator it is the
  first period with `start >= goal.startDay`. This matches the old rule "a link counts from the first full day after
  linking". (Q2 asks whether a join exactly on a period's first day should count.)
- Leaving: the leaver is `left` for the period that contains `leftDay` and after. Periods that ended before stay judged
  as they were (the ledger is write-once). The old code counted the leave day only if done; here the whole leave period is
  skipped for the leaver. Simpler, and says the same thing to everyone.

### 5.2 Period outcome (`PeriodOutcome`)
Let `required` = members whose state is `active`. Let `counted` = `required` (excused and inactive are not required).
1. Fewer than 2 members belong to the period (state `active`, `excused` or `inactive`; not `joining`, not `left`)
   -> `waiting`. Nothing is counted; the period is not part of the shared streak. (D-S4, D-S7.)
2. Else if `counted` is empty (everyone excused or inactive) -> `paused`.
3. Else if any counted member's period is not final and not yet met -> `open`.
4. Else if all counted members are `met` -> `succeeded`; otherwise (final and someone missed) -> `broken`.

D-S5 says "if no non-excused member succeeded, the period is paused". I read this as: when nobody counts, it is
paused; if at least one person counts, all who count must meet it, otherwise a person's miss would be hidden by a
friend's break. This reading is Q1 for the user.

### 5.3 Whole shared streak (`SharedStreakState`)
```
                   >=2 people belong to the period
   waiting  ------------------------------------------>  active
      ^                                                    |  |  \
      |   <2 people (someone left / not yet active)        |  |   \ everyone excused
      +----------------------------------------------------+  |    v
                                                              |  paused --(next period)--> active
                          last final period broken            v
                                                          broken(lost: n) --(next period starts)--> active (current = 0)
```
- `waiting` keeps the number: Together stays "12 weeks" but reads "Waiting for a friend" until 2 can take part.
- `broken` is shown for the period right after the break ("Lost a 12 week run. New week, new start."), then the next
  period is plain `active` with a current of 0. Best stays.
- A streak never "ends" by itself. It stops only when the owner ends it, or the last remaining person leaves (then it is
  history only).

### 5.4 Leaving
- A member can leave from the detail screen (yes/no confirm). Their personal habit and personal history are untouched.
- Historical shared data stays: the ledger and past period results remain on every phone. Their per-period progress for
  past periods stays visible in the detail ("Past weeks") as read-only history, with "left" marked.
- The shared streak continues with the remaining members while at least 2 are active; with 1 left it shows
  `waiting` (D-S7) and keeps the number. If they invite someone new, it continues from the new person's first full period.
- The owner leaving: hand-off exactly as today (oldest remaining member rebuilds the hub, `OwnerSuccession`). Goal is in
  the hub, so the successor writes the same goal versions from their copy.
- Removing another person: owner only, same cloud path as today, same yes/no confirm.

## 6. CloudKit and storage changes

Reuse (D-S1): one hub zone per shared streak (owner writes), one read-only member zone per person, invite-only
`UICloudSharingController` (`availablePermissions = [.allowPrivate, .allowReadOnly]`), inbox + hello, roster, removal
receipts, 36 h and heartbeat records. Still one record type `FSRecord`, so no new CloudKit schema and nothing to deploy
to Production (a new `kind` is only a new string value).

| Record kind | Zone | Writer | Change |
|---|---|---|---|
| `group` (`GroupInfo`) | hub | owner | Add optional `goal: SharedGoalPayload?` (name, emoji, schedule, startDay, firstWeekday, rule tag). Old `SuggestedGoal` stays decodable. |
| `sharedGoal` (new) | hub | owner | One record per goal version: `effectiveFrom`, fields as the goal. Older phones skip the unknown kind. Owner-only edits are enforced by `lastModifiedBy == owner` (same check as `honorsResult`). |
| `link` (`LinkPayload`) | member zone | member | Same. It names the member's one habit; gains `sharedStreakID`. `schedule` validated by `Schedule.validated()`. |
| `result`, `heartbeat`, `exception`, `memberCard` | member zone | member | Unchanged. |
| `flameDay` | hub | owner | Reused as the period record: `periodStart` replaces `day`, plus `outcome`. New kind name `periodRecord` to avoid mixing; late joiners read it to get history without every old result. |
| `roster`, `hello`, `end`, `handoff`, `hubAnnounce`, `removalAck` | as today | as today | Unchanged. |

All numbers a phone shows come from `SharedStreakRules` on that phone, from the same inputs; the owner's `periodRecord`
is only a cache for people who join later. Conflict rule: if two phones disagree on a final period, the owner's record
wins, else the lowest user ID (D10 carried over). Payloads from other people are cleaned and clamped like today
(`Limits.clean`, `Schedule.validated()`, target 1...max, plausible days); a forged goal or period record is tested.

Limits: keep 20 people per shared streak (existing cap); Q6 asks if a smaller number is better for a weekly goal.

### 6.1 Migration from people-groups (D-S10)
1. On the first launch of the new version, before anything is removed, write `groups-backup-<date>.json` (all
   `FriendGroup`s, members, links, ledgers, and other people's results) to Application Support/Backups and show
   "Your old groups were saved to a file" with a Share/Export button. This step is local and reversible.
2. Local-only (demo/pretend) groups: dropped after the backup.
3. Real cloud groups: show ONE sheet: "Groups are now Shared Streaks. Save a copy and leave your old groups?" with Yes/No
   (matches the new destructive-confirm style). Only on Yes does the app `leaveCloud` (members) or delete the hub (owner;
   this removes the group for other people, so the sheet says so in one line). No: groups stay hidden, untouched in the
   cloud, and the sheet returns next launch.
4. Nothing is auto-converted into shared streaks (their goals have no schedule/target). A person can recreate one.
5. `AppData.groups` decodes for one more release, then is removed. `RemoteGroup.doorZone(s)` legacy cleanup is kept.

## 7. UI screens (all use the shared style set of §9)

App has two tabs: Today and Settings. Everything else is pushed or sheeted from Today.

1. **Today** (order fixed): campfire header, personal hero (current streak + personal best, unchanged and most
   prominent), TODAY habits, **SHARED STREAKS** section. `FamilyStreakCard` is replaced by `SharedStreakCard`.
   - Card: `🏋️ Gym Together`, `🔥 12 weeks together`, one line per person "Christine 2/3", "friend 3/3" (join order,
     mine first, no sorting by progress), and the sum "5/6 workouts". A `Joining` person shows "Joining" instead of a
     count. A `waiting` card says "Waiting for a friend to join". No medals, no "behind".
   - D-S9: mine first, then join order, max 3 and "See all" (pushes a list screen, since the Groups tab is gone).
   - Empty state: "Do it together. Invite a friend to a habit." with a button into the create flow. No fake people.
2. **Create Shared Streak** inside the habit editor (`HabitEditor`): a Section "Do this with others" with a switch
   "Create Shared Streak". When on: name, emoji (existing picker), Repeat row (existing `SchedulePickerView`, target
   included), start date (new row, default today), "Use my habit" picker (compatible habits, or "New habit" default
   per D-S2), and an "Invite people" row that opens the Apple sharing sheet after Save. Same screen, same validation
   (`HabitEditorState` gets the new fields; its tests grow). Owner-only edit later (name/emoji/target), applying from the
   next period; the row says "Starts next week".
3. **Join**: tap the invite link (`userDidAcceptCloudKitShareWith`, as now) -> a cream sheet "Join Gym Together?" showing
   goal, who is in it, and "Use my habit: Gym" / "Create a new habit". The pasted-link field stays out (invite-only).
4. **Shared streak detail** (push from a card). Four labelled blocks, always in this order:
   1. **Together**: big number + unit, best, state line (waiting/paused/broken), "Goal: 3 workouts / week - 8 weeks together".
   2. **My streak**: my personal streak (from `StreakCalculator`), labelled "Your own streak".
   3. **My progress**: "2/3 this week" with dots, the check-in button (same as the Today card).
   4. **Others**: each person: name, their personal streak, progress this period, state tag (`Joining`, `Excused`, `Away`).
      Then "Past weeks" (compact list of periods and outcomes, the History tab's job for shared streaks) and actions:
      Invite (owner), Edit goal (owner), Leave (yes/no confirm), End (owner, yes/no confirm).
5. **Completion banner** (D-S11): on the check-in that completes the period, a banner on Today and detail:
   `2/3 -> 3/3 [x]   🔥 Week 9 Together`. A new shared best uses a stronger look (bigger flame, "New shared best: 9
   weeks", one stronger haptic). Reduce Motion: no animation, same text. Only the LAST check-in that completes it fires;
   undo removes the banner. No XP/coins. Personal-best and shared-best banners are separate.
6. **Leave / remove / end**: yes/no confirmations matching the ones being added now; wording says "Your own streak
   and history stay."
7. Unchanged but restyled (§9): habit detail, Plan a break, missed-day sheet, Settings, emoji picker, calendar.
   The old Groups screens (`GroupsView`, `GroupActions`) are deleted after migration. The calendar (`HistoryMonthView`)
   is opened from the Today header, since the History tab is going.

Text goes through `tr()` in en and zh-Hans, with plurals ("1 week" / "N weeks"), like `LocalizationTests` expects.

## 8. Today view model changes
`TodayModeling` gains `sharedStreaks() -> [SharedStreak]`, `sharedStatus(_:) -> SharedStreakStatus`, `personalStreak(of:)`.
`TodayViewModel` gains `SharedCard` (title, emoji, headline, member lines, total line, state) replacing `FamilyCard` /
`FamilyNumbers`, and a `Completion` hook that diffs `before/after` status. Views only render these values. `AppModel+Today`
builds the results index and calls `SharedStreakRules`.

## 9. UI consistency: one look on every screen

The user's rule: every screen uses the campfire look of Today.

### 9.1 What is shared (the "campfire look")
| Part | Today's value (from `TodayView`, `TodayHabitCard`, assets) |
|---|---|
| Colors | `PageBackground`, `Cream` (sheet), `CreamRow` (rows), `DoneRow`, `WarmBrown` (text), `WarmSecondary` (secondary text), `WarmGreen` (graphics), `WarmGreenText` (buttons/tint), `FlameOrange`. All have dark variants. |
| Fonts | System font with Dynamic Type styles: title2 bold (greeting), callout, subheadline medium; numbers outlined in the hero. No custom font. |
| Card | Cream fill, rounded rectangle, small shadow-free; rows `CreamRow`; done rows `DoneRow`. |
| Corner radius | Today uses 10, 12, 18, 24, 28 (and 8 in the calendar). |
| Spacing | 4 pt grid (pixel scene on 4 pt). |
| Header | Full-bleed `CampfireScene` + greeting; other screens use plain navigation titles. |
| Buttons | Rounded squares/capsules with `WarmGreenText` + white text; checkbox style on cards. |
| Empty state | Emoji + short title + one button ("Start your first streak"). |
| Light/dark | Dark mode forces night scene; every color asset has a dark variant. |

### 9.2 Audit: which screens differ now
Method: counted the campfire tokens (`Cream`, `WarmBrown`, `WarmSecondary`) and system styling (`Form`/`List`, system
colors like `.green`, `.red`, `.secondary`, `Color.accentColor`, `cornerRadius` values) per file. Visual check on a device
is UNVERIFIED (the simulator is not available now).

| Screen (file) | Campfire tokens | Looks like |
|---|---|---|
| Today (`TodayView`, `TodayHabitCard`, `HeroStreakView`, `FamilyStreakCard`) | yes | campfire (reference) |
| Calendar (`HistoryMonthView`) | yes (9 hits, radius 8) | campfire, but its own radius |
| Habit detail / editor / Repeat picker (`HabitsView`: `HabitDetailView`, `HabitEditor`, `SchedulePickerView`) | none; `Form`, 10 system-color hits | stock iOS Form |
| Plan a break / upcoming breaks (`BreaksViews`, `PlanBreakSheet` in `HabitsView`) | none; `Form`, 8 system hits | stock iOS Form |
| Missed-day sheet (`MissedDaySheet`) | none; `Form`, 5 system hits (the §20 note "cream sheet" is not in the code) | stock iOS |
| Settings (`SettingsView`, `SleepSettingsSection`, `SavesRowView`) | none; `Form`/`List` | stock iOS Form |
| Emoji picker (`EmojiPickerView`) | none; radius 10 | stock |
| Groups (`GroupsView`) | none; `Form`, 12 system hits | stock; deleted by this plan |
| Sharing sheet (`CloudSharingSheet`) | Apple's controller | cannot be styled (system) |
| Alerts/confirmation dialogs | system `alert`/`confirmationDialog` | system; keep, but reuse the same wording tone |

Result: only Today and the calendar are campfire. All pages reached from "+", card taps, the calendar's links and
Settings are stock Forms. Radii in use: 8, 10, 12, 18, 24, 28 (six values for one look).

### 9.3 Fix: one small shared style set, not per-screen tweaks
New file `FunStreak/Theme.swift` plus `FunStreak/CampfireStyle.swift`:
- `enum Theme`: color tokens (`Theme.page`, `.card`, `.row`, `.text`, `.textSecondary`, `.accent`, `.good`, `.warn`) that
  wrap the existing asset names; `Theme.Radius { chip = 10, card = 18, sheet = 28 }` (the six radii collapse to three);
  `Theme.Space { xs 4, s 8, m 12, l 16, xl 24 }`; `Theme.Font` roles (`title`, `headline`, `body`, `caption`,
  `number`) mapped to Dynamic Type styles.
- `CampfireCard` (container view), `CampfireButtonStyle` (`.primary`, `.secondary`, `.destructive`),
  `CampfireEmptyState`, `SheetHeader`.
- View modifiers that restyle existing Forms in place: `.campfireScreen()` (page background, `scrollContentBackground(.hidden)`,
  tint, nav bar) and `.campfireRow()` (`listRowBackground(CreamRow)`). Forms stay forms, so behavior and UI tests
  keep working; only look changes.
- New asset colors only if a token is missing (`danger` red with dark variant, checked for 4.5:1 text contrast like the
  existing ones).
- Light/dark: each token has a dark variant; a unit test reads the token list and fails when a colorset lacks a dark entry.

### 9.4 Rule for new screens
Shared Streaks screens (create, join, detail, banner, empty states) are built on `Theme` from the first commit, so they
are the reference and the old screens catch up to them (M2 and M6, §10).

### 9.5 Verification
- Unit: token completeness (every `Theme` color exists in assets with a dark variant), radius set is exactly the three values.
- UI test (cheap, runs later): open each screen and assert one accessibility identifier `campfire.screen` exists, so a new
  screen cannot ship unstyled.
- Manual device pass (UNVERIFIED until run): every screen in light, dark, largest Dynamic Type, Reduce Motion.

## 10. Milestones and tests

Order keeps the app working after each step. No step needs a simulator for the domain tests (they are plain XCTest on pure
types). Running them is for later, when the Mac is free.

**M1 Domain core (pure).** `SharedStreaks/` types and `SharedStreakRules`: period math, `activeFrom`, member states,
evaluate, ledger, fold, status, `isMet` seam.
Tests (`SharedStreakRulesTests`, `SharedPeriodMathTests`):
- Period math per schedule: daily, weekdays (non-due day has no period), every-N (start offset), weekly with first
  weekday Sun and Mon, month lengths 28/29/30/31 (leap Feb), year, DST change week, month/year boundary.
- T-37: Christine personal 37 days (via `StreakCalculator`), creates daily "Read Together" starting tomorrow, friend joins
  today. Today: `waiting`, Together 0. Tomorrow both check in: Christine 38, friend 1, Together 1.
- T-MIDJOIN: weekly 3x; friend joins Wednesday of week W. Week W: friend `joining`, week W is `waiting` (1 person
  belongs), no count. Week W+1: friend `active`; both 3/3 -> Together 1. Existing 2/3 progress in week W is shown.
- T-LEAVE: 3 people, one leaves mid-period: the leaver is `left` for that period; the 2 left continue and the streak
  keeps counting; second leaves -> `waiting`, number kept; a new person joins -> continues from their first full period;
  history periods unchanged.
- T-EXCUSE: break covering the period -> `excused`, not required; all excused -> `paused` (number unchanged); save
  excuses one person but does not make them succeed; partial excused day lowers the target by 1 (not below 1); a miss by
  a counted person with a friend excused -> `broken` (see Q1).
- T-WAIT: creator alone, invited-not-accepted, accepted-but-joining, all `waiting`; nothing counts, no break.
- T-BREAK: one active misses after 36 h -> `broken`, current 0, best kept; next period starts clean.
- T-BEST: best rises only on a longer run; a break does not lower it; a goal edit does not lower it.
- T-INACTIVE: 3 quiet days makes a member `inactive` (not required) as in `GroupStreakRulesTests`.
- T-FINAL: period final by settle vs by 36 h in the latest time zone; late result merges via `ResultMerge`.
- T-RULESEAM: `isMet` with `.allActive` equals "all active met"; an undecodable future rule yields "unsupported", not success.
- T-PERSONAL: for a set of habits, `StreakCalculator` current/best before and after create, join, leave, break, owner
  hand-off and ledger changes are identical (personal streak and personal best never change).

**M2 Style set + local shared streak.** `Theme`, `CampfireStyle`; `AppData.sharedStreaks`; create flow in `HabitEditor`
(`HabitEditorState` fields); `TodayViewModel`/`TodayModeling` shared cards; detail screen; completion diff. Cloud is a
stub (local only, creator alone shows `waiting`).
Tests: `HabitEditorStateTests` (new fields, validation: name, schedule target limits, start date), `TodayViewModelTests`
(card order mine-first then join order, max 3, no sorting by progress, "Joining" line, totals "5/6", empty state),
`SharedCompletionTests` (2/3 -> 3/3 fires once on the completing check-in; undo clears; new shared best flag; no banner
on a non-completing check-in), `AppDataTests` (old file without `sharedStreaks` loads), `ThemeTests` (§9.5), `LocalizationTests`
(new keys in en + zh-Hans, plurals).

**M3 Cloud: invite, join, sync.** `SharedGoalPayload`/`sharedGoal`/`periodRecord` kinds; `GroupSharing` creates a hub from
a goal; accept -> join sheet -> link habit; heartbeat/result/exception reuse. Goal edits by owner only.
Tests on `InMemoryCloud` (`SharedStreakSyncTests`, patterned on `InviteJoinTests`): invite -> accept -> both phones show
the same status; forged goal/period record from a non-owner ignored; payload clamp (huge target, bad period, empty
weekdays); late joiner reads the period records; owner goal edit takes effect next period on both phones; same result on two
phones (determinism); removal and leave through the hub.

**M4 Leave, remove, end, hand-off, confirmations.** Wire the yes/no confirms; leave keeps ledger and history; hand-off
keeps the goal versions.
Tests: `SharedLeavingTests` (leave keeps personal habit and history; remaining continue; 1 left -> waiting; owner leave ->
successor writes the same goal; remove needs owner; end marks read-only history).

**M5 Migration and removal of people-groups.** Backup file, one confirm sheet, `leaveCloud`, delete `GroupsView`,
`GroupActions`, `FamilyStreakCard`, `GroupStreakRules` (and its tests) once nothing uses them.
Tests: `GroupMigrationTests` (backup file contains all groups and decodes back; declined confirm leaves cloud untouched;
local groups dropped; personal results untouched; second launch does nothing).

**M6 UI consistency retrofit.** Apply `.campfireScreen()/.campfireRow()` and `CampfireButtonStyle` to habit detail/editor,
Repeat picker, Plan a break, missed-day sheet, Settings, emoji picker, calendar; collapse radii; empty states; alerts text.
Tests: `ThemeTests`, the one-identifier UI test per screen, existing UI tests still pass (Forms are unchanged in structure).

**M7 Device pass (UNVERIFIED items, §12).** Two phones, TestFlight (Development CloudKit, never Production): the §12
checks, the dark/large-text pass, a week-boundary check.

## 11. Risks
1. Two phones must agree on the same period boundaries and finality; mitigated by dates (not times), one stored first
   weekday, and the owner's `periodRecord`. Slow phones can show a period `open` for up to 36 h.
2. A late or lost `exception`/`saved` record can flip `excused` vs `broken`; same limit as today (answers to exceptions
   are local, plan §14.3).
3. Deleting a hub in migration removes a group for other people; guarded by backup + yes/no, see Q4.
4. Owner offline: goal edits and invites wait for the owner's phone (as today).
5. Owner-only goal edits rely on `lastModifiedBy == owner`; same trust model as results (U4).
6. Three radii and new tokens touch many files; behavior stays, but screenshots will all change at once. Done in one
   small step (M6), after the domain work.

## 12. UNVERIFIED (needs a device)
Added to `docs/UNVERIFIED.md` when built (numbers continue after U34):
- U35: a second `sharedGoal` record in the hub reaches read-only members through CKSyncEngine within the same time as
  `group` today.
- U36: an invitee can accept a hub that carries a `sharedGoal`, and a read-only participant cannot write one (`permissionFailure`).
- U37: the goal's stored first weekday gives the same week on two phones with different regions.
- U38: heartbeat/inactivity (3 days) works for a weekly goal without false "inactive" on a quiet week.
- U39: after a person leaves, the remaining phones keep the ledger and show `waiting` without a destructive inference
  (D11 two-sync rule).
- U40: `UICloudSharingController` can add people AFTER creation to the same hub, for the Invite button on the detail screen.
- Visual: the campfire look on every restyled screen in light/dark/Dynamic Type/Reduce Motion; the completion banner and haptics.
Everything above U35 inherits the existing U-list (U1-U34): none of them has run on a real device either.

## 13. Open questions for the user (real product choices only)
- **Q1 Excuse reading.** If Anna has a break and Ben misses, is the period `broken` (my reading) or `paused` (the
  literal text of D-S5)? Recommendation: broken, otherwise one friend's break hides another's miss.
- **Q2 Joining on day one.** If someone joins on the FIRST day of a week, do they start this week or next? Today's rule
  is "next full period" (start after the join day). Recommendation: keep next period, one rule, no special cases.
- **Q3 Habit match.** Must a joiner's existing habit have exactly the same schedule as the goal (my plan), or may
  they use any habit and let the goal's period decide? Recommendation: exact match or a new habit.
- **Q4 Old real groups.** On upgrade, may the app leave old cloud groups and delete the owner's hubs after a backup and a
  Yes? Or keep them hidden and untouched until the user deletes them? Recommendation: ask once with Yes/No as planned.
- **Q5 Sleep habits.** Allow sleep (Screen Time) habits in a shared streak? They settle late and need the same latest
  bedtime. Recommendation: not in v1.
- **Q6 Size.** Keep 20 people per shared streak, or cap lower (e.g. 6) so "everyone must meet it" stays fair?
  Recommendation: 8.
- **Q7 Rejoin.** After leaving, can a person be invited back and keep the old shared history? Recommendation: yes, as a
  new membership starting at the next full period; old history stays.

## 14. Not decided here / assumptions
- Assumed the Groups and History tabs are gone when this ships; "See all" and "Past weeks" cover their shared-streak jobs.
- Assumed another agent's yes/no confirmation component can be reused for leave/remove/end.
- No new dependency. No change to `StreakCalculator`, `Schedule` (only the new `firstWeekday` on the goal), or
  `StreakSaves`.

## 15. v2: decisions after the review (these override §1-§14 where they differ)

All 24 findings of `SHARED_STREAKS_PLAN_REVIEW.md` are accepted. The numbers match the review.

| # | Decision |
|---|---|
| 1 | **M0 first:** `GroupStreakRules.Key`, `index` and `ResultMerge`, plus the 36 h and 3-day constants, move to a neutral `ResultIndex.swift` (`ResultIndex.Key`, `ResultIndex.index`, `ResultIndex.finalGrace`, `ResultIndex.inactiveAfterDays`). `GroupStreakRules` keeps thin aliases until M5b deletes it. Its finality and inactivity cases are ported to `SharedStreakRulesTests` before M5b. |
| 2 | **Two layers.** The local ledger is a cache. The owner's `periodRecord` is the authority and replaces a local entry. A save or break changes a period only while that period is not final; once final, only the owner's record changes it. Tests: late save before final, late save after final (ignored), owner record overrides a local entry. |
| 3 | **Rejoin = new membership.** A person who comes back gets a fresh `memberID`; the old row stays with its `leftDay`. Cards and detail show one person once (matched by `userID`, the newest row). |
| 4 | **`joinDay` is written once,** from the joiner's `hello` (the joiner's local day of acceptance, with their time zone). The owner copies it into the roster unchanged and never rewrites it. Test: an owner who syncs two days late leaves `joinDay` and `activeFrom` unchanged. |
| 5 | **No early finalization.** A period is final only after `end + 36 h` (latest member zone), or when every counted member has `settled` results for every day of the period AND `now >= end`. An undo before that is honored. Test: 3/3 on Tuesday, undo on Wednesday: still open. |
| 6 | **Schedule is frozen after creation** (this replaces D-S3's schedule edit). The owner may edit only name, emoji and target; a target change applies from the next period start. One start rule for everyone: active from the first period that starts after the join day; the creator from the first period starting on or after `startDay`. The start row shows the resolved date. |
| 7 | **Quiet for multi-day periods.** For week/month/year, a member is `inactive` for a period only if they had no heartbeat and no check-in during the whole period, judged after `end + 36 h`. A quiet stretch inside the period never makes them inactive. Day periods keep the 3-day rule. Test: 3 quiet days mid-week still counts. |
| 8 | **`minCounted = 2`.** A period succeeds only with at least 2 counted (non-excused, non-inactive) members who all met it; with fewer it is `paused`. One constant in `SharedStreakRules`. |
| 9 | **Saves:** a save counts as met for the PERSONAL streak (as `ScheduleStreak.periodMet` does today) but only EXCUSES the person in a shared streak. The card shows "Excused". Partial excuse (target minus excused days, floor 1) reuses the same helper as `periodMet`. |
| 10 | **Join defaults to linking** the matching existing habit (so the 37-day example holds: 38 personal, 1 together). Match = same kind, same target, same weekday set; for every-N, same N **and** same phase (`(habitStart - goalStart) mod N == 0`), otherwise the app offers to create a new habit. Sleep habits never match (Q5). A deleted linked habit makes the member `inactive` with a hint. In v1 one habit links to at most one shared streak (D-S2). |
| 11 | **One week for everyone:** the shared week uses the owner's first weekday, stored on the goal. The shared card and the detail always show the shared period (dates in the detail), so the Today habit card's own period is never mixed in. Test: Sun-first vs Mon-first on the same data. |
| 12 | **Ledger as runs:** `SharedPeriodRun(firstPeriod, lastPeriod, outcome)`, merged when outcomes repeat. Size test: 3 years daily stays small. |
| 13 | **`schemaVersion`** on the hub's group record (`2` for shared streaks). Old builds ignore hubs with `schemaVersion >= 2` (they already skip unknown kinds). The goal lives only in `sharedGoal` records; period history only in `periodRecord` (run) records. `flameDay` is not reused. |
| 14 | **Migration:** write the backup, read it back and decode it before anything else; offer Share/Save to Files. Ask once in-app with Yes/No. The cloud step is resumable (a `pending` flag, retried on launch, never marked done until it succeeds). Prefer owner hand-off (owner leaves, oldest member takes over) over deleting a hub when others are in. |
| 15 | **Smaller milestones** (see §16). |
| 16 | `SharedStreakState` gains `ended` and `unsupported`. `broken` clears when the next period gets its first result or closes. |
| 17 | Test: a phone judges a period before it learns of a leave; the owner record resolves it. |
| 18 | Time zone for finality = the member's latest heartbeat zone, spread clamped to 14 h. Tests: Auckland vs Los Angeles; a zone change mid-period. |
| 19 | v1 create flow offers daily, weekdays, every-N and weekly. Month/year stay in the model and tests, hidden in the UI. |
| 20 | Display `done = min(count, target)`; the total line sums the clamped values. |
| 21 | The banner fires only on MY check-in that flips `open -> succeeded`. A friend's completion updates the card quietly ("3/3 Together"). A later reversal clears the state without a second banner. |
| 22 | **Cap 8** for new invites only (Q6); existing rosters above 8 stay. |
| 23 | UI consistency gets a **screenshot pass** (light and dark, plus large text) of every screen, including the join sheet, create flow, banner and alerts, when the Mac load allows; otherwise listed in `UNVERIFIED.md`. Reminders for shared periods: none in v1. |
| 24 | Preconditions: the yes/no confirmations and the two-tab layout are already in (`ecae8c6`). Fallback: plain `alert`. |

Q1-Q7 are answered as proposed in §13 (Q1 broken, Q2 next period, Q3 exact match per #10, Q4 backup + one Yes per #14,
Q5 no sleep, Q6 cap 8 for new invites, Q7 new membership per #3).

## 16. v2 milestones (one commit each, all tests green after each)

| M | Scope | Tests |
|---|---|---|
| M0 | `ResultIndex.swift` (finding 1). No behaviour change. | Existing suite. |
| M1a | Domain types; period math (daily, weekdays, every-N, week with owner first weekday, month, year); `activeFrom`; `isCompatible`. | Period math per schedule, DST week, leap Feb, first weekday, T-37 start, T-MIDJOIN activation, compatibility (every-N phase). |
| M1b | Member states, `evaluate`, finality, ledger runs, fold, status (`waiting`, `open`, `succeeded`, `broken`, `paused`, `ended`, `unsupported`). | T-37 full, T-MIDJOIN, T-WAIT, T-EXCUSE, T-MINCOUNTED, T-BREAK, T-BEST, T-INACTIVE (day and week), T-FINAL (undo, 36 h, zones), T-LEAVE, rejoin. |
| M1c | `isMet` rule seam, owner-record authority merge, T-PERSONAL. | T-RULESEAM, owner override, late save before/after final, T-PERSONAL. |
| M2a | `Theme` tokens and shared views; pilot on one screen. | Token completeness, radius set. |
| M2b | `AppData.sharedStreaks`, Create Shared Streak (local), Today section card. | Editor state, view model cards, old file loads. |
| M2c | Detail screen, completion banner. | Completion diff, strings. |
| M3a | Cloud records (`schemaVersion`, `sharedGoal`, `periodRecord` runs), validation and clamps. | Forged records, clamps, old-build skip. |
| M3b | Invite, accept, join/link sheet, sync on two fake phones. | Invite/accept/link, determinism, late owner. |
| M4 | Leave, remove, end, hand-off for shared streaks. | Leaving tests. |
| M5a | Migration: verified backup, one Yes/No, resumable cloud step. | Migration tests. |
| M5b | Delete people-group code. | Suite. |
| M6a-c | Campfire look on Forms screens, Settings, calendar/emoji; screenshot pass. | Existing UI tests, screenshots. |
| M7 | Device pass (UNVERIFIED). | Manual. |


## Update: joiners count from the day they join (user decision, build 92)

Replaces Q2 / §15 #6 "next full period". A joiner is required from the period that contains the join day. The join day is the day
they asked; if the owner answers after that period ended, it is the owner's day of the answer (written in the signed hub, both
phones read it). The creator rule is unchanged. "Joining" now only shows when the goal start day or the next due day is still
ahead, worded "Starts <date>".
