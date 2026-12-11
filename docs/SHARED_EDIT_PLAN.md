# Editing a shared streak: what is locked and what is mine

Base `5509a9d` (build 139).

## Today
- The shared streak screen's pencil (`SharedStreakDetailView`, owner only) edits the **shared name** only. There is no way
  from that screen to the person's own habit, so it looks like "only the name can change".
- The habit editor (`HabitEditor`, from the habit's own screen) edits everything; Save refuses a schedule change or a Screen
  Time limit for a linked habit (since build 137), with no hint before Save.
- Not in the app at all: reminders, colors/themes, habit notes. Photo prompt is one switch in Settings (all habits).

## Rule
| Item | Shared streak | Why |
|---|---|---|
| Shared name | owner only (pencil) | everyone sees it |
| Days / schedule, times per week | locked | must match for all friends |
| Screen Time limit | not allowed | limit habits are personal |
| My habit name, emoji | editable | only on my phone |
| Sleep on/off, bedtime, wake, phone limit, apps | editable | each member's own |
| Photo prompt | Settings, editable | per phone |

## Change
1. Shared streak screen, "Your streak" block: a button **Edit my habit** opens the habit editor for my linked habit.
   The rename sheet gets a gray line: "Your own name, emoji and sleep times are under Edit my habit."
2. Habit editor for a linked habit: the Repeat row is disabled with a gray line "Days are shared with friends, so they can't
   change here."; the Screen Time limit switch is disabled with "A shared habit can't be a Screen Time limit habit."
   The Save guard stays as a backstop.
3. Tests: unit (editor lock flags for linked vs not), UI on `-uiTestSeed demo`: open the shared sleep streak > Edit my habit
   > Sleep section and bedtime show, Repeat disabled, gray line shows.

## Review applied
- "Edit my habit" shows only when my link is a real habit (not the joiner placeholder, not a deleted habit).
- The lock is read live from the model, not copied when the editor opens.
- A linked habit that is already a limit habit can still switch the limit off.
- Repeat is a plain row with a lock and the reason (not a dimmed button), so VoiceOver reads why.
- The editor is pushed on the shared screen's own stack (`navigationDestination(item:)`).
- Deleting a linked habit says the shared streak stays and can be relinked or left.
- Found while testing: on Today, a shared habit's card opens the SHARED streak screen, whose pencil only renames. That is
  why Christine saw only the name. "Edit my habit" on that screen is the way to her own settings.
