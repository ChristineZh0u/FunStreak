# Fun Streak: plan for real sharing with family and friends

Status: plan only, for review. Nothing in this plan is built yet. No Apple-side or AWS-side resources were created.

Decision already made by the user: everyone in the groups uses an iPhone, so the backend is **CloudKit**, using
shared record zones and `CKShare` invite links. The other backends stay in section 2 as a short record.

Apple documentation read for this plan (all links were opened and read):

- [Sharing CloudKit data with other iCloud users](https://developer.apple.com/documentation/cloudkit/sharing-cloudkit-data-with-other-icloud-users) (sample: zones, `UICloudSharingController`, `CKDatabaseSubscription`, change tokens, `CKSharingSupported`)
- [CKShare](https://developer.apple.com/documentation/cloudkit/ckshare) (one share per record or zone, 100 participants, write permission covers every record in the share)
- [CKShare init(recordZoneID:)](https://developer.apple.com/documentation/cloudkit/ckshare/init(recordzoneid:)) (zone-wide sharing, the zone appears in the participant's shared database)
- [CKFetchShareParticipantsOperation](https://developer.apple.com/documentation/cloudkit/ckfetchshareparticipantsoperation) (private shares: the owner adds participants; a participant cannot accept a private share until the owner adds them)
- [CKUserIdentity.LookupInfo](https://developer.apple.com/documentation/cloudkit/ckuseridentity/lookupinfo-swift.class) (look up by email, phone or user record ID)
- [CKAcceptSharesOperation](https://developer.apple.com/documentation/cloudkit/ckacceptsharesoperation)
- [CKSyncEngine](https://developer.apple.com/documentation/cloudkit/cksyncengine-5sie5) (iOS 17+, batches of at most 250 records, makes its own database subscription, does not resolve `serverRecordChanged` for you)
- [CKDatabaseSubscription](https://developer.apple.com/documentation/cloudkit/ckdatabasesubscription) (silent pushes for private and shared databases; notifications are coalesced, so treat them as "something changed")
- [CKError.serverRecordChanged](https://developer.apple.com/documentation/cloudkit/ckerror/code/serverrecordchanged) (client, server and ancestor copies for merging)
- [Deploying an iCloud container's schema](https://developer.apple.com/documentation/cloudkit/deploying-an-icloud-container-s-schema) (development vs production, additive-only schema)
- [CloudKit overview](https://developer.apple.com/icloud/cloudkit/) (private data lives in the user's iCloud account; encrypted fields)
- [App privacy details](https://developer.apple.com/app-store/app-privacy-details/) (what "collect" means for the App Store label)

---

## 0. What Apple's docs changed in this plan

The choice of CloudKit stands. One detail in the docs changes the layout:

> [CKShare](https://developer.apple.com/documentation/cloudkit/ckshare): participants with write permission can modify or delete **any** record in the share.

So "one shared group zone that everyone writes into" cannot stop Mom from editing my check-ins. CloudKit has no per-record
write rule inside one share. The fix used below: **each member writes only into zones they own**, and shares those zones
**read-only** with the group. Ownership is then enforced by Apple's server, not by our app.

A second detail: a record and a zone can be in only **one** share. That decides how one habit reaches many groups (section 3.4).

---

## 1. Goal and scope

People in a group see each other's habits, check-ins and streaks, close to live, and join by an invite link.

| Feature | v1 of sharing | Later |
|---|---|---|
| Groups of people, invite link, join, leave, remove | yes | |
| Link my own habits into a group (different habits per person) | yes | |
| Live check-ins, personal streaks, leaderboard | yes | |
| Sleep pass/fail from Screen Time, shared as pass/fail only | yes | |
| Group flame (grows only when every counted member finishes) | yes | |
| Suggested goal template for a group | yes (simple) | richer rules |
| Pokes (push "go check in") | no | M9 |
| Reactions (emoji on a check-in) | no | M9 |
| Proof photos | no | later (storage, moderation, kids) |
| Android | no | out of scope, everyone is on iPhone |

---

## 2. Backend comparison (record; choice made)

Choice: **CloudKit**, because every member uses an iPhone. The other rows are kept as a record only.
The AWS account will not be used, so there is no AWS deep-dive.

| | CloudKit (shared zones + CKShare) | CloudKit public DB | Firebase | Supabase | AWS (Cognito + AppSync/API GW + Lambda + DynamoDB + SNS, or Amplify Gen 2) | Small custom server |
|---|---|---|---|---|---|---|
| Cost | $0 to us; data counts against the zone owner's iCloud storage, tiny here | $0 up to Apple's public quota | free tier, then per read/write | free tier, then ~$25/month | roughly $0-5/month at 10 users, ~$5-20 at 100, ~$20-80 at 1,000 (estimate, not priced) | VM ~$5-20/month + our time |
| Sign-in | the iCloud account, nothing to build | iCloud account | Sign in with Apple via Firebase Auth | Sign in with Apple | Cognito + Sign in with Apple | we build it |
| Android later | no native SDK | no | yes | yes | yes | yes |
| Offline + conflicts | local copy + `serverRecordChanged` merge; CKSyncEngine helps | same, weaker | good offline cache | weak offline | AppSync/DataStore offline, more setup | we build it |
| Push for pokes | CloudKit subscriptions, no APNs server | yes | FCM | needs extra service | SNS + APNs keys | APNs keys + code |
| Privacy | data in users' own iCloud; we cannot read it | we can read it | we hold it | we hold it | we hold it | we hold it |
| Work | medium (sharing UX, sync) | medium, no fine access control | medium | medium | high (IaC, IAM, auth, ops) | highest |
| Lock-in | Apple only | Apple only | Google | low (Postgres) | AWS | none |

Why the public database is not used: every record there is visible to every user of the app unless we add our own access
checks, which CloudKit's public DB does not give per group. Shared zones give per-group access for free.

---

## 3. Data model

### 3.1 Core idea

- A **group is a set of people**, not one goal.
- A **habit belongs to one member.** It has its own settings (for sleep: that member's bedtime and wake time).
- A member **links** any of their own habits into a group. Habits in a group can differ: I link "Exercise", Mom links "Sleep".
- One habit can be linked into **many groups**. There is **one result per habit per local day**. Every linked group sees the same result.
- The **personal streak belongs to the habit**. It is the same number in every group.
- The **group flame belongs to the group**. Each group has its own.

### 3.2 Records

| Record | Owner (only writer) | Lives in | Fields (short) | Seen by |
|---|---|---|---|---|
| `Habit` | the member | member's private zone `MyData` (not shared) | id, name, emoji, kind (`daily`/`sleep`), sleep settings (bedtime, wake, limit), timeZone | only the member |
| `DayResult` (canonical) | the member | `MyData` | habitID, localDate `YYYY-MM-DD`, status (`done`/`passed`/`failed`), settledAt | only the member |
| `Group` | group creator | creator's zone `G-<groupID>-hub`, shared to all members | id, name, emoji, createdAt, suggested goal (optional), rule `latestBedtime` (optional) | group |
| `Roster` entry | each member writes **their own** card, in their own zone (see 3.3) | member zone | memberID (iCloud user record ID), displayName, emoji avatar, joinedAt (UTC + their timeZone), leftAt?, memberZone share URL | group |
| `LinkedHabit` | the member | member's zone for that group `G-<groupID>-m-<me>` | habitID, emoji, display name, linkedAt, unlinkedAt?, privacy flags (`showHistory` default on, `showBedtime` default off), bedtime/wake only if `showBedtime` | group |
| `SharedResult` (mirror) | the member | member's zone for that group | habitID, localDate, status, streakShown, settledAt | group |
| `Reaction` (later) | the reactor | reactor's own member zone for that group | target result id, emoji | group |

What never leaves the phone: which apps were used, how long, any Screen Time token or `FamilyActivitySelection`,
the habit's full history when `showHistory` is off, and the bedtime/wake time unless `showBedtime` is on.

Sleep results: the group sees only `passed` or `failed` for a night. Never usage, never minutes, never apps.

### 3.3 Zone and share layout per group

For a group G with members A (creator), B, C:

```
A's private DB                      B's private DB                 C's private DB
  MyData            (not shared)      MyData       (not shared)     MyData       (not shared)
  G-hub   ── share S_hub, readOnly ─▶ seen by B, C
  G-m-A   ── share S_A,   readOnly ─▶ seen by B, C
                                      G-m-B ── share S_B, readOnly ─▶ seen by A, C
                                                                    G-m-C ── share S_C, readOnly ─▶ A, B
```

- `G-hub` (owned by the creator): the `Group` record and the creator's settings for it. Shared readOnly.
- `G-m-<member>` (owned by each member): that member's roster card, `LinkedHabit` records and `SharedResult` mirrors for this group.
  Shared readOnly with the other members.
- Every share is a **private** share (`publicPermission = .none`) except the invite share (below).
  Participants are added by the owner with `CKFetchShareParticipantsOperation` using `LookupInfo(userRecordID:)`,
  so only group members can accept.

How a member writes only their own check-ins: they only ever write to zones they **own**. Everyone else is a
readOnly participant there. This is enforced by Apple's server ([CKShare](https://developer.apple.com/documentation/cloudkit/ckshare)).

How members find each other's zones: each member's roster card holds the URL of their own `G-m-<member>` share.
The cards must be readable by all, so the **hub** needs one more channel. Two ways:

| Way | How | Trade-off |
|---|---|---|
| A. Hub is readWrite for members, holds only roster pointers | members write a small `RosterPointer {memberID, shareURL}` into the hub | any member could delete or edit a pointer. Readers verify each pointer: the fetched share's **owner** must equal the pointer's memberID, so a forged pointer cannot show fake results. Worst case is hiding someone, which the creator can repair. |
| B. Creator's phone copies pointers into the readOnly hub | a joiner sends their share URL to the creator's zone through their own zone; the creator's phone copies it into the hub | joins wait until the creator's phone is online |

Pick **A**, with the owner check on every read. Joins do not depend on the creator being online.

Invite link: the hub share `S_hub` starts with `publicPermission = .readOnly` while an invite is open, so anyone with
the link can accept it. The creator can close invites (set back to `.none`). On accept, the new member's phone:
1. reads the hub and the roster pointers;
2. creates its own `G-m-<me>` zone and private share, adds every current member as a readOnly participant;
3. writes its `RosterPointer` into the hub;
4. every other phone sees the new pointer (push), adds the new member as a participant to its own `G-m-<member>` share, and accepts the new member's share.

Fan-out cost: a group of N has N+1 shares. Each join touches N shares. With the 100-participant limit, groups are capped at
**20 members** in v1 to keep fan-out small (open question Q4).

### 3.4 One habit in many groups

A record or zone can be in only one share, so a habit cannot be "the same record" in several groups.

| Option | How | Write cost per habit per day | Privacy per group | Keeping copies equal |
|---|---|---|---|---|
| **1. Per-group zone with mirrored result (chosen)** | canonical `DayResult` in `MyData`; the phone writes one small `SharedResult` into each linked group's `G-m-<me>` | 1 + (number of linked groups) tiny records, e.g. 3 groups = 4 writes | yes, each group's mirror has its own flags | the mirror is derived from the canonical record with a fixed record name `r-<habitID>-<localDate>`, so rewriting it is idempotent; a reconcile pass on launch and after each settle rewrites any mirror that differs |
| 2. One share per habit, participants = everyone in all linked groups | habit zone shared to the union of members | 1 write | no: group A sees group B's people in the participant list, and one set of flags for all groups | n/a |
| 3. One "my data" zone shared to all my groups | | 1 write | no: every group sees every habit | n/a |

Option 1 is the only one that keeps "leaving one group must not touch the others" and per-group privacy.
The extra writes are a few small records a day, far below any rate limit.

Leaving group G: delete my `G-m-<me>` zone (removes my data from that group), remove my pointer, leave `S_hub`.
`MyData` and the other groups' zones are untouched.

### 3.5 Times per person

- Each member's habit has its own bedtime and wake time, in the member's own time zone.
- A group may set an optional rule, e.g. `latestBedtime = 01:00`. The editor won't let the member pick a later bedtime
  for a habit linked to that group. If a member's habit is linked to two groups with different rules, the strictest wins.
- The Screen Time check on each phone uses its owner's window and settles at its owner's wake time.
- The group sees only `passed`/`failed`. Bedtime is shown only if that member turned on `showBedtime` for that group (default off).

### 3.6 Group day and the group flame

A group day is a **calendar date** D (for example 2026-12-05). For each member, day D means **their own local** D.

- A member is **counted** on D if they have at least one habit linked to the group that is active on D
  (see the join rules in 3.7). A member with no linked habit does not count.
- A counted member **completes** D when every habit they linked to the group has a final result for local D that is `done` or `passed`.
- D is **final** once every counted member's results for D are settled. Daily habits settle at the end of the member's local D.
  Sleep habits settle at the member's wake time on local D+1.
- The flame grows by 1 on D if D is final and every counted member completed D.
- The flame breaks on D if D is final and any counted member did not complete it.
- A D with no counted member is a pause: no change.
- While D is not final the flame shows its value with a "waiting for Mom 🌙" hint.

Time zones: the date label is shared; each phone uses its owner's local date. A member in Tokyo finishes their D earlier than
a member in New York. D becomes final when the last member (usually the one furthest west, or with the latest wake time) settles.

Every phone computes the flame itself from the shared `SharedResult`, `LinkedHabit` and roster records. No phone writes the flame,
so there is nothing to conflict. All phones see the same records, so they get the same number.

### 3.7 When streaks start after joining (pure rules)

A new pure type `GroupStreakRules`, unit-tested like `StreakCalculator`:

- **Personal streak carries over.** Linking a habit never resets it. A 40-day habit shows 40 in the group.
- **Show my streak from before I joined** (per group, per habit, default on). When off, the group sees the run counted from
  the join date only. The habit's real streak is never changed.
- **The group flame starts at 0** when the group is created and never counts days before it existed.
- **Joining a group that already has a flame**: the flame keeps going. The new member is counted from their first full local day
  after joining. The join day neither breaks nor adds.
- **Linking a habit mid-day**: the habit counts from the next full local day.
- **Leaving or unlinking**: the member or habit stops counting from the next day. On the leave day itself, it counts only if it was
  already completed; an unfinished leave day is skipped. It never breaks the flame. (Open question Q6.)

Test cases to write:

| # | Case | Expected |
|---|---|---|
| 1 | link a habit with a 40-day streak | group shows 40 |
| 2 | same, `showHistory` off, joined 3 days ago, done all 3 | group shows 3 (or 4 with today done); real streak still 40/41 |
| 3 | join a group whose flame is 10, on day D | D: flame unaffected by the new member; D+1: new member counted |
| 4 | join day: new member does nothing on D | flame still grows on D if the others completed |
| 5 | link a 2nd habit at 15:00 on D, not done on D | D not broken by that habit; D+1 needs both habits |
| 6 | member leaves on D after finishing | D counts them; D+1 not counted |
| 7 | member leaves on D before finishing | D skips them, flame does not break |
| 8 | unlink one of two habits | from D+1 only the other habit counts |
| 9 | everyone unlinks | days are pauses, flame unchanged |
| 10 | Tokyo + New York members | D final only after NY's settle; both use local D |
| 11 | sleep habit, wake 07:00 local | D settles at 07:00 on D+1 local; flame for D waits for it |
| 12 | member moves time zone mid-streak | their local dates follow the device; no double or lost day (uses the date written on the result) |
| 13 | DST night | settle time uses real clock time (existing `SleepSettler` tests) |
| 14 | group created today | flame 0; past days never count |

---

## 4. Privacy and safety

- **Least data**: only display name, emoji avatar, linked habit name and emoji, daily status, the shown streak, and
  optional bedtime (opt-in). No email, phone number or contacts are stored by us.
- **Never leaves the device**: Screen Time usage, app tokens, the app picker selection, the unshared habit history,
  any habit not linked to a group.
- **Who can read**: only accepted participants of each share. Private shares after the invite closes.
- **Encryption**: use CloudKit encrypted fields (`encryptedValues`) for display name and habit names
  ([CloudKit overview](https://developer.apple.com/icloud/cloudkit/)).
- **Kids in family groups**: every member needs their own iCloud account. Children's accounts come from Family Sharing.
  No public links for groups with children: invite links close after first use by default (open question Q3).
  No photos, no free text chat in v1, so there is nothing to moderate.
- **Leaving a group**: delete my `G-m-<me>` zone and pointer, leave the hub share. Others immediately stop seeing my data.
- **Removing a member** (creator only): remove them from `S_hub` and delete their pointer. Each other phone removes them
  from its own share. Their own zone is theirs; it stops being read.
- **Deleting all data**: one button deletes `MyData` and every `G-m-<me>` zone, and leaves every share.
  If I created a group, it asks to pass it on (open question Q5) or close it (deletes the hub).
- **App Store privacy label**: data lives in the users' own iCloud and we cannot read it, so under Apple's definition of
  "collect" ([App privacy details](https://developer.apple.com/app-store/app-privacy-details/)) the label is likely
  "Data Not Collected". This must be confirmed by the user before submission.

---

## 5. Invite flow and UX

1. **Create group**: name, emoji, optional suggested goal ("Sleep on time", optional latest bedtime). Then "Link your habits":
   a list of my habits with switches, plus "Add the suggested goal" (one tap creates my own habit from the template).
2. **Share link**: `ShareLink` with a `CKShare` transfer representation, or `UICloudSharingController` for managing people.
   v1 uses `UICloudSharingController` for invite and manage, because it handles participants and permissions.
3. **Before joining**, the person sees: group name, emoji, who is in it (names only), the suggested goal, and a plain line
   about what the group will see ("pass or fail per day, never which apps"). Buttons: Join, Not now.
4. **Accept**: the system opens the app (`CKSharingSupported` = true). The app runs the join steps in 3.3 and then shows
   "Link your habits". Joining with no linked habit is allowed; that person is not counted for the flame.
5. **No iCloud**: show "Sign in to iCloud in Settings to join groups". The app works fully local without iCloud; groups stay demo-only.
6. **Group screen**: leaderboard by streak days; each row shows the member's linked habits as emoji with today's state
   (✓ done, 🌙 waiting, ✗ missed). The flame at the top with "waiting for ..." when the day is not final.
7. **Per-group privacy**: on each linked habit: "Show my streak from before I joined" (on), "Show my bedtime" (off).

---

## 6. Fit with the current code

Today: `FunStreakRepository` loads and saves one `AppData` JSON file. A `FriendGroup` has **one** `habitID` and placeholder
`Member`s. Screen Time writes **one** night record per device (`AppGroupNightStore`: `failedNights`, `endedNights`, `currentNight`).

Changes:

| Part | Now | After |
|---|---|---|
| Group | `FriendGroup{habitID, members}` | `Group{id, name, emoji, createdAt, suggestedGoal?, latestBedtime?}` + `Membership{memberID, joinedAt, leftAt?}` + `GroupLink{habitID, groupID, linkedAt, unlinkedAt?, showHistory, showBedtime}` |
| Check-ins | `CheckIn{habitID, memberID, day}` | `DayResult{habitID, localDate: String, status, settledAt}` for my habits; remote members' results are read-only `SharedResult`s |
| Night store | one set of nights per device | keyed **per habit**: `failed[habitID]`, `ended[habitID]`; the extension already has one `DeviceActivityName` per habit (`sleep.<uuid>`), so it can key by it |
| Repository | `load()/save(AppData)` | keep `FunStreakRepository` for local data; add `GroupSync` protocol: `publish(results:)`, `groups`, `remoteResults(group:)`, `join(url:)`, `leave(group:)`. `LocalOnlyGroupSync` (demo) and `CloudKitGroupSync` (CKSyncEngine) conform |
| Flame and streak in group | computed from one habit | `GroupStreakRules` (pure) over `SharedResult` + memberships + links |

Migration of local JSON (one-time, on first launch of the new version, keep a backup copy of the old file):

- Each old `CheckIn` for the owner (`AppData.meID`) becomes a `DayResult` with the day as a local `YYYY-MM-DD`.
- Each old `FriendGroup` becomes a **local demo group**: `Group` + a `GroupLink` for the owner's habit, `linkedAt` = group's first check-in or now.
- Placeholder members stay as **demo members** marked `isDemo`, each with one demo link to the same habit, and their toggled check-ins
  become demo results. Demo groups never sync. A banner offers "Make this a real group": it creates a real group from the name and
  emoji, links my habit, and drops the demo members (they can be invited for real).
- Old night records become `failed[habitID]` for every current sleep habit (they were shared before).

---

## 7. Milestones

Each milestone ends with tests passing and something to see. Times are rough, for one developer with the current codebase.

| # | Milestone | What you can test | Time |
|---|---|---|---|
| M1 | **New local model**: people-groups, `GroupLink`, `DayResult`, per-habit night store, migration with backup; demo groups keep working | unit tests for migration (old JSON fixture -> new model), per-habit nights, demo group screens unchanged | 1-1.5 days |
| M2 | **`GroupStreakRules`** pure type: personal streak in group, show-history option, flame, join/link/leave rules, time zones, sleep settle | the 14 cases in 3.7 as unit tests | 1 day |
| M3 | **Group UI on local data**: create group, link several habits, suggested goal template, leaderboard with per-member habits, flame with "waiting" | UI test with demo members | 1 day |
| M4 | **CloudKit spike on 2 real iPhones** (needs the user): container, one private zone, read-only zone share, accept by link, owner-added participant, push via subscription | manual checklist on 2 Apple IDs; confirms the private-share and readOnly assumptions | 0.5-1 day |
| M5 | **CloudKitGroupSync with CKSyncEngine**: `MyData` sync, publish `SharedResult` mirrors, reconcile pass, fetch remote zones | unit tests with a fake sync; device test with 2 Apple IDs | 2-3 days |
| M6 | **Invite and join**: hub share, invite link, join steps, roster pointers with owner check, fan-out of participants | 2 devices: A creates, B joins by link, both see each other within seconds | 1.5-2 days |
| M7 | **Leave, remove, delete all data**, close invites, creator hand-off rules | 3 devices or 3 Apple IDs (2 devices + simulator with iCloud for reading) | 1 day |
| M8 | **Production readiness**: schema deploy to Production, privacy texts in en + zh-Hans, App Store privacy answers draft, error and no-iCloud states | TestFlight build against Production schema | 1 day |
| M9 | Later: pokes and reactions (silent push via subscription + local notification) | 2 devices | 1-1.5 days |

Total for M1-M8: about 9-12 working days.

---

## 8. CloudKit details

### 8.1 CKSyncEngine vs by hand

| | CKSyncEngine | By hand (operations) |
|---|---|---|
| Min OS | iOS 17, same as the app | any |
| Scheduling, retries, rate limits, account changes | done for us | we write it |
| Subscriptions | creates the `CKDatabaseSubscription` itself | we create and track it |
| Conflicts (`serverRecordChanged`) | **we** still resolve | we resolve |
| Batching | 250 records per request, batch builder provided | we split |
| State | we persist its opaque state | we persist change tokens |

Pick **CKSyncEngine**: one engine for the private database, one for the shared database.
Sharing (creating shares, adding participants, accepting) is still done with normal operations next to it.

### 8.2 Live updates and pokes

- Database subscriptions on the private and the shared database (CKSyncEngine makes them). Silent pushes; then fetch changes.
- Notifications are coalesced, so they are a hint, not data ([CKDatabaseSubscription](https://developer.apple.com/documentation/cloudkit/ckdatabasesubscription)).
- Needs the Background Modes capability: Remote notifications.
- Pokes (later): a `Poke` record written into **my own** member zone for that group, addressed to a member; their phone gets the
  silent push, sees the new poke and shows a local notification. No APNs server. Rate-limit pokes in the app (for example 1 per person per day).

### 8.3 Two phones edit offline

- Each record has one writer (its owner), so two **people** never write the same record.
- One person on two devices (iPhone + iPad) can: last settle wins is wrong for results, so merge rules:
  - `DayResult`: `failed` beats `passed` beats `done` beats nothing for the same habit and date (a fail is never lost). Then `settledAt` latest.
  - `Habit` settings: field-by-field, newest change time wins.
  - Merge into the server copy from `serverRecordChanged`, then save again ([CKError.serverRecordChanged](https://developer.apple.com/documentation/cloudkit/ckerror/code/serverrecordchanged)).
- Mirrors are rewritten from the canonical result, so they always end equal.
- Screen Time runs on one device only (the iPhone with the habit's monitor). Other devices do not settle sleep.

### 8.4 Limits and quotas

- 100 participants per share ([CKShare](https://developer.apple.com/documentation/cloudkit/ckshare)); the plan caps groups at 20.
- 250 records per request ([CKSyncEngine](https://developer.apple.com/documentation/cloudkit/cksyncengine-5sie5)).
- Shared data uses the **owner's** iCloud storage. A year of daily results for 5 habits in 3 groups is well under 1 MB.
- `requestRateLimited` and `zoneBusy` are retried by CKSyncEngine.
- Every participant needs an active iCloud account.

### 8.5 Development vs Production schema

- Build and test against **Development**. Record types are created automatically there on first save.
- Before TestFlight/App Store, **deploy the schema** to Production in CloudKit Console. Production is additive only:
  record types and fields can't be deleted later, so name fields carefully
  ([Deploying a schema](https://developer.apple.com/documentation/cloudkit/deploying-an-icloud-container-s-schema)).
- Indexes needed: queryable `recordName` for change fetches is default; add indexes only for any queries we add.
- Reset Development between big model changes.

---

## 9. What the user must do on Apple's side

| Item | Needs the user |
|---|---|
| Use the Individual team **8GJMM3BB96** for signing (not the free Personal Team) | yes |
| Add the iCloud capability with CloudKit and create container `iCloud.com.christinezhou.funstreak` (Xcode does it on click) | yes |
| Add Background Modes: Remote notifications | yes (Xcode click; I can prepare the change) |
| Two real iPhones (or one iPhone + one iPad) signed in to **two different Apple IDs**, iCloud Drive on | yes |
| Run M4 and M6 checklists on those devices | yes |
| Deploy the schema to Production in CloudKit Console before TestFlight | yes |
| App Store privacy answers in App Store Connect | yes |
| Family Controls (Distribution) request for the app and the monitor extension (already needed for Screen Time) | yes |
| A child account through Family Sharing, if kids should be tested | yes |

---

## 10. Risks and open questions

Risks:

1. **Private share + programmatic accept**: the plan relies on owners adding participants by user record ID and the other phone
   accepting without a link tap. Docs say a private share can be accepted once the owner adds the person; M4 must confirm this works
   without a second link for each member zone. Fallback: each member zone uses a readOnly link share whose URL is only in the hub.
2. **Roster pointer tampering** in a readWrite hub: limited to hiding members; readers verify share owners. Acceptable for family use.
3. **Fan-out at join** grows with group size; fine at 20, slow at 100.
4. **Owner leaves**: the hub belongs to the creator. If the creator leaves or deletes their data, the group ends unless handed off (Q5).
5. **Push timing**: silent pushes are coalesced and may be delayed; "live" means seconds to minutes.
6. **Clock and time-zone tricks**: a member can change the phone's time zone to gain a day. v1 accepts this for family use.

Open questions for the user:

| # | Question | My default |
|---|---|---|
| Q1 | Roster pointers: readWrite hub with owner checks (A) or creator-copied pointers (B)? | A |
| Q2 | Use `UICloudSharingController` (Apple's standard screen) or our own invite screen with `ShareLink`? | Apple's screen in v1 |
| Q3 | Invite links: close after first join, after 7 days, or stay open until closed? | close after 7 days, creator can reopen |
| Q4 | Max group size | 20 |
| Q5 | When the creator leaves: pass the group to the next oldest member (needs rebuilding the hub) or end the group? | end the group in v1, hand-off later |
| Q6 | Leave day: counts if done, skipped if not (as written) or always skipped? | as written |
| Q7 | A day with no counted members: pause (as written) or break? | pause |
| Q8 | Strictest latest-bedtime rule wins when a habit is in two groups with different rules? | yes |
| Q9 | Privacy label "Data Not Collected": confirm after reading App Store Connect questions | confirm at M8 |
| Q10 | Are pokes and reactions wanted in the first TestFlight, or after? | after (M9) |
