# Code review: shared streaks M3a, M3b, M2d, M4

Commits: 0f74e18 (M3a), 79382ab (M3b), 0101083 (M2d), ff384ce (M4). Repo: /Users/zhouchrs/workplace/iphoneApp/FunStreak.
Read-only review: no edits, no git writes, no builds. Everything below is read from code. Nothing ran on a device or against CloudKit.
Paths are under `FunStreak/SharedStreaks/` unless noted.

Count: 7 bugs, 7 major, 7 minor.

## Bugs

1. **bug - `SharedStreakSharing.swift:240` (and :311).** Rejoin can never work. The roster is keyed by `userID`, and `Names.roster(userID)` is one record. The invite step only runs when `roster[p.userID] == nil`. A person with an old `.left` or `.removed` entry never gets a fresh pending entry. Their phone then hits `case .removed, .declined, .left` (line 311) and goes straight to `.removed`. Plan §15 #3 says a rejoin is a new membership.
   Fix: when the invitee is on the hub, accepted, and the old entry is `.left` or `.removed`, replace it with a new pending entry and a new join day. Keep old history. `memberID(user, joinDay)` clashes if the person rejoins on the same day, so handle that. Add a test.

2. **bug - `SharedStreakSharing+Leaving.swift:66-74`.** A removed member can take the streak over by mistake. After `remove()`, the removed phone sees the hub vanish. After two syncs it computes the successor from its stale roster (owner excluded). If that phone is the oldest approved member, `rebuildHub` runs: it forks a hub and writes a new roster with the real owner marked `.left`. If it is not the oldest, it waits forever and never learns it was removed, because only `.joining` phones read `.removed`.
   Fix: make joined phones watch their own roster entry; if it says `.removed` or `.left`, finish locally. Treat "hub gone but the owner's zone still visible" as "I was removed", not "the owner left". Re-read the roster before any hand-off.

3. **bug - `SharedStreakSharing.swift:390, 397`.** The caps count across all members. `results.count < Limits.recordsPerZone` and `exceptions.count < 200` run over the whole import. One member's records can use the quota and drop everyone else's. The order is the cloud's order, so two phones can keep different days and disagree.
   Fix: cap per zone. Sort, then keep the newest days.

4. **bug - `SharedStreakSharing.swift:406`.** `isCreator` is derived from the current `ownerUserID`. After a hand-off, the original creator's row loses `isCreator` on other phones. `SharedStreakPeriods.swift:64` then moves their earliest day from `startDay` to `joinDay+1`, so past days change. The creator's own phone still says creator, so phones disagree.
   Fix: store the creator's userID in the goal and roster, and keep it through `rebuildHub`.

5. **bug (privacy) - `SharedStreakSharing.swift:246, 212`.** The invitee's name comes from `p.displayName`. In `Sharing/CloudKitBackend.swift:268` that is the iCloud contact name, else the email or phone. It is written into the pending roster record, which every member can read. Only typed display names are allowed.
   Fix: write an empty or generic name until the hello arrives. Keep the lookup text on the owner's own screen only (`invitedNames`).

6. **bug - `SharedJoinSheet.swift:52` and `AppModel+SharedStreaks.swift:152`.** Cancelling the join sheet, or killing the app, leaves the hub accepted with no local streak. The owner sees an accepted invitee and opens a pending inbox that never resolves. `pendingSharedJoin` is also cleared before `join` runs, so a thrown error loses it.
   Fix: on cancel, call `backend.leave(hub)`. Clear `pendingSharedJoin` only after `join` succeeds. On launch, re-offer the sheet for any accepted `ss-hub-` zone with no local streak.

7. **bug - `SharedStreakSharing+Leaving.swift:18-24`.** Every cloud step in `leaveCloud` uses `try?`, and the local streak is removed anyway. If the phone is offline, the zone and hub membership stay. The leaver stays "approved" forever and the owner shares to a ghost. An owner who leaves offline leaves the hub in place, so there is no hand-off.
   Fix: keep a pending-leave record and retry it, or throw on a transient error and keep the streak.

## Major

8. **major - `SharedStreakSharing.swift:241-290`, `:223`; `SharedStreakSharing+Leaving.swift:73`; `SharedStreakRecords.swift:98, 132`.** Owner-only actions run for an unsupported streak. `st.unsupported` is set only for non-owners. An old-build owner or successor keeps judging, publishing periods and rewriting the goal. `payload()` writes only known fields, and `goal.rule` defaults to `.allActive` when the rule is unknown. `rebuildHub` and `end()` would overwrite a newer rule with `schemaVersion` 2.
   Fix: if `s.unsupported`, skip owner duties, `rebuildHub`, `end` and `publishPeriods`. Only link, heartbeat and leave stay allowed. Reject a lower `schemaVersion` explicitly too.

9. **major - `SharedStreakSharing.swift:414-415`.** `d.exceptions.removeAll` runs for every member, even when that member's zone is not visible (left, or a short outage). Their breaks vanish, so a leaver's past days can be re-judged and the streak can flicker.
   Fix: replace exceptions only for members whose zone was read this pass.

10. **major - `SharedStreakSharing.swift:153-158`; `SharedStreakSharing+Leaving.swift:40-54`.** A member who sees the end returns before saving `ownerRuns`, before `importOthers`, and before the owner's last `publishPeriods`. `end()` does not publish final periods either. Read-only copies can differ between phones. The owner's phone also keeps its cloud link, hub and zone after `end`, and `reconcileAll` skips it.
    Fix: publish final periods and import first, then leave iCloud, on every phone including the owner's.

11. **major - `SharedStreakSharing.swift:163-170`.** "Two syncs in a row" is a count, not time. A `recordsChanged` event and the 1.5 s scheduled sync can both run within seconds. A short outage or sign-out then marks a member `.left` (irreversible) or starts a hub hand-off (`Leaving.swift:66`). Joined members never read their own `.left`, and the owner then removes them from its zone.
    Fix: require the second sighting to be at least one hour later, or on a different day. Add the own-state check from #2.

12. **major - `AppModel+Sharing.swift:178-181`; `FunStreakApp.swift:63-67`.** If `peekShare` fails (offline), a shared-streak invite falls into `GroupSharing.acceptInvite` (`Sharing/GroupSharing.swift:117-122`). That call accepts, then leaves the non-"hub-" zone, so the invite is spent. If `startSharing()` has not run when the URL arrives, `acceptSharedInvite` returns silently and the URL was already cleared.
    Fix: if the peek fails, show an error and do not fall through. Keep the URL until `sharedSharing` exists.

13. **major - `AppModel+SharedStreaks.swift:116-190`.** The shared-streak actions (share, invite, leave, end, remove) never set `sharingBusy`, but `syncGroups` and reconcile can run at the same time. A reconcile can publish into a zone that `leave` just deleted. `end` and `remove` can race with `rebuildHub`.
    Fix: wrap them with the same busy gate, or use an actor or queue.

14. **major - `AppModel+Sharing.swift:77-85`.** `purgeSharedGroups` drops only groups after an iCloud account switch. Shared streaks with another account's `myUserID` stay.
    Fix: apply the same rule to `sharedStreaks`.

## Minor

15. **minor - `SharedStreakRecords.swift:113`.** `count` is clamped to at least 1. If the owner writes a legitimate run with 0, phones differ. Check what count means for broken or paused runs.

16. **minor - `SharedStreakRecords.swift` (`payload(runs:)`) and `:~90` (reader).** The writer never clamps to `maxRuns`. The reader silently truncates a long history. Clamp or compact on write.

17. **minor - `Sharing/SharedRecords.swift:168-173` (`Limits.clean`).** It keeps `\n`, so a name can have line breaks. Strip them. An empty name after cleaning has no fallback (goal name, member name).

18. **minor - `SharedStreakSharing.swift:~391` and `ResultIndex.swift:34`.** Result `updatedAt` is not clamped, so a far-future time wins every merge. Clamp it to now + 1 day. The result `timeZoneID` is not checked either. `dayHasEnded` falls back to `.current`, which is phone-dependent.

19. **minor - `SharedStreakSharing+Leaving.swift:73`.** When the roster has no successor, the streak is marked "ended today" and the cloud link is dropped. This includes a removed member whose roster is empty. `acceptedZones` are not left.

20. **minor - `SharedStreakSharing+Leaving.swift:77, 104`.** `rebuildHub` drops pending invitees. Two phones that both think they are successor build two hubs, and the adopter picks the first announce it sees. Add a deterministic tie-break, and an end state when the successor never opens the app.

21. **minor - `SharedStreakSharing.swift:49-77, 112-121`.** `share()` and `join()` leave local state half-written if a cloud step throws (the streak has `cloud` set but no hub save). Retries depend on `reconcileAll`. Cover with tests.

## Test gaps (fake two-phone InMemoryCloud)

- Rejoin after leave and after removal (#1).
- A removed member as oldest (#2).
- Offline leave then online (#7).
- A forged goal, runs or link from a non-owner; overlapping runs, a bad outcome, `schemaVersion` 3.
- Per-zone cap with several members (#3).
- Hand-off then the original creator's days (#4).
- Cancel on the join sheet (#6).
- End while a member is offline.
- Owner leaves with 1 member, and the last member leaves.
- Hello name and roster name contain no contact name, email or phone (#5).
- Only 6 sync tests and 5 leaving tests exist, and none run two reconciles at once.

## UNVERIFIED without a device

- `creatorUserRecordID` and `lastModifiedUserRecordID` values for records written by others in shared zones. All the owner-only checks rest on this (`Sharing/CloudKitBackend.swift:493`).
- Read-only participants' writes are actually refused. A removed participant's access disappears at once.
- `leave(zone:)` through deleting the share record. `participants()` returns `invited`, `accepted` and `displayName` as the code assumes.
- Cold-launch share delivery (`connectionOptions.cloudKitShareMetadata`).
- How a deleted zone and a removed participant show up in `visibleZones()` (the hand-off logic in #2 and #11 depends on this).
- That two accepted shares for one hub zone name (owner and successor) coexist.

Not reviewed: layout and `Localizable.xcstrings`, and the `CKSyncEngine` retry internals.
