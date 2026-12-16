# Sleep habits in shared streaks (and the editor bug)

Status: plan, before review. Base `d50cd9c` (build 136).

## 1. Bug: "Sleep" missing when editing an old habit

- Code today: `HabitEditor` shows `SleepSection` for new and existing habits alike (`HabitsView.swift:235`). `HabitEditorState`
  loads `habit.sleep`. There is no create-only gate.
- The section was compiled out of every TestFlight build up to 134 (`NO_SCREEN_TIME`, commit `a144a1d`). Build 135 put it back.
  So a phone on build <= 134 shows no Sleep section for any habit.
- Plan: prove it on the simulator with a UI test (seed habit > Edit > "Sleep habit" switch exists and turns on). If the test
  passes, the fix is "install 135+"; no code change. If it fails, fix the gate it finds.

## 2. Feature: sleep habits can be shared

Rule: each member's bedtime, wake time and phone-use limit stay in **their own habit on their own phone**. Nothing new is
published. The shared record already carries only day results (`DayResult`: day, status, settled), not habit settings.
**No shared record schema change.**

Changes:
- `AppModel.canShare(_:sleep:)` becomes `canShare(_:limit:)`: only a Screen Time limit habit is refused. Callers
  (`HabitEditorState.canShare`, `canInviteFriends`, `createSharedStreak`) pass `screenLimit != nil`.
- `SharedStreakPeriods.isCompatible`: a sleep habit links like any habit with the same schedule; a limit habit never links.
- The shared goal has no "sleep" flag (that would be a new field). A joiner links any habit with the same schedule; to use
  their own bedtime, they turn "Sleep habit" on in their own habit (editable any time). The goal name ("Sleep before 11")
  says what it is about.

How a sleep member's day counts (unchanged code, written down):
- Their tap is keyed by `NightKey` (the evening the night starts), on their phone, in their zone.
- It is published as `.done` (counts as done for the group), then settled on their phone in the morning to `.passed` or
  `.failed` (Screen Time), and re-published. A failed night is a miss for the group.
- Finality stays midnight + 36 h of the day key. A night settles at that member's wake time, well inside it. If their phone
  is not opened until after the period is final, the late `.failed` does not change a final period (as for any late result).
- Saves: a phone-failed night still cannot be covered by a streak save.

Not changed: finality, the 4 AM rule, Screen Time limit habits (personal only), the extension.

## 3. Tests

- `isCompatible`: sleep daily habit + daily goal = true; limit habit = false; schedules still must match.
- `canShare`: sleep true, limit false.
- `createSharedStreak` from a sleep habit works; the goal copies only name, emoji, schedule.
- A sleep member's settled `.failed` night is not a success in the period; `.done` before settling is.
- UI: editing an existing habit shows the "Sleep habit" switch.

## 4. Review (read-only reviewer) and what was applied

- Bug proven: `EditHabitSleepUITests` opens an existing habit > Edit, finds "Sleep habit" and turns it on (passes on build 137
  code). No gate exists in code; a phone that does not show it runs a TestFlight build <= 134 (`NO_SCREEN_TIME`).
- A Screen Time limit habit could be shared before this change (`isCompatible` only rejected sleep). Now `canShare(_:limit:)`
  and `isCompatible` reject limit habits, and accept sleep habits.
- A linked habit can turn sleep on or off, but Save refuses turning it into a limit habit or changing its schedule.
- Turning sleep on for an old habit stamps `AppData.sleepFrom`; older days stay plain check-ins (never re-judged or re-published).
- The sleep footer says to open the app in the morning so the night counts for the group.
- Accepted, not changed: a sleep tap counts as done for the group until the owner's phone settles it; a phone closed for
  36 h+ cannot flip a final period. A first night tapped before noon of the join day may fall before the join day.
  Joiners on old builds link a plain habit. The group cannot see who uses a sleep check (that would be a new field).
