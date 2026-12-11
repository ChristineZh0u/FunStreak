# Day starts at 4 AM (plan B)

Status: reviewed (read-only reviewer), applied and built. Build 135 base (`49992bf`). Review changes are in section 8.

## 1. Rule

- A day key ("2026-12-10") now means **04:00 on that date to 04:00 the next date, local time**.
  A tap at 01:30 on the 11th counts for the 10th.
- One source of truth: `DayClock` in `Shared/LocalDay.swift` (app and Screen Time extension share it).
  - `DayClock.startHour = 4` (constant).
  - `DayClock.day(for date, in tz, startHour) -> LocalDay`: local civil date of `date`; if the local hour < startHour, the date before.
    Uses calendar components, not "minus 4 hours", so DST (clocks change at 02:00/03:00) never shifts it.
  - `DayClock.start(of day, in tz, startHour) -> Date`: `day` at 04:00 local (`.nextTime` if 04:00 does not exist).
  - `DayClock.end(of day, ...)` = `start(of: day + 1)`.
- `LocalDay.init(date, in:)` stays the civil date. It is still right for date pickers (a picked date is a date) and for
  photo time windows. Every "what is today / when does this day end" call moves to `DayClock`.
- Sleep habits keep `NightKey` (time − 12 h). Unchanged: a night already spans midnight.

## 2. Switching on without going backwards (migration)

- At 04:00–23:59 both rules give the same "today". They differ only 00:00–03:59.
- New field `AppData.dayStartFrom: Date?`. First launch of the new build sets it to:
  - now, when the local hour >= 4;
  - today's 04:00, when the hour is 0–3 (so a person updating at 01:30 keeps "the 11th" until 04:00).
- `effectiveStartHour(now) = now >= dayStartFrom ? 4 : 0`. So "today" never goes back to a day already left behind,
  a day is never shown twice, and nothing is asked twice.
- Stored results are **never re-bucketed**. A check-in made at 01:30 on the 11th under the old build stays the 11th.
  Example: old build, tap at 01:30 on the 11th (stored "11th"). Update at 01:40. Today stays the 11th (already done) until
  04:00; the next day is the 12th. No double count, no break.
- The rule is per phone. A later launch never changes `dayStartFrom` (it is in the data file, synced nowhere).

## 3. Every place that asks "today" or "end of day"

| Place | Now | After |
|---|---|---|
| `AppModel.todayKey`, `dayKey` (non-sleep) | civil | `DayClock.day` |
| `PublicStreakSync.today` | civil | `DayClock.day` (it gets the start hour from the model) |
| `AppModel+Photos` today | civil | `DayClock.day` |
| Shared finality `SharedRecords.dayHasEnded`, `SharedStreakRules.deadline / settled`, fallback timeout | `day.end(in:)` | unchanged (see 8) |
| Exception expiry `settleExpiredExceptions` | `end(in:)` | unchanged |
| `AtRiskPolicy` (from 18:00) | hour >= 18 | hour >= 18 **or** hour < 4 |
| Missed-day prompt, streak math, breaks, saves | use `todayKey` | follow automatically |
| History month default, `UITestSeed` today | `LocalDay(Date())` | `DayClock.day` |
| Redraw at day change | `NSCalendarDayChanged` (midnight) | plus one timer to the next 04:00 (and on foreground) |
| Hero fire, greeting, time-of-day art | clock hour | unchanged (stays on the clock) |
| Feed day headers | `item.day` vs `todayKey` | follow automatically. **Decision:** grouping uses the day key, so a post at 01:30 sits under the day before, with its real time "1:30 AM" |
| Shared periods (week, month) | lists of day keys | follow automatically: a week starts on its first weekday at 04:00 |
| Reminders | the app has none | nothing to do |
| Widgets | none | nothing to do |
| Screen Time daily limit (plan A) | — | schedule 04:00–03:59:59, the same `DayClock` |
| Streak calculator (Date front end) | civil | unchanged (tests and old callers only) |
| Old v1 migration (`Repository.fromV1`) | civil | unchanged (old data keeps its meaning) |

## 4. Shared streaks with mixed builds

- Each person's phone writes its own day key; others count that key as it is. No phone re-reads another's times.
- A new-build person tapping at 01:30 on the 11th publishes the **10th**. An old-build person at the same time publishes the **11th**.
  So the two can disagree only for taps made 00:00–03:59, and only about which day that tap is for. Each
  person's own phone shows the same answer the others see (the key), so nobody sees a different verdict for one key.
- Finality: both builds use midnight + 36 h. A tap at 00:00–03:59 is well inside it, so it is never cut off as late.
- **No min-build gate.** The remote switch (`config-v1`) is off on purpose (no trusted creator), so a gate there would
  never turn on. Ship it as a per-phone rule. Tests cover the mixed case.

## 5. Time zones, DST, travel

- `DayClock` reads the current zone each call (`autoupdatingCurrent` via the model calendar), like today.
- DST spring forward (02:00 → 03:00): 04:00 exists; the day is 23 h. Fall back: 25 h. Day keys are labels, so streaks
  are not affected. The existing date-line skip rule (`skippedDays`) is unchanged.
- Travel: today is computed in the new zone at once, as today.

## 6. Settings row "Day starts at"

Not now. A per-person hour changes finality for others and the switch rule; a constant is safe and testable.
`DayClock.startHour` is one constant if the user wants the row later.

## 7. Tests (table)

| Local time | Zone | Expected day |
|---|---|---|
| 12-10 23:59 | LA | 12-10 |
| 12-11 00:00 | LA | 12-10 |
| 12-11 03:59 | LA | 12-10 |
| 12-11 04:00 | LA | 12-11 |
| 2027-03-14 03:30 (after spring forward) | LA | 03-13 |
| 2027-03-14 04:00 | LA | 03-14 |
| 2026-11-01 01:30 (first and second) | LA | 10-31 |
| same instant | Tokyo vs LA | each its own zone |
| start/end of 12-10 | LA | 12-10 04:00 … 12-11 04:00 |
| switch: first launch at 01:30 | | today stays civil until 04:00 |
| mixed shared: old key 11th + new key 10th for taps at 01:30 | | both counted as written, no double |
| at-risk at 02:00 | | true when not done |

## 8. Review: what changed

- `dayStartFrom` is stamped in `AppModel.init` and after a failed load is retried, never in a getter. Nil means midnight.
- Shared finality (`dayHasEnded`, `SharedStreakRules.deadline/settled`) and exception expiry stay on the **midnight end
  + 36 h grace**, unchanged. A tap for the 10th made at 01:30 on the 11th is far inside the grace, so it always counts,
  on old and new phones alike, and no finished period changes meaning. Only my own "today" follows `dayStartFrom`.
  (First draft moved finality to 04:00; it changed 15 existing finality tests for no user gain.)
- At-risk takes the effective start hour, so the switch night (hour 0 before 04:00) does not show every habit at risk.
- Date pickers: a picked date equal to today's civil date means the app's today (`DayClock.picked`): breaks, shared start.
- `AppModel.today` (Date) is now the start of `todayKey`.
- `PublicStreakSync.today` reads `dayStartFrom` from the data snapshot it already has (no injection).
- UI-test seeds stamp `dayStartFrom = .distantPast` and use `DayClock.day`.
- Redraw at 04:00: the Today screen's hourly tick already re-reads today at the hour change; no new timer.
- Mixed builds, accepted for one release: a tap at 00:00-03:59 is "yesterday" on a new phone and "today" on an old one.
  For an "N per week" shared goal, a Sunday 01:30 tap can fall in different weeks on the two phones. Each key is counted as
  written; nothing is counted twice; an old phone's early "settled" claim is honoured by new phones only from 04:00.
- Not changed (labels, not boundaries): history month grid, every-N start picker, `fromV1` migration, comment pruning.
- A manual clock set back before the switch moment can show the civil day again. Accepted (no clamp).
