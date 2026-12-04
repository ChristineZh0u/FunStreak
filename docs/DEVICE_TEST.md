# Shared Streaks: 2-phone device test

Two iPhones, two different iCloud accounts, the same TestFlight (or Xcode Development) build.
Phone A starts the streak; phone B joins. A TestFlight build uses CloudKit Production (TESTFLIGHT.md step 9 first);
an Xcode Debug build uses Development.
Use placeholder names (for example "Alex" and "Sam"). Tick each box; note the time if something fails.

Before you start: TESTFLIGHT.md steps 0-9 are done, both phones are signed in to iCloud and online,
and each phone set its name in Settings > "Your name in groups".

## Checklist

| # | Phone | Do | Expect | U-items |
|---|---|---|---|---|
| 1 | A | Today > Shared Streaks > + . Name "Walk", Every day, "Do this with others" on, Save | Card "Walk" on Today, 0 together | - |
| 2 | A | Open "Walk" > Invite people > Share invite > Messages to B | Invite sheet with a `funstreak://join#v1...` link; the message sends | U-P7 |
| 3 | B | Tap the link (app closed first). If it is not tappable: copy it, Settings > Paste invite link | "Join?" sheet: "Walk", Every day, "From Alex" | U-P2, U-P6 |
| 4 | B, A | B: Ask to join. A: open "Walk" > Wants to join > Sam > Yes | B first shows only "Waiting for Alex to let you in"; after Yes and a sync, B is in and A sees B under Everyone | U-P4, U-P8 |
| 5 | B | Tap the same link again | "You are already in this shared streak"; no second copy | - |
| 6 | A, B | Both check in Walk today | Each sees 1/1 for both; the completion banner shows on the phone that finished it | U42 |
| 7 | A, B | Next day (or change the date), open the app | "1 day together" on both, same number | U37 |
| 8 | A | Only A checks in; wait a day | B shows 0/1; the period is not done together; no streak for A alone | U38 |
| 9 | A | Everyone > long-press B > Remove > Yes | B shows "You were taken out"; A's later check-ins never reach B (new key) | U-P1 |
| 10 | A | Invite people > Reset invite link > Reset link. B taps the OLD link | Old link: "This invite link does not work any more"; the new link works (B joins again as a new stay) | - |
| 11 | A | Detail > End for everyone > Yes | Both phones show it read-only; nothing can be checked in | - |
| 12 | A, B | Settings > Delete all my shared data | Shared streaks become local copies; own habits stay; probe or Console shows no records left by that person | U-P3 |

## Photo proof (P9, after TESTFLIGHT step 9 deployed `photoData`)

| # | Phone | Do | Expect | U-items |
|---|---|---|---|---|
| P1 | B | Check in Walk > Take photo (first time: Photo rules > I agree) | Thumbnail under "Your progress" | U-P15 |
| P2 | A | Open Walk | B's photo is blurred in Everyone and Photos; "Tap to view" shows it | U-P13, U-P20 |
| P3 | A | Photo > Report photo > attach on > Send report | Mail opens to the support address with the record name; B's photos are hidden on A | U-P16 |
| P4 | Developer | Console > Production > Records > delete that `p-...` record | B's photo is gone for everyone after a sync | U-P16 |
| P5 | B | Choose photo from the library (a photo with location on) | Uploads; the photo A sees has no location (check with Photos info on a saved copy is not possible: trust the unit test) | U-P15 |

## Old CKShare streaks (only if a phone had a shared streak from build 65 or older)

| # | Phone | Do | Expect | U-items |
|---|---|---|---|---|
| 13 | Either | Update to the new build, open it | The old streak stays as a local one: my habit and days stay, the others go, and the detail says "Together history with your partners starts fresh on the new sharing" | - |
| 14 | Either | Tap an old iCloud invite (from build 65) | "This invite is from an older version of Fun Streak. Ask for a new invite link." | - |

## Old groups move (only if a phone had old people-groups)

Install an old build first (before M5b), make a group with the other phone, then update both phones.

| # | Phone | Do | Expect | U-items |
|---|---|---|---|---|
| 15 | Owner | Open the new build | "Groups are now Shared Streaks" sheet; lists the group; says it moves to the oldest member | - |
| 16 | Owner | Save the copy, then Yes | Result sheet; Settings > Old groups shows "Saved copy of old groups" | U51 |
| 17 | Owner | Airplane mode, then Yes on another group | "Leaving your old groups is not finished" with Try again; online + Try again finishes | U53 |
| 18 | Member (old build) | Leave the old build running | It takes over the group; the owner's pending note clears | U52 |
| 19 | Owner | A second device on the same iCloud with the old build | Note whether it re-creates the group | U49 |
| 20 | Either | Install the old build again over the new one | Note whether shared streaks are lost (expected) | U50, U41 |

## Send back

The table with ticks, any failed step with its time, and screenshots of anything odd.
Then mark the U-items above as checked in UNVERIFIED.md.
