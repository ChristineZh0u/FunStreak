# Fun Streak: plan for real sharing with family and friends

Status: **v2**, after review (`docs/SHARING_PLAN_REVIEW.md`, points 1-43) and the user's decisions D1-D7.
Approved for building. M0 (spike code), M1 and M2 are built next; M3 sync waits for the M0 spike log from real phones.
No Apple-side resources exist yet. Nothing is ever created in CloudKit **Production** during development.

Backend: **CloudKit** (all members use iPhones), shared record zones with `CKShare`.

Apple documentation read for this plan (opened and read):

- [Sharing CloudKit data with other iCloud users](https://developer.apple.com/documentation/cloudkit/sharing-cloudkit-data-with-other-icloud-users)
- [CKShare](https://developer.apple.com/documentation/cloudkit/ckshare) (one share per record or zone; 100 participants; write permission covers every record in the share)
- [CKShare init(recordZoneID:)](https://developer.apple.com/documentation/cloudkit/ckshare/init(recordzoneid:))
- [CKFetchShareParticipantsOperation](https://developer.apple.com/documentation/cloudkit/ckfetchshareparticipantsoperation) (private share: owner adds people first)
- [CKUserIdentity.LookupInfo](https://developer.apple.com/documentation/cloudkit/ckuseridentity/lookupinfo-swift.class) (by email, phone or user record ID)
- [CKAcceptSharesOperation](https://developer.apple.com/documentation/cloudkit/ckacceptsharesoperation)
- [CKSyncEngine](https://developer.apple.com/documentation/cloudkit/cksyncengine-5sie5) (iOS 17+, 250 records per request, own database subscription, account-change events, no automatic `serverRecordChanged` handling)
- [CKDatabaseSubscription](https://developer.apple.com/documentation/cloudkit/ckdatabasesubscription) (private and shared databases; coalesced silent pushes)
- [CKError.serverRecordChanged](https://developer.apple.com/documentation/cloudkit/ckerror/code/serverrecordchanged)
- [Deploying an iCloud container's schema](https://developer.apple.com/documentation/cloudkit/deploying-an-icloud-container-s-schema) (Production schema is additive: deployed types and fields can't be deleted; Reset Development)
- [CloudKit overview](https://developer.apple.com/icloud/cloudkit/)
- [App privacy details](https://developer.apple.com/app-store/app-privacy-details/) (definition of "collect")

Not checked against Apple pages (review point 7): CloudKit quota numbers. Data sizes below are our own estimates.

---

## 0. What the docs and the review changed

1. Write permission on a share covers **every** record in it ([CKShare](https://developer.apple.com/documentation/cloudkit/ckshare)).
   So each member writes only into zones **they own**, shared **read-only** with the group. Apple's server enforces it.
2. A record or zone is in only **one** share. One habit reaches several groups through per-group copies of its day results (§3.5).
3. A read-only invite link cannot let a joiner write (review 2). Joiners write into a separate **door** zone (§3.4).
4. Anyone holding a link must not see the group (review 8, D2). New joiners are **pending** until approved.
5. Leaving deletes the leaver's zone, which would rewrite the flame's history (review 9, D4). A **FlameDay ledger** keeps it.
6. A day needs an end even if someone never opens the app (review 10, D1): final at local end of day **+ 36 h**.

---

## 1. Goal and scope

People in a group see each other's habits, check-ins and streaks, close to live, and join by invite link plus approval.

| Feature | Sharing v1 | Later |
|---|---|---|
| Groups of people, invite link, approval, leave, remove, hand-off | yes | |
| Link my own habits (different per person; one habit in many groups) | yes | |
| Check-ins, personal streaks, leaderboard by streak days | yes | |
| Sleep pass/fail from Screen Time (pass/fail only) | yes | |
| Group flame + anonymous FlameDay ledger | yes | |
| Suggested goal template | yes | |
| Report or remove a member, support link, privacy policy URL (review 25) | yes | |
| Pokes, reactions | no | after first TestFlight (Q10) |
| Proof photos, Android, local-only mode (D7) | no | not planned |

---

## 2. Backend comparison (record; choice made)

Choice: **CloudKit**, because every member uses an iPhone. AWS, Firebase and Supabase are kept only as a record.
The AWS account will not be used.

| | CloudKit shared zones | CloudKit public DB | Firebase | Supabase | AWS (Cognito, AppSync/API GW + Lambda, DynamoDB, SNS; or Amplify Gen 2) | Custom server |
|---|---|---|---|---|---|---|
| Cost | $0 to us; owner's iCloud storage | $0 within Apple quota | free tier, then usage | free tier, then ~$25/mo | rough estimate $0-5 / $5-20 / $20-80 a month at 10 / 100 / 1,000 users | ~$5-20/mo + time |
| Sign-in | iCloud account | iCloud | Sign in with Apple | Sign in with Apple | Cognito + Sign in with Apple | build it |
| Android | no | no | yes | yes | yes | yes |
| Offline + conflicts | local cache + merge | weaker | good | weak | AppSync offline, more setup | build it |
| Push | subscriptions, no server | yes | FCM | extra service | SNS + APNs | APNs + code |
| Privacy | users' own iCloud; we can't read it | we can read it | we hold it | we hold it | we hold it | we hold it |
| Work | medium-high (sharing UX, sync) | medium | medium | medium | high | highest |
| Lock-in | Apple | Apple | Google | low | AWS | none |

---

## 3. Data model

### 3.1 Core idea

- A **group is a set of people**. It has an optional **suggested goal** (template, e.g. "Sleep on time" with an optional latest bedtime).
- A **habit belongs to one member**, with that member's own settings (sleep: their own bedtime and wake time, their time zone).
- A member **links** any of their own habits into a group. Links differ per person. One habit can be in many groups.
- **One result per habit per local day**, written once by the owner, seen by every linked group.
- The **personal streak belongs to the habit** (same number everywhere). The **group flame belongs to the group**.

### 3.2 Keys and time

- `localDay` is a calendar date string `YYYY-MM-DD` in the **owner's** time zone at the moment of the result.
- Daily habits: the day the check-in happened.
- Sleep habits: the **night start date** (review 15). A night is named by the evening it begins. Tapping "going to bed" at
  00:20 belongs to the previous date. Rule: night key = local date of (time − 12 h).
- Every result stores its `timeZoneID` (review 15).
- Bedtimes after midnight are allowed (D6), up to **03:00**. Wake time is the next wake time after bedtime.
  M1 removes the before-midnight shortcut from `SleepSettler`.

### 3.3 Records

| Record | Only writer | Zone | Fields | Seen by |
|---|---|---|---|---|
| `Habit` | member | `MyData` (private, not shared) | id, name, emoji, kind, sleep settings | member |
| `DayResult` | member | `MyData` | habitID, localDay, status (`none`/`done`/`passed`/`failed`), updatedAt, timeZoneID, settled | member |
| `Group` | current group owner | `G-hub` (read-only share) | id, name, emoji, createdAt, createdDay, suggestedGoal?, latestBedtime? | approved members |
| `DoorInfo` | group owner | `G-door` (invite share, read-write) | group name, member count only | anyone with the open link |
| `JoinRequest` | the joiner | `G-door` | displayName, member-zone share URL; CloudKit's `creatorUserRecordID` identifies the joiner | members |
| `Approval` | the approving member | approver's own member zone | approved user record ID, at | members |
| `MemberCard` | member | `G-m-<me>` (read-only share) | displayName, emoji, joinedAt, joinDay, timeZoneID, leftDay? | approved members |
| `Heartbeat` | member | `G-m-<me>` | lastSeenLocalDay, at | approved members |
| `LinkedHabit` | member | `G-m-<me>` | habitID, emoji, name, linkedDay, unlinkedDay?, showHistory (on), showBedtime (off), bedtime/wake only if shown | approved members |
| `SharedResult` | member | `G-m-<me>` | habitID, localDay, status, updatedAt, timeZoneID, settled | approved members |
| `FlameDay` | each member, write-once | `G-m-<me>` (copy per member) | localDay, countedMembers, complete | approved members |

No stored streak numbers (review 16). Readers compute streaks from `SharedResult`s. With `showHistory` off, only results
from `linkedDay` on are mirrored. Turning it off deletes older mirrors; turning it on backfills them.

Never shared: Screen Time usage, app tokens, the app picker selection, any habit not linked, bedtime unless `showBedtime`.
Sleep results are only `passed`/`failed`.

### 3.4 Zones and shares per group

For a group G with an owner A and members B, C:

| Zone | Owner | Share | Who is in it |
|---|---|---|---|
| `G-hub` | group owner | private, read-only | approved members |
| `G-door` | group owner | `publicPermission = .readWrite` **only while an invite is open** | joiners with the link |
| `G-m-A`, `G-m-B`, `G-m-C` | each member | private, read-only | approved members |
| `MyData` | each member | not shared | the member only |

`Group` and the join requests live in different zones (review 18), so a joiner with write access to the door cannot touch
the `Group` record. Every hub and door record is checked against CloudKit's `lastModifiedUserRecordID`.
CloudKit sets that field, so a client cannot forge it.

**Invite and approval (D2, review 2, 3, 4, 8, 19, 35, 36):**

1. The owner taps Invite. Their phone opens `G-door` (sets `.readWrite`) and shares the link through the share sheet.
2. The joiner taps the link. The app accepts the door share (`CKFetchShareMetadataOperation` + `CKAcceptSharesOperation`).
   The joiner now sees only `DoorInfo`: group name and member count.
3. The joiner's phone creates `G-m-<joiner>` and its private share, then writes a `JoinRequest` with that share URL into the door.
   The joiner's user record ID comes from the request's `creatorUserRecordID` (review 3).
4. The door closes after the first join (review 36): the owner's phone sets `publicPermission = .none` when it sees a request.
   A new link can be shared any time (a new door share).
5. Every member sees the joiner as **pending**. Any approved member or the owner taps **Allow**. That writes an `Approval`
   into the approver's own member zone.
6. A phone adds the joiner as a participant to its own `G-m-<me>` share **only if** a valid `Approval` exists: written in an
   approved member's own zone, with `lastModifiedUserRecordID` equal to that member (review 19).
   Adding someone who is already a participant is skipped, so concurrent adds are safe (review 22).
7. The group owner's phone adds the joiner to `G-hub`.
8. Each phone reads the joiner's share URL from the `JoinRequest`, then fetches its metadata and accepts it (review 4).
   It also checks that the share's **owner** equals the request's `creatorUserRecordID` and the approved ID (review 19).
9. The joiner's phone, seeing participants added, accepts every member share and the hub through URLs in `MemberCard`s.

Adding a participant sends no notice by itself (review 4). The URL travels through the door or member cards. M0 tests this.

Group size cap: **20 members** (Q4). A join touches about 20 shares.

### 3.5 One habit in many groups

| Option | Write cost per habit per day | Per-group privacy | Copies equal |
|---|---|---|---|
| **Per-group mirror (chosen)** | 1 canonical + 1 per linked group | yes | fixed record name `r-<habitID>-<localDay>`; idempotent rewrite; reconcile on launch and after each settle |
| One share per habit, union of members | 1 | no | n/a |
| One zone for all my groups | 1 | no | n/a |

Leaving one group deletes only that group's `G-m-<me>`. `MyData` and other groups are untouched.

### 3.6 Times per person

- Each member's habit keeps its own bedtime and wake time in their own time zone.
- A group may set `latestBedtime` up to **03:00** (D6). The habit editor refuses a later bedtime for a habit linked to that group.
  When two groups disagree, the strictest wins, and the editor names the group that set it (Q8).
- Screen Time runs only on the owner's iPhone, in the owner's window, and settles at the owner's wake time.
- The group sees `passed`/`failed`. Bedtime is visible only if `showBedtime` is on for that group (default off).
- Sleep results arrive late (review 13). The result is settled when the app next runs after wake time.
  Plan: a `BGAppRefreshTask` near wake time, and a local notification "Good morning, open to keep your streak".
  The UI treats "waiting" as normal. `FunStreakMonitor` never calls CloudKit (extension memory and time limits).

### 3.7 Final days, the flame and the ledger

A group day is a date label D. For each member it means **their own local** D.

**Counted member on D:** approved, joined before D (first full local day after joining), not left before D,
not inactive on D, and with at least one linked habit active on D.

**Inactive (D1):** no heartbeat on any of the 3 local days before D, counting only days on or after their join day.
Inactive members show greyed out and are not counted. Returning on day R counts from R + 1.

**Member day final (D1):** when each active link has a settled result for D, or when their local end of D **+ 36 h** has passed.
After the timeout, a missing result is a miss.

**Group day final:** when every counted member's day is final. A day with no counted member is a pause (Q7).

**Flame:** starts at 0 when the group is created. For each final day in order: pause if nobody counted, +1 if every counted
member completed all their active links, otherwise back to 0. A non-final day shows "waiting for …".

**FlameDay ledger (D4, review 9):** when a group day becomes final, each phone writes `FlameDay{localDay, countedMembers, complete}`
once into its own member zone. Entries are write-once (review 11). The flame is computed from the ledger for every ledger day,
so a leaver's deleted zone never rewrites history. New members copy the approver's ledger. If two copies disagree, the entry
created first wins.

**Write-once results (review 11):** once a member's day is final, later changes to that day's results are ignored by readers.

**Merge for one person's two devices (review 12):** results store an explicit `none` and `updatedAt`.
Before settling: latest write wins (so an un-check wins if later). After settling: `failed` beats everything (a fail is never lost).

### 3.8 Join, link and leave rules (pure, `GroupStreakRules`)

- Linking never resets the personal streak (a 40-day habit shows 40).
- "Show my streak from before I joined" (per group, per habit, default on). Off: the group sees the run counted from the join day.
- A new member counts from the first full local day after joining; the join day neither breaks nor adds.
- A habit linked mid-day counts from the next full day.
- Leaving or unlinking on D: counts on D only if already done; otherwise D skips them. Never breaks the flame (Q6).
- Leaving deletes the leaver's zone and results. The anonymous ledger keeps the flame (D4).

### 3.9 Tests (pure, M1)

| # | Case |
|---|---|
| 1 | link a habit with a 40-day streak → group shows 40 |
| 2 | showHistory off, joined 3 days ago → group shows days since join; real streak unchanged |
| 3 | join mid-flame on D → D unaffected, counted from D + 1 |
| 4 | join day with nothing done → flame still grows |
| 5 | link a 2nd habit at 15:00 → needed from D + 1 |
| 6 | leave on D after finishing → counted D, gone D + 1 |
| 7 | leave on D before finishing → D skips them, no break |
| 8 | unlink one of two habits |
| 9 | everyone unlinked → pauses |
| 10 | Tokyo + New York → D final after NY settles; both local D |
| 11 | sleep night settles at wake time on D + 1 |
| 12 | time-zone move mid-streak; date-line flight with 0 or 2 nights in one calendar day |
| 13 | DST nights |
| 14 | group created today → flame 0 |
| 15 | final-day timeout: missing result after end + 36 h is a miss |
| 16 | inactive after 3 days without heartbeat; returns, counted from next day |
| 17 | write-once: a change to a final day is ignored |
| 18 | merge: un-check wins before settle; fail wins after settle |
| 19 | ledger keeps the flame after a member's results disappear |
| 20 | bedtime 00:30 and 02:59; 03:00 rule; later bedtime refused; strictest group wins with its name |
| 21 | night key: tap at 00:20 belongs to the previous date |
| 22 | migration: v1 JSON → v2; corrupt and partial JSON keeps a backup |
| 23 | pending member is not counted and sees no results |

Tests that need sync (M3+, with the in-memory fake): concurrent joins, removal while a phone is offline, hub deletion and
rebuild, account switch, two devices of one user, forged join request, sleep result published late.

---

## 4. Privacy and safety

- **Least data:** display name, emoji, linked habit names and emojis, day status, optional bedtime. No email or phone.
- **Where data lives (D7, review 24):** all habit data stays in the user's own iCloud account (CloudKit private database)
  and nowhere else. Shared data is in the sharer's iCloud and visible only to the group's approved members.
  There is no local-only mode in v1. Screen Time usage, app tokens and the app picker selection never leave the iPhone.
- **Encrypted fields:** use `encryptedValues` for names. Whether it works in shared zones is unconfirmed (review 5). M0 tests it.
- **Approval (D2):** pending joiners see only the group name and member count.
- **Children (D5):** Fun Streak is **not** a Kids-category app. Approval is the control. A child in a group shares their
  display name, linked habit names and emojis, and pass/fail per day with approved members. Never usage, apps or location.
  Legal review (COPPA in the US, GDPR-K in the EU) is an **open item before App Store release**. It does not block development.
- **Leaving (D4):** confirmation text in English and Chinese: "Your results in this group will be deleted. The group keeps
  only an anonymous record of which days the flame grew." / "你在这个小组里的记录会被删除。小组只保留匿名的火焰记录：哪些天火焰增长了。"
- **Removing a member:** removal waits until each member's phone has removed them from its own share (review 17).
  The UI shows "removal pending". For a child, rotate: recreate the member zone and share without that person.
- **Report or remove (review 25):** group screen menu "Report or remove member", a support link, a privacy policy URL.
- **Delete all data:** deletes `MyData` and every zone I own, and leaves every share. Copies already cached on other
  members' phones may remain until they sync (review 28).
- **App Store label (review 27, Q9):** likely "Data Not Collected", because we can never read private or shared zones.
  Check the App Store Connect questions **early**, in M2, and again if analytics, crash reports or public records are added.

---

## 5. UX

1. **No iCloud, first run:** "Sign in to iCloud in Settings to use groups. Your own habits still work." (M2)
2. **Create group:** name, emoji, optional suggested goal with optional latest bedtime (≤ 03:00). Then "Link your habits".
3. **Invite:** share sheet with the door link. One join per link; "Share a new link" afterwards.
4. **Pending (joiner):** group name, member count, "Waiting for someone in the group to let you in".
5. **Pending (members):** a banner "Ana wants to join. Allow / Decline".
6. **Group screen:** flame on top ("waiting for …" when not final); leaderboard by streak days; each row shows that member's
   linked habit emojis with today's state (✓ done, 🌙 waiting, ✗ missed). Inactive members greyed out.
7. **Per link privacy:** "Show my streak from before I joined" (on), "Show my bedtime" (off).
8. **Leave:** confirmation from §4. **End group:** a separate, explicit action for the owner.
9. **Approval UI** is our own screen (review 35); `UICloudSharingController` can't enforce approval.

---

## 6. Fit with the current code

| Part | Now | After M1 |
|---|---|---|
| Group | `FriendGroup{habitID, members}` | `Group` + `Membership` (state, joinDay, leftDay, heartbeat days, timeZoneID) + `GroupLink` |
| Results | `CheckIn{habitID, memberID, day: Date}` | `DayResult{memberID, habitID, localDay, status, updatedAt, timeZoneID, settled}` |
| Night store | one set of nights per device | keyed per habit (`sleep.<habitID>` activity name) |
| Sleep window | bedtime before midnight | bedtime up to 03:00 after midnight |
| Sync | none | M3: `GroupSync` protocol, in-memory fake, then CloudKit |

**Migration (M1):** on first launch, the old file is copied to `funstreak.v1.backup.json`. Owner check-ins become `DayResult`s.
Each old group becomes a **demo group** with the owner's link to the old habit and its placeholder members as **demo members**
linked to the same habit. Old global night records apply to every sleep habit. A corrupt or partial file: the backup is
kept, readable parts are used, and the app starts with what it could read.

Demo groups never sync. A banner later offers "Make this a real group".

---

## 7. Milestones

| # | Milestone | Testable result | Time |
|---|---|---|---|
| M0 | **CloudKit spike**: hidden DEBUG screen, logs pass/fail per check; `docs/M0_SPIKE.md` | user runs on 2 iPhones, sends the log | code 0.5 d, user 1 h |
| M1 | **Local model + all pure rules** (streak, flame, ledger, join/leave, timeout, inactive, write-once, merge, night key, after-midnight bedtimes, migration) | tests 1-23 | 2-3 d |
| M2 | **Group screens on local data**: people-groups, link habits, suggested goal, pending/approval, inactive, no-iCloud first run; App Store label questions checked | UI on demo data | 1.5-2 d |
| M3 | **Sync protocol + in-memory fake**, then CloudKit with CKSyncEngine (private + shared engines, conflicts, zone deletion, account change) | fake-backed tests; then 2 devices | 4-6 d |
| M4 | **Invite, door, approval, join** | 2 devices | 3-4 d |
| M5 | **Leave and remove** (removal pending, rotation) | 2-3 devices | 1 d |
| M6 | **Hand-off** (D3: oldest member rebuilds the hub from cached rosters) and **End group** | 3 devices | 1 d |
| M7 | **Delete all data** | 2 devices | 0.5 d |
| M8 | **Production readiness**: Reset Development, deploy schema, privacy texts en + zh-Hans, report/support/privacy links, label answers | TestFlight | 1 d |
| M9 | Pokes, reactions (later) | 2 devices | 1-1.5 d |

M3 does not start until the M0 log is back.

---

## 8. CloudKit details

### 8.1 CKSyncEngine

One engine for the private database, one for the shared database. Sharing operations (create, add participant, accept)
run next to them. We resolve `serverRecordChanged` ourselves with the merge rule in §3.7.

### 8.2 Live updates

CKSyncEngine creates database subscriptions. Pushes are hints; fetch changes after each. Needs Background Modes:
Remote notifications. Pokes (later) are records in the poker's own member zone, shown as a local notification.

### 8.3 Account changes and new phones (review 21)

Signing out or switching Apple ID clears the previous account's cache (CKSyncEngine `accountChange` event), with a test.
A new phone or restore gets `MyData` back from iCloud. Screen Time selections and the night store do **not** come back;
the app asks to pick apps again.

### 8.4 Limits

100 participants per share (cap 20). 250 records per request. Shared data uses the owner's iCloud storage; our estimate is
well under 1 MB per member per year (not checked against Apple's quota page).

### 8.5 Development vs Production (review 7)

Development builds use the Development environment (set in the entitlements). TestFlight and App Store builds use Production.
Groups and share links made on a development build **cannot** move to TestFlight. Before the first TestFlight test:
Reset Development, deploy the schema, start fresh groups. Production schema changes are additive only.

---

## 9. Needs the user

| Item | When |
|---|---|
| Signing with the Individual team **8GJMM3BB96**, including the App Group and the monitor extension (review 32) | before M0 run |
| iCloud container `iCloud.com.christinezhou.funstreak` (Xcode creates it on first signed build) | M0 run |
| Two iPhones with **two different Apple IDs**, iCloud on | M0 run |
| Run `docs/M0_SPIKE.md`, send the log | M0 |
| Request **Family Controls (Distribution)** now; approval can take weeks (review 32) | now |
| Check App Store Connect privacy questions early | M2 |
| Legal review COPPA / GDPR-K | before App Store |
| Deploy schema to Production, privacy policy URL, support link | M8 |

---

## 10. Decisions (final)

| # | Decision |
|---|---|
| D1 | A member's day is final at their local end of day + 36 h; then a missing result is a miss. 3 local days without heartbeat → inactive, greyed, not counted; counts again from the next full day after returning. |
| D2 | **Replaced by §19 (invite-only).** Was: new joiners are pending and see only group name and member count until a member or the owner taps Allow. Phones add participants only for approved requests. Links close after the first join; share a new link any time. |
| D3 | When the owner leaves, the group passes to the oldest remaining member, who rebuilds the hub from cached rosters. "End group" is an explicit action. |
| D4 | An anonymous FlameDay ledger per group (date, counted members, complete). The leaver's zone and results are deleted. The leave confirmation says so in both languages. |
| D5 | Not a Kids-category app. Approval is the control. A child's shared data is stated plainly. Legal review is an open item before App Store release. |
| D6 | Bedtimes after midnight are supported; latest-bedtime rule up to 03:00. M1 removes the shortcut, with tests. |
| D7 | No local-only mode in v1; privacy text says data stays in the user's own iCloud. |
| Q4 | 20 members. |
| Q6 | Leave day counts if already done, otherwise skipped. |
| Q7 | A day with nobody counted is a pause. |
| Q8 | Strictest latest-bedtime wins; the editor names the group that set it. |
| Q9 | Check the App Store label questions early (M2), not at M8. |
| Q10 | Pokes and reactions after the first TestFlight. |

Replaced earlier defaults: Q1 (Way A) → door zone + approval (§3.4). Q2 → our own approval screen. Q3 → close after first join.
Q5 → hand-off (D3).

## 11. Risks

1. Private share + programmatic accept, read-only enforcement and encryption in shared zones are unproven until M0.
2. Removal is only as fast as the slowest member's phone (§4).
3. Sleep results can arrive hours late (§3.6).
4. Time-zone changes can gain a day (accepted for v1).
5. Owner-only door control: if the owner's phone is offline, a request waits until it closes the door.

---

## 12. Changes found while building (v2.1)

Written during M4. The design still follows D1-D7; these are the smallest changes needed to make section 3.4 work.

1. **The roster lives in the hub, written by the owner.** Section 3.3 had a `RosterPointer` that members would write. A new member
   cannot read other members' zones before they are let in, so the share links of earlier members must sit somewhere the
   new member can read: in the hub. The owner's phone copies each request, once it has checked it, into the hub as a
   `RosterEntry` (state `pending`, then `approved`). Members read the roster from the hub and never write it.
2. **Everyone sees pending people through the roster.** Before, "every member sees the joiner as pending" had no source.
   Now a `pending` roster entry is that source. Only the group name and member count are readable through the door.
3. **The owner answers in the door.** The owner writes a `Decision` record into the door zone (the joiner can read it, and
   may write there too, so the joiner only trusts a decision whose last writer is the owner). An approved decision carries the hub link.
4. **Whom a phone adds to its own zone.** A member adds a person to their own member zone when that person is the group's
   founder (hub owner) or when an approved member's valid vote for them exists. The owner's roster alone is not enough.
5. **A vote is valid** only if it sits in the zone of an approved member, that member created and last changed it (set by the
   server), and it names that member as its author. The first vote decides; at the same time, "no" wins.
6. **A join request is genuine** only if the person it names created and last changed it. A pointer (share link) that leads
   to a zone someone else owns is refused and the share left again.
7. **One door per invite.** Each invite opens a new door zone; the door closes when the first valid request is read.
8. **Not built in M4:** syncing "my own data" (habits, results) to my private iCloud zone for restoring a phone (section 3.3 `MyData`).
   The local file stays the source of truth. Only group data is sent. The privacy text therefore stays true ("nothing leaves except what you share").
9. **Leaving deletes the leaver's data at once** on every phone (results and linked habits of that person). The ledger keeps the
   flame. Because of that, the leave day is skipped for the leaver, not counted even if done (a small change to Q6).
10. **Hand-off needs no message.** When the hub vanishes and the old owner's own zone is gone too, every phone computes the
    same successor (oldest remaining approved member, ties by user ID). Only that phone acts: it builds a new hub from its copy of the
    roster, adds the others, and announces the new hub link in its own zone. Pending requests are lost; those people ask again.
11. **Removed or left is told from "hub gone" by the other zones.** If other members exist and none of their zones is reachable, this
    phone was removed. Removal is written down by the owner (roster `removed`), and each phone removes the person from its own zone
    and writes a receipt, which the owner shows as "removal pending".
12. **A joiner leaves the door** once the hub is accepted, and the owner also removes a removed person from every door.
13. **End group** writes an `end` marker into the hub. Members see it, leave the cloud and keep the group read-only on their phone.
    Known limit: a phone that stays offline until the owner has deleted everything sees only a missing hub and may rebuild it.
14. **M6 wiring.** The app uses `CloudKitBackend` unless it runs under unit tests or with `-noCloud`. A local group gets a
    "Make this a real group" button; pressing it drops the pretend people and shares the group (plan §6 migration).
    Joining: tap an invite link (iOS hands the share to the app), or paste it under Groups > + > Join a group.
    Real people check in on their own phone, so their chips are read-only. Signing out of iCloud drops shared groups only.

---

## 13. Code-review decisions (final, v2.2)

After the code review (`docs/SHARING_CODE_REVIEW.md`), the user decided:

- **D8 Door.** Keep the public-link door, but never close it with `publicPermission = .none` (that drops the joiner before
  they read the answer). The owner writes the Decision, the joiner reads it and leaves the door, then the owner deletes
  the door zone. The joiner tolerates the door vanishing: once it has the hub URL it needs the door no more.
- **D9 What a check-in shares.** The day only, never the minute: a result's `updatedAt` is coarsened to the start of its
  own local day before it leaves the phone. The time zone is still shared, because the final-day and night rules need it
  (see the privacy text and `docs/PRIVACY_LABEL.md`). The name is typed by the person; it is never taken from the device name.
- **D10 Flame conflict.** When two phones disagree on a day, the group owner's entry wins; otherwise the lowest user ID.
  The 36-hour final-day rule from D1 is kept unchanged (no "reachable once" condition).
- **D11 Safety.** A destructive inference ("a member left", "I was removed", "the owner left") fires only when a zone is
  gone on two syncs in a row, never on a single missing fetch, and a phone never deletes its own member zone on such an
  inference. The owner's own hub vanishing is treated as "re-create it", not "the group ended".

## 14. Missed-day prompt and exceptions (final, v2.3)

### 14.1 Missed-day prompt ("did you forget to tap in?")
- On every app open/foreground the app looks for habits that missed the **previous local day**: a day that was due,
  had no check-in, and had a streak of 1 or more going in. For a sleep habit the day is the night key (a tap at 00:20
  still counts as last night), and the check uses local time, so it is DST-safe.
- One sheet per open, one row per missed habit. The wording is plural-aware:
  "You lost your N day streak. Did you forget to tap in?".
- Each row offers: **Yes, I did it** (backfill a late check-in), **No, I missed it** (accept the loss), and
  **Request an exception**. "Not now" closes the sheet.
- **Backfill** is only for the immediately previous day, only until the end of today, and marks the day with a `late`
  flag in history. A day a shared group has already made final (36 h, D1) cannot be changed: the row shows
  "This day is already locked in the group." with only an OK.
- A day is asked about **at most once** (an "asked" set per habit, kept to the last 60). The best streak is never
  lowered by a miss.
- Several missed days: only the previous day can be backfilled. Older gaps show
  "You were away N days. Your streak started over.".
- The phone never asks about a sleep night it already settled through Screen Time (pass or fail), and never about an
  excused day.

### 14.2 Exceptions (vacation / emergency / sick / other, and planned breaks)
- An excused day **neither breaks nor adds to** the streak: it is passed to the streak maths as a "skipped" day,
  exactly like a date-line gap, so no new streak logic was needed.
- **Personal habits:** an exception is granted instantly, subject to a cap of **14 excused days per rolling 90 days**
  (the habit screen shows "N of 14 used"). The window counts recent past days and any days already set aside ahead, so
  a planned break counts against the cap.
- **Group habits:** an exception is a **request** the owner or any real member can Approve or Decline, using the same
  pending pattern as join requests. Until approved the day is a "pending exception" and the flame waits; if nobody
  answers by the day's final time (36 h) it becomes **Declined** and the miss stands. A solo real member auto-approves.
  The group sees only the reason icon and word, never the note, unless the member chose to share it (default: not
  shared). An approved excuse makes the member "not counted" for that group day, like an inactive member.
- **Planned break** (habit detail → Plan a break): a date range, at most **14 days**, that can't start more than
  **60 days** ahead, and can't start in the past. Every day in it is excused.
- A single-day request can cover **yesterday** or any future day within the 60-day lead; older days can't be excused,
  and a day already final in a group can't be excused.
- **Sleep habits:** an exception also covers the Screen Time check for that night, so an excused night is never failed.
- **Ask-once:** an excused day is never asked about by the missed-day prompt again.

### 14.3 Untrusted input
- A request's note is cleaned and clipped to 80 characters (the same `Limits.clean` as other shared payloads).
- Exception records reuse the sharing payload scheme; the group screen only ever renders reason + note (when shared),
  never free author-chosen fields. Wiring exceptions into the shared CloudKit records (so other phones judge the
  excused day themselves) is **still TODO** — today exceptions are local-only, so a group peer's approval is applied on
  this phone and the "not counted" effect is computed locally. See docs/UNVERIFIED.md if this depends on new CloudKit
  behaviour when it is wired.

### 14.4 Choices the user might want to change
- The rolling-cap window counts planned (future) excused days against the 14, not only past ones. An alternative is to
  count only days that have already happened.
- Exception records are not yet synced as CloudKit records, so an approval given on another member's phone does not yet
  reach this phone; the group-side approve/decline UI and the "not counted" flame effect work on local data today.

## 15. Habit schedules (final, v2.4)

A habit is no longer daily-only. `Schedule` (pure, `FunStreak/Schedule.swift`) has four kinds; only DUE days count toward
or break the streak, and a non-due day can't be asked about by the missed-day prompt or excused.

### 15.1 Kinds (user decisions)
1. **Every day** — the default and the old behaviour.
2. **Certain weekdays** — any of Mon..Sun (weekday numbers 1=Sun..7=Sat). "Weekly on one day" is this with one day picked.
3. **Times a week** — N from 1 to 6, on any days. The week runs by the user's calendar first weekday. The streak counts in
   WEEKS: a week that meets the target extends it. Every day is eligible for a tap (a tap counts toward the target).
4. **Every N days** — N from 2 to 30, counting from a chosen start date.

The editor's **Repeat** row is a real `NavigationLink` that opens a picker (not static text); its subtitle summarises the
choice in plain words ("Mon, Wed, Fri", "3 times a week", "Every 3 days"). A UI test taps it. Changing the schedule later is
allowed: it applies from the next day, never rewrites past days (each group link keeps the schedule it was linked with until
re-saved), and keeps the streak.

### 15.2 Rules
- Only due days matter. A bonus tap on a non-due day does NOT change the streak for the weekday and every-N kinds; for
  times-per-week it counts toward the week's target.
- Streak label unit follows the kind: "N day streak" for daily/weekday/every-N (count of due occurrences met in a row),
  "N week streak" for times-per-week. Best streak uses the same unit.
- Times-per-week missed week: a week is final at its end; a missed target breaks the streak. The missed-day sheet applies to
  that week ("You lost your N week streak"); a backfill is allowed for the previous week's last day only if it would meet the
  target.
- Sleep habits: the schedule applies to nights (the night's start day is the weekday). The Screen Time check runs only on due
  nights; a tap on a non-due night is a plain bonus success.
- Groups: the flame and leaderboard count a member on a day only when ALL their linked DAY-BASED habits have at least one due
  that day; a times-per-week habit counts the member every day until the week's target is met, then the member is "not
  counted" for the rest of that week (like an excused day). A day on which a member has nothing due is "not counted".
- Migration: every existing habit becomes "Every day" (`Habit.schedule` defaults to `.daily` when the key is absent). The v1
  backup is kept as before. `AppData` and `GroupLink` also decode missing fields as defaults, so an older v2 file still loads.

### 15.3 Sharing (version-safe)
`LinkPayload` gained an optional `schedule`. An older record without it means "every day". The value is validated and clamped
like other payloads from another person's zone (times-per-week into 1..6, every-N into 2..30, weekdays into 1..7, empty
weekdays -> daily), and a test feeds a forged/huge schedule to check the clamp. Streak numbers are still never shared; a peer
judges due days from the schedule and the shared results.

### 15.4 Choices the user might want to change
- Weekday numbering follows the device locale's week order in the picker; the stored set is calendar-independent (1=Sun..7=Sat).
- The group "not counted" rule treats a times-per-week member as counted every day until the target is met, matching the
  steering note. An alternative would count such a member only on the days they actually tapped.

### 15.5 Times per month and per year (generalised, v2.5)

The three "times per period" kinds are ONE generic case: `Schedule.timesPerPeriod(Period, Int)` with `Period` one of
`week`, `month`, `year`. The same pure period helpers (`Schedule.periodStart` / `nextPeriodStart` / `periodEnd` and
`ScheduleStreak.periods` / `periodsBest` / `periodsEndingAt` / `countInPeriod` / `periodMet`) handle week boundaries
(respecting the first weekday), month lengths (28..31 days, leap Februarys) and year boundaries. All boundaries are computed
on local DATES, so DST never shifts a period.

- **Times per month:** N from 1 to 28. The period is the calendar month. The streak counts in MONTHS; a month that meets the
  target extends it. Final at the end of the month's last local day.
- **Times per year:** N from 1 to 365. The period is the calendar year. The streak counts in YEARS. Final at the year's last
  local day.
- Like times-per-week: every day is eligible for a tap; bonus taps past the target are allowed but count once toward the
  streak. The habit card shows "N of M this week / this month / this year".
- **Streak label units** follow the period: "N week streak", "N month streak", "N year streak", with en + zh-Hans plurals.
- **Missed period:** the missed-day sheet applies to the previous period when it ends unmet ("You lost your N month streak").
  A backfill is allowed only for the previous period's last day (writing a late check-in there; it restores the streak when it
  brings the period to target).
- **Exceptions:** an excused day inside a period lowers that period's effective target by one (never below 1), bounded by the
  existing 14-per-90-days cap. Whole periods are not excused.
- **Groups:** the flame, leaderboard and "not counted" rule treat month and year like week — a member counts as due each day
  until the current period's target is met, then is "not counted" for the rest of that period for that habit.
- **Sharing:** `LinkPayload.schedule` carries the period and target; both are validated and clamped (period one of three
  values via the enum, target into 1..max for the period), and an older record without a schedule, or with the old
  single-period `timesPerWeek` tag, still reads (as every day, or as `timesPerPeriod(.week, N)`). A forged period/target
  payload test covers the clamp.

### 15.6 Choices the user might want to change (added)
- Month target caps at 28 and year at 365 (a value per every possible day). An alternative would cap month at 31.

## 16. Today screen redesign (current streak as the hero, v2.6)

The default screen is now **Today** (the first tab), built so the current streak reads in about a second:
hero streak → today's habit cards → family card(s). No leaderboard, no XP/coins/levels/pets/gardens.

### 16.1 Architecture
Streak and group maths stay the source of truth (`StreakCalculator`, `GroupStreakRules`, the repository and model are
not rewritten). A pure presenter `TodayViewModel` reads a narrow `TodayModeling` protocol (which `AppModel` implements in
`AppModel+Today.swift`) and produces plain value types; the SwiftUI views (`TodayView`, `HeroStreakView`,
`TodayHabitCard`, `FamilyStreakCard`) never compute streaks. The view model takes `now` and `calendar` from the model, so
it is unit-tested with a fake. `AtRiskPolicy` is a separate pure type.

### 16.2 Behaviour (DECISIONS marked)
- **Hero**: the longest CURRENT streak among active habits (>= 1 check-in); ties go to the user's order. Unit follows the
  habit (day/week/month/year). With no streak yet, a gentle "Start your first streak" state, never "0".
- **Cards**: emoji, name (tap → details/edit), streak, today's state, and the action. Incomplete due: "Complete today to
  keep it alive." + Complete; complete: "You're good for today." + a Completed toggle (tap to undo). Completed cards stay.
  Not-due days (weekday / every-N off days) collapse into a "Not due today" section. Times-per-period habits show
  "N of M this week/month/year" and stay in the main list until met, then read as complete. Sleep keeps its going-to-bed /
  Screen Time states; excused / pending exception days show a small tag. The missed-day sheet and exception UI are unchanged.
- **Completion feedback**: the streak updates at once; the hero number rolls (e.g. 27→28) with a short flame flicker when
  the completed habit is the hero, a card check transition otherwise, the existing haptic, ~0.5–0.8 s, no long celebration.
  Reduce Motion jumps to the final state. VoiceOver labels name the habit, streak, state and action.
- **Family (no leaderboard)**: one card per group (the existing group flame), capped at 3 with a "See all groups" link;
  shows "N DAY FAMILY STREAK", "C / T completed today", a protective line, and small done/not-yet dots with no names or
  order. "Completed today" counts members counted today per the group rules (not-counted / pending / nothing-due members
  are in neither number). No group → an "Invite family" card (no fake family).
- **At risk** (`AtRiskPolicy`): a due, incomplete habit with streak >= 1 is at risk from 18:00 local (`riskFromHour`,
  a constant), shown warm-warning. No Streak Freeze.
- **Empty state**: "Start your first streak 🔥 / Pick one thing you want to do consistently." + Add a Habit (opens the
  existing editor). Create/edit/delete/schedule stay reachable via the Today "+" and the card's name tap.

### 16.3 Not changed / to decide
- The **Groups tab leaderboard still ranks members** (ordered list with medals). Today deliberately does not; the user may
  want the Groups tab softened too — left for a follow-up.
- The old `HabitsView` list (its own tab before) is no longer a tab; its create/edit/detail/schedule flows live on Today.
  The `HabitsView`/`HabitRow` structs are now unused but left in place (harmless) rather than deleted under this task.

## 17. Streak saves (v2.7)

The user's words: "each user can max save up to 3 and they collect one by keeping the streak for 7 days."

### 17.1 Decisions
1. **Pool**: one per user, shared by all habits, capped at **3**. Shown on Today under the hero as three ice-flame slots
   ("2 streak saves"); tapping opens a short explainer (earn, use, cap).
2. **Earning**: each time any habit's current streak reaches a multiple of 7 in its own unit (7/14/21 days; 7/14 weeks;
   …) the user earns 1 save, up to the cap. Each milestone is earned once per habit per **run**. Undoing the check-in
   that reached it takes the save back if unspent (the pool never goes below 0). A lost streak does not take saves back
   (that is when they are needed). A day kept by a save, an exception or a backfill still counts toward the next 7,
   and a run kept alive by a save keeps its start, so its milestones are not earned twice. A quiet toast says
   "You earned a streak save 🧊".
3. **Using**: never automatic. Offered in the missed-day sheet next to Yes / No: "Use a streak save (N left)". With
   too few saves the button is disabled with "Keep a 7 day streak to earn one". A save covers one missed due
   occurrence (one day, or one missed period). Same window as backfill. After several missed days, one save per missed
   due day, oldest first, only if the saves cover the **whole** gap ("You missed 2 days. Use 2 saves to keep your
   streak?"); otherwise nothing is spent.
4. A saved day keeps the streak alive but does not add to it and is not a check-in — exactly like an excused day
   (it is fed to the streak maths as a skipped day; StreakCalculator is unchanged). For a period habit one save covers
   the whole missed period (it counts as met), unlike an excused day, which lowers the target by one.
5. **Not allowed** for: a sleep night that failed the Screen Time check, a day already excused or saved, a non-due day,
   or a group day already final (36 h).
6. **Groups**: a saved day makes the member "not counted" for that group day (like an approved exception), so the flame
   does not break; no approval needed. Published as a settled miss plus an optional `saved` flag on the shared result:
   an older phone reads a miss (version-safe); a new phone treats it as not counted. A `saved` claim is honoured only in
   the member's own zone, created and last modified by them (a forged record from another member is rejected; tested).
   The group never sees how many saves anyone has.
7. **Storage**: `saveBalance`, the per-habit earn ledger (milestones + run start) and the saved days live in the local
   model, saved and backed up with the user's own data, never shared. Migration: existing users start at 0, and their
   current streaks are marked as already earned on the first open (no backfill).
8. Pure rules in `StreakSaves` (milestones, grant/take-back, the ledger step, the all-or-nothing spend plan).

### 17.2 Flame art
User-provided sprites in the asset catalog: `flame-normal` (live streak), `flame-at-risk` (after 18:00), `flame-done`
(completed today), `flame-ice` (saved / excused days and the save slots). The originals already had real alpha (corner
pixels fully transparent), so no background keying was needed; resized copies at 1x/2x/3x for ~120 pt, 464 KB total.
The hero cross-fades between states (no animation with Reduce Motion); 🔥 is a fallback if an image fails to load.

### 17.3 Not built / to decide
- The ice "saved" tag shows where Today shows the day (cards); there is no per-day history list or per-day group chip
  yet, so the group's per-member ice icon for a past day is not drawn (the not-counted effect is).
- At the cap, a milestone reached still counts as earned for that run (it does not wait for a free slot).

## 18. Excused-day allowance and editable breaks (v2.8)

### 18.1 Allowance, stated where it is spent
The "N of 14 used" line is gone from the habit screen. The numbers live in `ExceptionRules.allowance` (used, left,
next refill date, refill count) and are shown only where excused days are spent:
- **Plan a break**: "Excused days: 3 of 14 used in the last 90 days", "11 left", "Next day comes back on <date>"
  ("All 14 available." when none are used), and a one-line explanation. A counted day comes back 90 days after it.
  When fewer than 14 are left the end-date picker stops at the most allowed ("5 days left, so your break can be at
  most 5 days").
- **Request an exception** (missed-day sheet): "11 excused days left", or at the cap "No excused days left. The next
  one comes back on <date>."
Each excused day comes back on its own date, so two days can only come back on the same date if they are the same day;
the "N days come back on <date>" wording is kept for that case.

### 18.2 Upcoming breaks: edit and cancel
Listed on the habit screen and in Plan a break (dates, reason icon, days, and for group habits Approved / Waiting for
the group / Declined). Tap one to change its dates and reason, or cancel it (with a confirmation). Pure rules in
`ExceptionRules.editBreak` / `cancelBreak`:
- Days before today are locked. A started break keeps its start; cancelling it ends it yesterday (today and later
  freed). Freed days go back to the allowance at once; past excused days keep counting until their 90-day refill.
- Same limits as creating (14 days, 60 days ahead, within the allowance), and no two breaks of a habit may overlap.
- A day already final in a group can't be changed. (Fixed on the way: a day that has not ended was wrongly reported as
  "locked in the group", because the ledger treats not-counted future days as final.)
- Group habits: shortening or cancelling withdraws days at once (no approval). Extending keeps the approved part and
  makes a new request only for the added days, shown as its own row.

### 18.3 Breaks reach the group
A member's own exceptions and breaks are now published in their member zone as a new record kind `exception`
(older phones skip unknown kinds). Importing reads them only from that member's own zone (creator and last modifier
are the member), validates them (known reason and state, at most 14 days, plausible dates, note cut to 80 and present
only if shared), and replaces that member's previous set, so a cancelled break disappears. A peer's approved break makes
them "not counted" for those group days. Still TODO from §14: an approve/decline given on another member's phone is not
yet sent back; answers are local.

### 18.4 Vacation days never count toward the streak
Checked by `BreakModelTests.testBreakDaysNeverCountTowardTheStreak`: a 20-day streak, a 5-day break, then one done
day gives 21; on a break day the card and hero show the ice flame and "excused", never done, and the day is not at
risk. Today a check-in ON a break day does count as a done day (it adds one); documented by
`testCheckInOnABreakDayCountsAsDoneToday`, not changed.

## 19. Invite-only groups (v2.9, replaces D2 and the door flow)

Groups now work like an Apple Shared Album: only people the owner invites can join. Being invited IS the approval.
There is no public link, no door zone, no join request, no Allow / Decline and no "Join a group" paste field.

### 19.1 Flow

1. **Owner invites.** Group screen → **Invite people** opens Apple's sharing sheet (`UICloudSharingController`) for the
   existing hub share. Permissions offered: private + read-only only (`availablePermissions = [.allowPrivate,
   .allowReadOnly]`), and `publicPermission = .none`. iOS looks the person up by Apple ID email or phone and sends the
   invitation by Messages or Mail. Choice of API: Apple's sample [sample-cloudkit-sharing](https://github.com/apple/sample-cloudkit-sharing)
   wraps `UICloudSharingController` for SwiftUI; the controller takes an existing `CKShare`, which fits our one-share-per-zone
   hub. `ShareLink` + `CKShareTransferRepresentation` mainly suits creating a new share from a record; its doc page could
   not be fetched here, so this is UNVERIFIED(U34).
2. **Invitee taps the link.** iOS asks "Join?", then opens the app (`userDidAcceptCloudKitShareWith`, and
   `connectionOptions.cloudKitShareMetadata` on a cold launch, U26). `GroupSharing.acceptInvite` checks the link is a
   hub (`hub-…`, an old door link is refused as `notAGroupInvite`), accepts it, reads the owner's group record, and makes
   the invitee's own member zone. A person the owner did not add is refused by the server: a forwarded link does nothing.
3. **Owner's phone sets them up.** When it sees an invited participant who has ACCEPTED the hub and is not in the roster,
   it opens a private read-write **inbox** zone `inbox-<group>-<user>` for that one person, adds them, and writes a
   `pending` roster entry with the inbox link. The invitee is read-only on the hub, so this is the only way to hand back
   their member-zone link while keeping every pointer owner-verified.
4. **Hello.** The invitee writes a `hello` record (chosen name, member-zone link, time zone) into their inbox. The owner
   accepts it only if the record lives in the inbox made for that person and was created and last changed by them. The
   roster entry becomes `approved`; the inbox is deleted.
5. **Members add the person.** Each member adds to its own zone, read-only, exactly
   `JoinDecisionRules.membersToAdd`: approved in the owner's roster AND invited + accepted on the hub. Someone still
   pending acceptance is not added. The `lastModifiedBy`, owner-verification and peek-before-accept checks stay.
6. **Removing.** The owner removes the person from the hub (the app's Remove, or Apple's sheet). The owner's phone sees a
   roster member who is no longer on the hub (and whose zone still exists) and marks them `removed`; every member then
   removes them from its own zone and writes the removal receipt as before. A member who left deletes their zone and is
   handled by the existing two-sync "left" rule.
7. **Non-owners** see **Ask the owner to invite someone**: a share sheet with plain text and no link.
8. **Limit:** 20 people (approved + pending). The roster count is checked before `invite`; the sheet button is disabled
   when full.
9. **"Invited, not joined yet"**: names (or the email/phone) from the hub participants who are not approved yet. No
   ranking.

### 19.2 Migration

- An old pending request made through a door (`role == .joiner` with a `doorZone`) is dropped on load and on reconcile.
- An owner deletes any old `doorZones` on its next sync. Old join-request and decision records are never read.
- `RemoteGroup.doorZone` / `doorZones` stay in the model only as legacy fields for this cleanup.

### 19.3 Errors

- Unknown person: "This person isn't using iCloud with that email or phone. Try another one." (`lookupFailed`).
- Forwarded link: "This invitation is for someone else. Ask the group owner to invite you." (`notInvited`).
- No iCloud: the Invite button is off and its footer says inviting needs iCloud.

### 19.4 Tests

`InviteJoinTests`: the rule; invited person joins with no approval step; forwarded link refused; members add only
after acceptance; only the owner invites (also at the backend); unknown email; 20-person cap; removal through the hub;
an invite removed before accepting; old door records ignored and deleted; old pending door request dropped; old public
link is not a group invite; hello in someone else's name ignored; pointer to someone else's zone refused; invitee cannot
write into the hub. `ModelSharingTests`: unknown-email message, forwarded-invite message, cold-launch accept, old door
request dropped on load.

### 19.5 Not verified / choices to revisit

- U31-U34 in `UNVERIFIED.md`. Until a device run, the fake is the only evidence.
- The owner's phone must be online once after the invitee accepts (to open the inbox and read the hello). Until then
  the invitee sees "Joining the group".
- Approving or declining an exception across phones is still local-only (unchanged).

## 20. Campfire Today restyle (v3.0, visual only)

Behaviour and `TodayViewModel` logic are unchanged; the VM only gained `greeting`, `todayCounts`, and `best` /
`doneToday` on each card, so the view does no maths.

- **Header** (~36% of the screen, full bleed): `CampfireScene` draws sky, clouds, stepped mountains, pines, grass and
  sparkles on a 4 pt grid in a `Canvas`. Palettes: morning, day, dusk, night; dark mode always uses night with stars.
  Clouds drift and sparkles twinkle through a `TimelineView` that pauses off screen, in the background, and under
  Reduce Motion.
- **Greeting**: morning 5-11, afternoon 12-16, evening 17-20, night otherwise; with the typed name or without.
  Date below in the app locale. Top right: calendar (opens the read-only month view; red dot only when the missed-day
  sheet has something) and New habit.
- **Hero**: flame sprite on a code-drawn stone ring; number with outline and shadow; unit word with laurels; Personal
  Best pill with a crown. No habits: unlit fire.
- **Sheet**: cream (`Cream`), "Today" and "N habits · M to go" / "All done today". Rows: 44 pt tile (hook: an image
  asset `habit-<name>` replaces the emoji), streak in `WarmBrown`, best, tags (at risk, excused/pending, sleep).
  Daily: big rounded square checkbox. Period: "2 / 3 this week" dots **plus a smaller checkbox** for today's tick
  (DECISION: kept so a period habit can still be checked in from Today; the mockup shows a chevron instead).
- **Family**: up to 3 rows ("🔥 N days", "a / b checked in today", chevron → Groups tab), "See all groups", or an
  "Invite family" row. No ranking.
- **Tabs**: Today (house.fill), History (chart.bar.fill, the month view with a habit picker), Groups, Settings
  (gearshape). Tags stay 0/1/2 with History as 3, so existing links keep working.
- **Colors** (Assets, each with a dark variant): Cream, CreamRow, DoneRow, PageBackground, WarmBrown (9.3:1 on cream),
  WarmSecondary (5.2:1), WarmGreen (#5E9E4A, graphics; white check 3.3:1), WarmGreenText (4.8:1, tab tint and
  buttons with white text), FlameOrange.

### 20.1 Pixel art that would help (emoji until then)

| Asset name | Size (@1x, ship @2x/@3x) | Replaces |
|---|---|---|
| `campfire-logs` | 150 × 40 | the code-drawn stone ring |
| `campfire-unlit` | 150 × 80 | the grey flame for "no habits yet" |
| `scene-sky-day`, `scene-sky-dusk`, `scene-sky-night` | 402 × 320 | sky gradient + glow |
| `scene-mountains` | 402 × 160, transparent | both ridges |
| `scene-pines-left`, `scene-pines-right` | 80 × 160, transparent | code pines |
| `scene-grass` | 402 × 40, tileable | grass band |
| `scene-cloud-1..3` | 80 × 24 | code clouds |
| `sparkle` (4 frames) | 12 × 12 | code sparkles |
| `habit-read`, `habit-gym`, `habit-sleep`, `habit-water`, `habit-walk` … | 44 × 44 | row emoji (the hook picks them up by habit name) |
| `family-house` | 44 × 44 | 🏡 on family rows |
| `laurel-left`, `laurel-right` | 20 × 32 | SF Symbol laurels |


## Update (build 92): the join day counts

The older lines saying a new member counts from the first full day after joining are replaced: a member counts from the day they
join (the period containing it for weekly and monthly goals). See docs/SHARED_STREAKS_PLAN.md, "joiners count from the day they join".
