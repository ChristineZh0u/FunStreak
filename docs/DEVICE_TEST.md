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
| P2 | A | Open Walk | B's photo is shown clearly in Everyone and Photos. With Settings > "Blur photos from others" on, it is blurred and "Tap to view" shows it | U-P13, U-P20 |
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

## Version 0.1 additions (two real phones; the simulator gets no CloudKit pushes)

Needs two Apple IDs (A = owner, B = joiner), a TestFlight build of 0.1 on both, notifications allowed. Reinstall or redo requests: requests made by older builds are not seen.

| # | Do | Expect |
|---|---|---|
| N1 | A: new shared streak, tap Invite | If A has no name yet, a name sheet asks first and Continue stays off until 1 to 30 characters ("Me" is refused). Then the invite sheet opens, then a plain question "Get a notification when someone asks to join?" |
| N2 | B: open the link, no name set | The join sheet shows a name field; Ask to join stays off until a valid name is typed |
| N3 | B: Ask to join, then allow notifications | After the sheet closes, "Get a notification when the owner answers?" appears once |
| N4 | A (app closed or in the background) | A visible notification: "Someone wants to join your shared streak. Open Fun Streak to answer." Tap opens that group. The request row shows B's name (never "Me") |
| N5 | A: Yes | B (app closed) gets "Your request to join was accepted." Tap opens the group, B is in. Only one notification |
| N6 | Repeat with a third person (or B again after a reset), A taps No | "Your request to join was declined." and the group says so. No "accepted" alert |
| N7 | A: turn notifications off in Settings, ask again | The group screen shows "Notifications are off..." with Open Settings |
| N8 | B joins on the same day A started | B's streak counts from the join day; Together does not count earlier days |
| N9 | Both: "Check for requests" (owner) and "Check answer" (joiner) buttons, pull to refresh | Each says what it found or why not |
| F1 | Check in with a photo on both phones | Feed shows both; photos clear (blurred until tapped only with the Settings switch on); heart, comment button and count work; a like shows on the other phone after refresh |
| F2 | Write a comment on B, read it on A, delete it on B | Appears, then disappears. A first comment shows the group rules once |
| F3 | Report a comment / Hide a person from the ··· (More actions) menu on a card, a comment row and the photo viewer | Mail (or share sheet) opens with no key in the text; hidden person's likes, comments and photos disappear; Unhide in Settings brings them back |
| F4 | Open YOUR OWN photo: Save to Photos. Open another person's photo: no Save button | Permission (add only) asked once, then "Saved"; the photo is in Photos. If denied: plain message with Open Settings. Other people's photos have no Save button |
| F5 | Take a check-in back that had a photo | The photo disappears for the other phone |
| F6 | Settings > Send debug report | Shows the text first (no names, keys or IDs); sends only when you tap Send |
| F7 | Today, Feed, Settings titles | Same spot and size on all three; dark mode and the largest text size look right |

### Check-in photo and note (simulator or phone)

| # | Do | Expect |
|---|---|---|
| P1 | Check in on a habit that is in a shared streak (Today or the streak screen) | The check-in counts at once. A sheet "Add a photo or a few words?" opens |
| P2 | Skip | Sheet closes, nothing is posted. Checking in a habit that is not in a shared streak shows no sheet |
| P3 | Type a few words (counter stops at 140), Post. The group rules show once first | The Feed card shows the words under the name. Another phone sees them after a refresh |
| P4 | Choose or take a photo, with or without words | Photo thumb on the card (clear; blurred for others until tapped only with the Settings switch on); words under it |
| P5 | Streak screen > under your progress: edit the note, Save note; add or change the photo | The card updates; an emptied note on a note-only post removes the post |
| P6 | Take the check-in back | Photo and note disappear from the Feed |
| P7 | Open ··· on a card with someone else's note (or long-press, or VoiceOver actions) | Report note, Hide <name>. A note with a blocked word shows "Hidden note" and Show |
