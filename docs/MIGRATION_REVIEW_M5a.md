# Review: M5a migration (31c9fec) + the parts of 71c5a99 it relies on

Read-only review against docs/SHARED_STREAKS_PLAN.md §15 #14 and §16 M5a. Focus: data loss.
Files: `FunStreak/SharedStreaks/GroupMigration.swift` (GM), `FunStreak/AppModel.swift` (AM), `FunStreak/Models.swift`,
`FunStreak/Sharing/GroupSharing+Leaving.swift` (GL), `FunStreak/Repository.swift`, `FunStreakTests/GroupMigrationTests.swift` (T).

## Verdict on the user's own data
Safe. `dropResults` never removes `AppData.meID` results (GM:76); habits, exceptions, saves, savedDays, earned milestones and
personal bests are not tied to groups and are never touched. Only group links (`GroupLink`), the group ledger and other
people's results are dropped, and those are in the backup. The risks below are about the backup and the cloud leave.

Counts: 4 bugs, 6 major, 8 minor.

## Bugs

1. **bug** GM:108-113, GL:29-38. The cloud leave never fails. `leaveCloud` uses `try?` on every call, so after `backend.sync()`
   succeeds, any failed `deleteZone`/`leave` (rate limit, offline right after sync, app killed mid-way) is ignored. The code
   then removes the group locally, clears `pendingCloud` and sets `done`. The group stays alive in iCloud (my zone, hub, shares)
   and others still see me as a member. This breaks "never marked done until it succeeds" (§15 #14).
   Fix: use the M4b throwing `leaveCloud` pattern (SharedStreakSharing+Leaving.swift:19) or add a throwing variant for groups.
   Only remove locally and clear pending when every call returned. Optionally verify with `backend.visibleZones()` that
   the zones are gone.

2. **bug** GM:107. `if let g…, let backend, let sharing` is skipped when `backend` or `sharing` is nil. The `else` path still
   runs the `commit` that removes the group and clears pending, with no cloud leave at all. Any build or launch where the backend
   is nil (no CloudKit, signed-out setup, tests) drops the group locally and leaves it orphaned. The test
   `testNoLeavesTheCloudGroupAndYesRemovesIt` passes only because of this (backend is nil in `model()`, T:20).
   Fix: when a group has `remote` and the backend or sharing is missing, `continue` (stay pending).

3. **bug** GM:58-62. The backup is taken once, at the first launch, and `verified` is never re-checked. While the person
   answers No (the question can stay open for weeks), the real groups keep syncing (new results, roster, ledger, links). A later
   Yes drops that newer data, and the backup file does not have it. A group joined or created after `verified = true` has no
   backup at all (`!state.verified` is false, so no new write).
   Fix: write (and read back) a fresh backup in `answerGroupsMigration(true)` right before agreeing, and again for any group id
   not in the last backup. Keep the old files.

4. **bug** GM:41. Read-back verification is too weak. It compares only the group id order and the count of other results. A
   truncated-in-the-middle field, a dropped link, ledger or member would pass. `GroupsBackup` is `Equatable`; compare the
   whole decoded value (or at least member/link/ledger counts per group). Also the check is run on the file just written, so it
   proves the encoder/decoder round-trip, not that the bytes reached disk (see #9).

## Major

5. **major** GM:104-121, GM:127-149. The backup cannot be found later. It lives in Application Support/Backups (not shown in
   Files), the only way to get it out is the `ShareLink` in a sheet that closes the moment Yes is tapped (`agreed` flips
   `needsGroupsMigrationAnswer` to false at once). With only pretend/local groups there is no sheet at all, so no way to save the
   copy. The file is never deleted or listed (kept forever, one new file per run). Fix: keep the file until the person has
   used Save the copy (or 90 days after `done`), add a "Saved copy of old groups" row in Settings with ShareLink, and show the
   ShareLink again on a "done" confirmation. Delete files older than N days after `done`.

6. **major** GM:109, GL:14-16, GL:131-175. Owner with other members: the plan says prefer hand-off over deleting the hub, but
   the code calls `leaveCloud(r, deleteHub: true)` for every owner, with no check that anyone else exists. This deletes my
   zone and the hub. Others only recover if their phone sees the hub missing on two syncs, a successor is reachable and
   online, and the successor's `hubAnnounce` arrives (GroupSharing.swift:230-235, GL:140-160). If it does not, the group ends
   for everyone on my Yes. Fix: owner alone (roster has no other approved member, no pending invite) deletes; owner with
   others publishes the hand-off first (or asks the oldest member) and removes locally only after a successor is seen, or
   shows a second line in the question: "Others are in this group; it will move to <oldest>". Add a test with a roster of 2.

7. **major** GM:104-121 vs AppModel+Sharing.swift:84-91. The resumable step does not use the sharing gate (`sharingBusy`) that
   M4b added so sharing actions and sync cannot overlap. `resumeGroupsMigration` runs on launch, again on Yes, and `syncGroups`
   (reconcile) can run during its awaits. A reconcile can re-publish to, re-create or "hand over" the group while it is being
   left. Two overlapping runs (launch `.task` plus Yes, or two `onBecameActive`) also both iterate the same pending list with
   no lock. Fix: take the gate, and make `resumeGroupsMigration` re-entrant-safe (a `migrationRunning` flag).

8. **major** Models.swift:257, Repository.swift:16-29, AM:77-81. Old build after migration: `AppData` keys are not preserved by
   an older build. A build older than `sharedStreaks`/`groupsMigration` decodes a version-2 file fine, then `save` writes it
   back without those keys. The shared streaks and the migration state are lost. The version stays 2, so nothing warns
   it. Fix: bump `AppData.version` to 3 on the first migration write so older builds take the backup+lenient path, or
   keep unknown keys. At minimum document it in UNVERIFIED.md (TestFlight downgrade).

9. **major** AM:77-81 (`commit` uses `try? repository.save`). A failed save (low disk, file protection) is silent. In
   `prepareGroupsMigration` memory is ahead of disk: groups look dropped, the sheet does not show, and after a relaunch the file
   still has them and a second backup file is written (harmless but untracked). Worse in the cloud step: the leave succeeded
   in iCloud but `pendingCloud`/removal never reached disk, so the next launch re-asks. No data loss, but `done` can be set in
   memory and never persisted. Fix: make migration commits use `try repository.save` and stop (and tell the person) on failure;
   do not call `leaveCloud` until the `agreed` flag is saved.

10. **major** Second device on the same iCloud account. `deleteZone(r.myZone)` removes my zone from my private database, which
    every one of my devices shares. A second phone that still has the old group sees "hub or my zone gone" and, because
    `r.role == .owner && oldHub.owner == me`, runs `rebuildHub` (GL:136-139), which re-creates the group from that phone's copy.
    The migration is per device, with no iCloud record saying "I moved". Fix: write a small tombstone (key-value store or a
    record in my own zone) and make `handleHubGone` skip rebuild when it is set; or explain in the sheet that the other device
    must also update. Add to UNVERIFIED.md.

## Minor

11. **minor** GM:105-106, GM:118. A group added after the answer (an old invite accepted before M5b) while `agreed` is true:
    `pendingCloud` is already empty and `data.groups` is not, so `done` never sets, the question never shows
    (`!s.agreed`) and the group is never left. Same for a group joined after `done`. Fix: on each launch, if `agreed` and a
    remote group is not in `pendingCloud`, add it; or delete the join entry points now (M5b).

12. **minor** GM:5-13, Models.swift:257. `try? decodeIfPresent(GroupMigrationState)` turns a damaged state into nil. A person
    who had agreed is asked again (or loses `pendingCloud`). Safe but noisy; log it. Also `GroupMigrationState` has no
    `version` field for later changes.

13. **minor** GM:34-39. Privacy and protection. The backup holds every field of `FriendGroup`: other members' names (typed
    by them or by the owner), iCloud `userID`s, `myShareURL`/`hubShareURL` (capability links that let someone join or peek),
    roster, heartbeats, and other people's results. It is written with `.atomic` only, with no explicit
    `.completeFileProtectionUntilFirstUserAuthentication` (CloudKitBackend.swift:554 does it for its cache) and it is not
    excluded from device backup. Fix: set file protection and `isExcludedFromBackup`, strip share URLs and `userID`s (not needed
    to restore history), and say in the sheet that the copy has other people's names and results.

14. **minor** GM:35-36. The file name has second resolution (`groups-backup-<ISO>.json`); two runs in one second overwrite
    each other (atomic, so no corruption). Add the first 8 chars of a UUID.

15. **minor** GM:55. The guard uses `data.groups` but `prepareGroupsMigration` runs on every `onBecameActive` (every foreground,
    not only launch). Cheap, but "No asks again next launch" is really "next foreground" after the process is reused only if
    `migrationDeclined` resets; it resets only on a new process. Fine; just reword the comment.

16. **minor** commit message / GM:88-89. The commit says No keeps groups "hidden here", but nothing hides them: groups stay in
    `data.groups`, keep syncing, and GroupsView still shows them. Either hide them (filter on `needsGroupsMigrationAnswer`) or
    drop the word.

17. **minor** GM:139. Yes is one destructive tap with no second confirmation, and for an owner it deletes the hub for everyone
    (see #6). Show the group names and "you are the owner of N groups with other people" in the sheet.

18. **minor** GM:101-103. After Yes, when offline or signed out, the group stays pending silently. The sheet is gone and no
    row says "leaving after you are online". Add a pending note (Settings or Groups) with a Retry button.

## Question-by-question

| Question | Answer |
|---|---|
| Backup written where | `Application Support/Backups/groups-backup-<time>.json` (GM:47-49) |
| Atomic write | Yes, `.atomic` (GM:39) |
| Read-back verification | Decode + group ids + other-result count only (GM:40-43), see #4 |
| File protection | Default only, not explicit (#13) |
| Kept how long | Forever, never cleaned (#5) |
| User can find/restore | Only via the sheet's ShareLink; no restore path; gone after Yes (#5) |
| Crash mid-migration | Safe by order: backup first, groups dropped in one `commit`; cloud step resumable. Gaps: #1, #9 |
| Low disk | Backup throws, nothing dropped, retried each foreground, silent (T:78-86 covers it). Save failure after: #9 |
| iCloud signed out / offline | `backend.sync()` throws, group stays pending (good). Failed leave after sync is ignored (#1). Nil backend drops (#2) |
| App killed between steps | Backup verified before drop; `agreed`/`pendingCloud` saved by `commit`; resumes. Relies on #9 |
| Runs twice | Second run is a no-op once `done`; before that, overlap is possible (#7) |
| Old build after migration | Loses `sharedStreaks`/`groupsMigration` on its first save (#8) |
| Owner with others | Hub deleted, hand-off is hope-based (#6). Alone: fine. Member: `leave` hub, fine |
| `done` only when every group gone | Locally yes (GM:69, 118); in iCloud no, see #1, #2, #11 |
| Group data in shared records | My zone and hub are deleted by `leaveCloud`; if #1 happens they remain. Nothing else is cleaned (inboxes of other people's zones are theirs) |
| Names/emails in backup | No email or phone in shared records after M4b; names are whatever was typed in the group, plus userIDs and share URLs (#13) |

## Test coverage and gaps
Covered (T): backup holds all groups and decodes (37); pretend groups dropped, own results and habits stay (44); No keeps,
Yes removes, done flag (55, with a nil backend, see #2); second launch no second backup (67); unwritable directory drops
nothing (78).

Missing:
- Cloud leave with a fake backend: success, `sync` throws (stays pending), `deleteZone` throws (must stay pending, #1), backend nil (#2).
- Owner with 2+ members (#6) and owner alone.
- Backup stale after No then new result or new group (#3); backup after Yes.
- Corrupt or truncated backup file fails verification (#4).
- Resume after crash: state with `agreed` and `pendingCloud`, new model, `resume` completes.
- Double run / overlap with `syncGroups` (#7).
- `commit` save failure (repository that throws) (#9).
- Old-file decode: file without `groupsMigration`; damaged `groupsMigration` (#12).
- Group added after `agreed` (#11).
- Backup content: no share URLs/userIDs if stripped (#13); file protection attribute set.
- Own results, exceptions, saves, earned milestones unchanged after the whole run (a snapshot equality test on everything except groups/results of others).

## Resolution (M5c)
All findings accepted, with one change to #17 (the user's call): one Yes/No stays; the wording says what happens.
- #1 `LegacyGroupLeaver.leave` throws on every step (a zone already gone counts as done) and checks `visibleZones()` afterwards.
- #2 No backend: the group stays pending. #3 A fresh verified copy on Yes, and for any group not in the last copy.
- #4 Field-for-field read-back check (`GroupMigration.verify`). #5 Settings "Saved copy of old groups"; the sheet stays after Yes
  with the result and the copy; copies are deleted 90 days after done.
- #6 Owner alone deletes. Owner with others hands over the way old builds expect (a CloudKit zone cannot change owner: my zone and
  the hub go, the oldest member rebuilds it) and the group stays pending until the new hub is announced, nobody is left, or 30 days.
- #7 Sharing gate plus `migrationRunning`. #8 Version kept at 2 (an older build treats any other version as v1); U50.
- #9 `commitOrThrow`: memory only changes once the save worked; Yes is saved before any leave. #10 Sheet asks to update other
  devices; U49. #11 A group seen after Yes (or after done) is added. #12 Damaged state is logged; `version` field; per-field decode.
- #13 No share links or iCloud ids in the copy, file protection, excluded from device backup, the sheet says it has other
  people's names. #14 UUID suffix. #15, #16 wording. #17 group names, "You started N of these groups with other people. Each one
  moves to its oldest member … only deleted when you are the only one in it." #18 Pending note with Try again (sheet and Settings).
Tests: `FunStreakTests/GroupMigrationTests.swift` (21).
