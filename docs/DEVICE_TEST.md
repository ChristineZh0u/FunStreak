# Shared Streaks: 2-phone device test

Two iPhones, two different iCloud accounts, the same TestFlight (or Xcode Development) build.
Phone A starts the streak; phone B joins. CloudKit Development only, never Production.
Use placeholder names (for example "Alex" and "Sam"). Tick each box; note the time if something fails.

Before you start: TESTFLIGHT.md steps 0-9 are done, both phones are signed in to iCloud and online,
and each phone set its name in Settings > "Your name in groups".

## Checklist

| # | Phone | Do | Expect | U-items |
|---|---|---|---|---|
| 1 | A | Today > Shared Streaks > + . Name "Walk", Every day, "Do this with others" on, Save | Card "Walk" on Today, 0 together | U35 |
| 2 | A | Open "Walk" > Invite people > send the link to B (Messages) | Apple's share sheet; B listed as invited | U40 |
| 3 | B | Tap the link (app closed first) | Fun Streak opens; the Join sheet shows "Walk", Every day | U46 |
| 4 | B | Join sheet: pick "A new habit" (or a matching walk habit) > Join | Card "Walk" on B; A sees B under Everyone after a sync | U36, U43 |
| 5 | B | Tap the same link again | "You are already in this group" or the streak opens; no second copy | U45 |
| 6 | A, B | Both check in Walk today | Each sees 1/1 for both; the completion banner shows on the phone that finished it, above the tab bar | U42 |
| 7 | A, B | Next day (or change the date), open the app | "1 day together" on both, same number | U35, U37 |
| 8 | A | Only A checks in; wait a day | B shows 0/1; the period is not done together; no streak for A alone | U38 |
| 9 | B | Detail > Leave shared streak > Yes | B keeps its own habit and streak; A shows B gone after a sync, ledger kept | U39, U45, U47 |
| 10 | B | Ask A for a new link, join again | B is back as a new stay; old days still B's | U36 |
| 11 | A | Detail > End for everyone > Yes | Both phones show it read-only; nothing can be checked in | U44 |
| 12 | A or B | Remove it from this phone | Gone from Today; own habits stay | - |

## Old groups move (only if a phone had old people-groups)

Install an old build first (before M5b), make a group with the other phone, then update both phones.

| # | Phone | Do | Expect | U-items |
|---|---|---|---|---|
| 13 | Owner | Open the new build | "Groups are now Shared Streaks" sheet; lists the group; says it moves to the oldest member | - |
| 14 | Owner | Save the copy, then Yes | Result sheet; Settings > Old groups shows "Saved copy of old groups" | U51 |
| 15 | Owner | Airplane mode, then Yes on another group | "Leaving your old groups is not finished" with Try again; online + Try again finishes | U53 |
| 16 | Member (old build) | Leave the old build running | It takes over the group; the owner's pending note clears | U52 |
| 17 | Owner | A second device on the same iCloud with the old build | Note whether it re-creates the group | U49 |
| 18 | Either | Install the old build again over the new one | Note whether shared streaks are lost (expected) | U50, U41 |

## Send back

The table with ticks, any failed step with its time, and screenshots of anything odd.
Then mark the U-items above as checked in UNVERIFIED.md.
