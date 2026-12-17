# One habit in several groups (plan, 2026-12-16, build 155)

Christine's picture: one habit (Sleep Early) linked to two groups (Adventure Buddies, Work Friends). Under the habit,
each group row shows its name, "N members, M completed" and its group streak, with the line "Your single check-in
contributes to both groups. Each group independently evaluates whether its required majority has checked in."

## 1. What the code already does (read, not assumed)

| Part | Today | Multi-group? |
|---|---|---|
| Day results | one `DayResult` per habit and day (`AppData.results`) | shared by all groups: unchanged |
| Group evaluation | `SharedStreakRules.status(s, results:)` per group, from the member's `habitID` | already independent per group: majority, frozen participants, ledger (finality), group streak |
| Publishing | `PublicStreakSync.publishMine` writes, per group, my results of that group's `habitID` into that group's sealed member record | each group gets its own copy: **no CloudKit schema change, no new field** |
| My own target | `MemberTargets.target(of: habit.schedule)` at publish time | one target from the habit, for every group (rule a) |
| Own streak | `current(habit:)` from the habit's results | computed once (rule c) |
| Sleep / Screen Time | the night store is per habit; one result per night | feeds every group (rule h). Limit habits cannot be linked (`isCompatible`) |
| Compatibility | `SharedStreakPeriods.isCompatible(habit, goal)` | daily-daily, same weekdays, same every-N and phase; weekly with weekly of the same period; for a **majority** weekly group any count (each person keeps their own target), otherwise the same count |
| Old builds | readers only see each group's own member record | a multi-linked member looks normal to them (rule i) |

Rule (b) said "weekly with weekly of the SAME target count". The code allows a different count for majority groups,
because each member's own target is judged. That matches rule (a) (one target, Christine's own), so the code rule stays;
same count is required only for non-majority (all-must-do) groups.

## 2. What is single-group today (to change)

| Where | Today | Change |
|---|---|---|
| `AppModel.sharedStreak(linkedTo:)` | first group only | add `sharedStreaks(linkedTo:)` (all running groups); keep the old one for "any" checks |
| `TodayViewModel.groupCards` | one card per habit (`first(where:)`) | **one card per group**: a habit in two groups gives two cards (the cards themselves unchanged) |
| Join sheet (`PublicJoinSheet`) | build 154 blocked habits already in a group | allow them; show incompatible habits disabled with "This habit has a different schedule. Make a new habit for this group." Default stays "A new habit" |
| `joinLinkProblem` | "already in a group" | only "already in THIS group" or incompatible |
| `createSharedStreak` / `relinkSharedStreak` | refuse a linked habit | allow, unless it is already in that same group |
| `toggleToday` | post prompt, completion banner and undo for one group | completion checked for every linked group; an undo removes the day's photo from every group it was posted to |
| Post sheet | posts to one group | "Post to" rows for every linked group, all on the first time, remembered per habit (decision f) |
| Habit page + Edit my habit | nothing about groups | new **In groups** section: each group's name, "N members, M completed", group streak with its flame, and the one-line explanation |
| Delete habit | "It is in a shared streak…" | names every group: "It is in Adventure Buddies and Work Friends. You stop counting there, so friends' group streaks are affected." |
| Settings > All my habits | badge shows the first group | badge lists all groups |
| Edit lock | schedule locked by the first group | locked if any group needs it (same rule) |

Not changed: leaving, ending or removal touches only that group's `SharedStreak` (checked: `leaveSharedStreak`,
`endSharedStreak`, removal by the owner), so the habit and other groups stay (rule d). Reminders are already per habit
(`sleepReminderPlan`), so no duplicates (rule g); nudges and activity notes stay per group and person.

## 3. Decision (f): where a post goes

Recommendation (taken): the post sheet lists every group the habit is in, each with a switch, **all on** the first time;
the choice is remembered per habit. Each chosen group gets its own sealed copy (one record per group, so a second group
doubles that post's storage: about 150 KB more). Asking once and remembering keeps the "one check-in" feel; a person who
wants a photo only for close friends turns the other group off once.

## 4. Demo seed

The demo's "Bed by 11" habit is linked to a second group "Work Friends" (placeholder people), so the habit page shows two
group rows and Today > Groups shows two cards for one habit.

## 5. Tests

- Same check-in, two groups: one group keeps its streak (majority met), the other breaks (majority missed).
- Leaving one group keeps the habit, its results and the other group.
- Incompatible schedule is refused by the join check; a compatible habit already in another group is allowed.
- Deleting the habit: both groups show "Your habit for this was deleted", the other people's records stay.
- Two Group cards for one habit (view model).

## 6. Risks

- A member in two groups who is the owner of both: hand-off and Leave per group are unchanged (per group).
- Storage: a post to two groups is two records (section 3).
- Breaks are personal (`addException` approves them at once) and are published per habit, so a break excuses the day in
  every group the habit counts for. A streak save works the same way (per habit).

## 7. Review (2026-12-16) and what was built

A separate reviewer checked the plan against the code. Applied: the exceptions note above (it was wrong); `toggleToday`
now checks every linked group for the completion banner (one banner, the first group that completed) and an undo removes
today's post from every group; "posted today" looks at every group; the editor's schedule lock and "My target" stepper look
at every group; the relink picker allows a habit that is in another group; notifications are de-duplicated (one "checked
in" per friend, day and habit; one nudge note per friend), because a friend in two of my groups would otherwise notify twice.
Kept on purpose: the Feed shows a check-in once per group (each card names its group and has that group's likes and
comments). Not reachable from the UI and left as is: creating a new group from a habit already in one (new groups start
from a new habit under Groups). Found while building: the habit page did not scroll, so a second group pushed the title over
the streak; it scrolls now, and "Shared with N / Invite more" is shown only for a habit in one group.
