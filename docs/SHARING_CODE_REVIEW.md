# Code review: group sharing (M3 bceacf7, M4 6738004, M5 92855a7, M6 92eb2c6)

Read-only review. Nothing was built or run. Paths are under `FunStreak/` (the app folder). Line numbers are from HEAD 92eb2c6.
Reviewed against `docs/SHARING_PLAN.md` (v2 + section 12), `docs/SHARING_PLAN_REVIEW.md`, `docs/UNVERIFIED.md`.

Apple pages used:
- CKShare.publicPermission: https://developer.apple.com/documentation/cloudkit/ckshare/publicpermission
- CKShare(recordZoneID:): https://developer.apple.com/documentation/cloudkit/ckshare/init(recordzoneid:)
- CKDatabase.modifyRecords: https://developer.apple.com/documentation/cloudkit/ckdatabase/modifyrecords(saving:deleting:savepolicy:atomically:)
- CKSyncEngine: https://developer.apple.com/documentation/cloudkit/cksyncengine-5sie5
- CKSyncEngine accountChange: https://developer.apple.com/documentation/cloudkit/cksyncengine-5sie5/event/accountchange
- CKError.changeTokenExpired: https://developer.apple.com/documentation/cloudkit/ckerror/code/changetokenexpired

Not verified by me: exact CKSyncEngine behaviour for retry of non-network errors, `UIDevice.name` privacy change (iOS 16+, from memory), cold-launch share delivery (from memory). These are marked "check".

---

## A. Blockers

**1. Blocker. Closing the door removes the joiner. The joiner never sees the decision.**
`Sharing/GroupSharing.swift:345` (`setPublicPermission(.none, zone: door)`), assumption U5/U16, test `InMemoryCloudTests.testClosingTheLinkKeepsPeopleWhoAlreadyJoined`, fake `InMemoryCloud.swift:111`.
Apple says CloudKit removes all public participants when a share with `publicPermission = .none` is saved (CKShare.publicPermission page). Everyone who joined through the link is a public participant. The owner closes the door in the same pass that reads the first request, so the joiner is dropped from the door share before any Decision is written. The joiner's `reconcileJoiner` then sees an empty zone, returns, and stays `.requested` forever.
The fake keeps participants, so the test passes and the real flow fails. This is the opposite of what U5 assumes.
Fix: do not close by setting `.none`. Close by deleting the door share only after the Decision is written and the joiner has acked it, or give each joiner their own private share (owner adds them by user record ID, as for members), or invite-only doors: the joiner sends their user ID some other way. Simplest that keeps the design: keep the door open until the joiner has left it (they leave at `GroupSharing.swift:~213`), and have the owner delete the door zone when every request in it is decided and read. Change the fake to remove public participants on `.none`, and change the test to assert that.

**2. Blocker. Any member can forge the flame ledger.**
`Sharing/GroupSharing.swift:423` (`FlameDay` from any member zone is accepted if that day is not yet in the ledger), `GroupStreakRules.swift:100` (`extendLedger` continues from `ledger.last.day + 1`).
A member can publish `flame-<day>` records for any day, including days in the future, with `complete: true` and any `countedMembers`. They are accepted, they are write-once, and `extendLedger` then starts after the last (future) day, so the local ledger stops growing for everyone. A far-future entry freezes the flame; a run of fake `complete` days inflates it; a fake incomplete day resets it.
Fix: accept a remote `FlameDay` only if `day <= today`, only for days this phone cannot yet decide itself, and only from a member whose join/left days cover that day. Better: do not import flame days at all. Each phone computes the ledger from results, and a remote ledger is used only as history for days before this phone joined (take it from the owner or the successor only, `lastModifiedBy == hub.owner`, and cap `countedMembers` to roster size). Validate `day` range for every decoded record (see 9).

**3. Blocker. A write that fails is never sent again. The group goes silently stale.**
`Sharing/CloudKitBackend.swift:130` (`save`) and `GroupSharing.swift:379` (`toSave`).
`save` writes the optimistic value into `cache` first. `publishMine` then compares new payloads with the cache and skips records that look unchanged. If `sendChanges()` throws (offline, rate limit, quota) or the record fails with a code the code ignores (`default: break`, line ~340), the cache says "sent" and nothing resends it. `pendingRecords` is only in memory, so after a relaunch the engine's pending list points to records `nextRecordZoneChangeBatch` can no longer build, and they are dropped. Other members never get that day's result until the payload changes.
Fix: keep a separate `confirmed` map (what the server accepted, filled from `.sentRecordZoneChanges` and fetches) and diff `publishMine` against that. Persist `pendingRecords` with the engine state, or rebuild pending changes at start from `local - confirmed`. Do not show the optimistic value to other code paths as if it were server data.

**4. Blocker (data loss). Irreversible group actions are triggered by "I cannot see this zone", not by a server event.**
`GroupSharing.swift:215` (hub not in `visibleZones` → `handleHubGone`), `:233` (`vanished` accepted zones → owner writes `left`), `GroupSharing+Leaving.swift:135` (no other zone reachable → `leaveCloud` + `endedReason = .removed`).
`visibleZones()` is a set rebuilt from a disk cache and from engine events. Two things make it wrong without any real removal: (a) engine state is saved in UserDefaults (`CloudKitBackend.swift:270`) and the cache in a file (`:401`) at different times, so after a crash or an OS purge of the file the engine thinks it already fetched what the cache lacks; (b) `.accountChange` clears everything (`:274`). In both cases the next `reconcile` sees every zone as gone. A member then runs `leaveCloud`, which calls `deleteZone(r.myZone)` (their data is gone for everyone) and marks the group removed. An owner marks every member `left` in the hub, which is permanent.
Fix: act only on explicit events (`.zonesRemoved` for that zone, or a fetch that completed after a successful sync with a change token), never on absence. Add a cooldown: require two successful syncs in a row that both lack the zone. Never call `deleteZone(myZone)` as part of the "removed" inference; keep it until the person confirms. Save the cache and the engine state together (write cache first, then state).

**5. Blocker. Per-item CloudKit failures are ignored.**
`CloudKitBackend.swift:116` (`ensureZone`), `:124` (`deleteZone`), `:201` (`createShare`), `:230` (`addParticipant`), `removeParticipant`, `setPublicPermission`.
`modifyRecords` and `modifyRecordZones` do not throw when one item fails. They return per-item `Result`s, and only throw for whole-operation errors (CKDatabase.modifyRecords page). The code discards the return value. Consequences: `createShare` has `catch ... .serverRecordChanged` that can never fire; a failed `addParticipant` looks successful, so the owner thinks a person was added and the person is never able to accept (stuck pending); a failed zone create is only noticed at the next write.
Fix: read the result dictionaries and throw the first `.failure` mapped to `BackendError`. Same for `modifyRecordZones`.

---

## B. Security (question 1)

**6. Should-fix. A door participant can delete or overwrite other people's door records.**
`GroupSharing.swift:~170` (`inviteLink`, `publicPermission: .readWrite`), real CloudKit: a read-write participant can modify and delete any record in the zone, not only the ones they made.
Effect: a stranger with the link can delete another joiner's `req-*` (request lost, victim stuck pending), delete the owner's `dec-*` Decision (joiner stuck pending, owner never rewrites it), or fill the zone with junk (quota). They cannot forge a request or a Decision: `isGenuine` and `lastModifiedBy == door.owner` hold, and they stop a forged Decision. What a stranger can read before approval: `door` info (name, emoji, member count) and other joiners' requests (name, share URL of a private zone, time zone). The share URLs are private shares and cannot be accepted without being invited, so that is a name leak only.
Fix: (a) the owner rewrites a missing Decision on every reconcile for entries that are decided and still have their door; (b) the owner re-creates a missing request from the joiner re-sending (the joiner re-writes `req-<me>` each time while `.requested`); (c) limit exposure: one door per invite (already) and delete the door right after the decision is acked; (d) say in the invite text that the link lets the person ask to join.

**7. Should-fix. Member-zone records are filtered by `creator` only.**
`GroupSharing.swift:408`. The zone is read-only to others so this holds when the share is correct, but a wrong participant permission (see 5) would let a member overwrite. Also check `rec.lastModifiedBy == e.userID`, as the vote check does.

**8. Should-fix. Any approved member can take over the hub.**
`GroupSharing+Leaving.swift:118`. `handleHubGone` accepts a `hubAnnounce` from any approved member, not only the computed successor. A malicious member can pre-publish an announce, and when the hub disappears (for any reason, including item 4) every phone adopts the first one found in roster order. They then own the roster. Fix: accept an announce only from `OwnerSuccession.next(...)` computed on this phone, and only from a member whose own zone is reachable.

**9. Should-fix. Payloads from other people are not range-checked.**
`SharedRecords.swift` (`SharedCodec.decode`), `GroupSharing.swift:395-440` (`importRemote`).
Decoding errors are safe (`try?` returns nil, the record is skipped). I found no force unwrap or `fatalError` on this path. But decoded values are used unchecked: `ResultPayload.day`/`updatedAt`/`settled` (a member can settle any future day), `HeartbeatPayload.days` (unbounded array, future days keep a ghost "active"), `name`/`emoji` (length, control characters, bidi marks, shown in other people's UI), `timeZoneID` (unknown IDs fall back to the local zone), record count per zone (100000 records are all read into memory and written to the JSON cache on every event).
Fix: cap strings (name 40, emoji 8 chars), cap per-zone record count (say 2000) and heartbeat days (60), reject `day` more than 1 day after `today(in tz)` or before `joinDay - 400`, reject `settled == true` for a day that has not ended in that tz, and apply the same limits when saving the cache.

**10. Should-fix. `acceptShare` is done before the pointer is checked.**
`GroupSharing.swift:~265` (step 3). A forged pointer is accepted first (data from the attacker's zone enters the cache and the engine), then left. Check what you can first: `container.shareMetadata(for:)` gives `share.recordID.zoneID` and the owner before accepting. Add a `peekShare(url) -> ZoneRef` method to the backend and compare to `expected` before `accept`. Same for the hub link in `reconcileJoiner` and `handleHubGone`.

**11. What I checked and found sound.** Members cannot write to each other's zones if the share is `readOnly` and `publicPermission == .none`. Vote validity needs creator, last writer and `by` to match the zone owner and the owner to be approved (`SharedRecords.swift:181`); the roster is read only when the hub owner wrote it; Decision is read only if the owner wrote it; join requests need creator == lastModifiedBy == named user. Owner checks are enforced in code, but they all depend on U4 (the server's creator/last-modifier fields): if CloudKit reports `__defaultOwner__` for the owner in a shared zone, `CloudKitBackend.backendRecord` maps it to `me`, which is wrong on the participant's phone for records the zone owner wrote (see 12).

**12. Should-fix. `__defaultOwner__` is always mapped to the current user.**
`CloudKitBackend.swift:~370` (`user(_:)`). In a shared database, a record written by the zone owner may carry the name of the owner or `__defaultOwner__`, depending on the view. If it ever arrives as `__defaultOwner__` on a participant's phone, it becomes "me", and then `lastModifiedBy == hub.owner` fails for every owner write (roster, decision, end marker) and the group never works. Map `__defaultOwner__` to the zone owner when the zone is not mine, and to `me` only in my own zones. Add the check to the M0 spike (U4).

---

## C. Fake versus real CloudKit (question 2)

Places where `InMemoryCloud` is more generous than CloudKit, so tests pass on something that can fail on a device:

| # | Fake | Real (source) | Effect |
|---|---|---|---|
| F1 | `.none` keeps public participants (`InMemoryCloud.swift:111`, `editShare`) | CloudKit removes them (CKShare.publicPermission) | Item 1. |
| F2 | `write` only fails for permission (`:57`); never fails for quota, rate limit, network | CloudKit returns per-record errors, `serverRecordChanged` on stale tags, `unknownItem`, `zoneNotFound`, `quotaExceeded` | Items 3, 5, 14. No test drives the error paths. |
| F3 | Writes are visible to the writer's own cache at once and with creator/lastModifiedBy set by the "server" | Server fills creator and modifier after the save; the engine's cache differs | Item 12. |
| F4 | Participant can accept at once and records arrive with the next `sync` | Accept returns, then the shared database zone appears after a fetch; `ZoneRef` may not be in the cache yet | `acceptShare` real code adds the zone itself, hiding it. Make the fake not show the zone until the next fetch. |
| F5 | `addParticipant` always works by user ID (`:230`) | `shareParticipant(forUserRecordID:)` may fail for users who are not discoverable or unknown (U15); a participant is added with status `pending` and must be accepted | Add a fake switch that makes a lookup fail. |
| F6 | `leave` is instant and silent (`:127`) | Participant leaves by deleting the share; engine reports zone deletion later | Fine for tests, but the fake emits `zonesRemoved` for others only on their next sync; real events are pushes and can arrive in any order. Add reordering. |
| F7 | Account switch drops the cache and yields `.accountChanged` once (`switchAccount`) | Engine sends `.accountChange` with sign-in, sign-out or switch, resets its state and clears pending changes; several changes while the app is quit arrive as one event (CKSyncEngine accountChange page) | Item 16. |
| F8 | Unlimited zones, records and sizes | CloudKit has size and rate limits; one share per zone, record and batch limits | No test for limits. |
| F9 | A zone removed is just missing; participant removal vs zone deletion are the same | Real events differ (`.deleted`, `.purged`, `.encryptedDataReset`) | Item 15. |
| F10 | One engine per fake user, strongly consistent server under a lock | Real push delivery is lossy and unordered, change tokens expire (CKError.changeTokenExpired) | No chaos test (drop or reorder updates). |
| F11 | `refusedWrites` is recorded, but `testReadOnlyParticipantCannotWrite` asserts a thrown error | Real read-only write comes back as `permissionFailure` inside `.sentRecordZoneChanges` after `sendChanges()` returned; `save` converts it via `failures` | Check this conversion (`CloudKitBackend.swift:334`) on the spike (U2) and that a non-permission failure is also reported. |

Also check on the M0 spike: zone-wide `CKShare(recordZoneID:)` needs the zone to have the sharing capability (custom zones in the private database do; CKShare(recordZoneID:) page), and a zone can be in one share only. The code is consistent with that.

---

## D. Group rules (question 3)

**13. Should-fix. Two phones can write different flame days, and the loser is silent.**
`GroupStreakRules.swift:100`, `GroupSharing.swift:423`. A day becomes final on a phone at timeout (36 h) even if another member's late result has not synced. Phone A finalizes "failed", phone B finalizes "complete". Each phone's first entry wins locally and imported entries never replace it (`flame[f.day] == nil`). The two phones then show different flames forever, and the iteration order over members decides which remote entry is taken on a phone with neither.
Fix: pick one rule for conflicts, for example "the entry from the group's owner wins, else the lowest user ID", and let a phone replace a local entry that differs once it is old enough (say 7 days). Do not finalize by timeout while the phone has had no successful sync with each counted member since the end of the day (otherwise offline phone A fails the group wrongly). Add a test with two phones, one offline.

**14. Should-fix. Missing-record handling in `CloudKitBackend.sentRecordZoneChanges`.**
`CloudKitBackend.swift:~320-345`. `.unknownItem` is reported as `zoneNotFound` and the pending record is dropped: the record was deleted on the server, but the app has a cached system-fields copy. After a leave and rejoin, or after `deleteAllSharedData` and a new share, `systemFields` still hold the old record tags for the same zone name (`m-<group>-<hash>`), so saves fail with `serverRecordChanged` or `unknownItem`. `deleteZone` (`:124`) does not clear `systemFields`, `pendingRecords` or engine pending changes for that zone. Other codes (`quotaExceeded`, `limitExceeded`, `requestRateLimited`, `zoneBusy`, `networkFailure`) go to `default: break`. Apple says the engine retries network and rate-limit problems; I did not find a statement that it requeues other failures (check).
Fix: on `deleteZone` and `leave`, drop that zone's `systemFields`, `pendingRecords`, `failures` and pending engine changes. On `.unknownItem` for a save, drop the cached system fields and re-queue once. Map `.quotaExceeded` to a `BackendError.quota` the UI can show.

**15. Should-fix. Own zone purged by the user.**
`CloudKitBackend.swift:281`. All deletion reasons are treated as "zone gone". If the person clears app data in iCloud settings (`.purged`) their own zones arrive as deleted; an owner then goes to `handleHubGone` and the group is dead. For my own zones, the local file is the source of truth: re-create and re-publish. `.encryptedDataReset` needs the same.

**16. Should-fix. Account change purges groups on sign-in and on a lost engine state.**
`CloudKitBackend.swift:274`, `AppModel+Sharing.swift:101`. The event covers sign-in, sign-out and switch. Sign-in with a new engine state (first launch after install, restore from backup, UserDefaults cleared) is treated like a switch: the local groups are dropped. Apple says that on an account change the engine resets state and clears pending changes (accountChange page). Fix: compare the user record ID stored with the groups (`RemoteGroup.myUserID`) to the current one and purge only the groups whose `myUserID` differs. Also create new engines after the event: the old engine objects stay alive with `self` as delegate (`privateEngine = nil` only drops the reference) and can deliver events into the new cache. Also `currentUser()` returns the cached `me` from the cache file without asking CloudKit (`:74`); an account switch while the app was closed lets writes run as the old user until the event arrives. Fetch `userRecordID()` once per launch and compare.

**17. Should-fix. Hand-off can split the group.**
`GroupSharing+Leaving.swift:~150` (`handleHubGone` step 4, `rebuildHub`). The "oldest remaining member" is computed from each phone's local `visibleZones`. Two phones with different views can both decide they are the successor and both create a hub. Members accept whichever announce they read first. Fix: after rebuilding, look for other announces from members with a better succession rank and, if there is one, delete your hub and accept theirs. Add a test where phone A cannot see member B's zone.

**18. Should-fix. Members who cannot be accepted stay "approved" forever (ghost).**
`GroupSharing.swift` step 3 (`notInvited`/`invalidShareURL` → `continue`). A person who left, or whose phone never added the owner, is retried on every sync with no limit and never marked left. They count only until the 3-day inactivity rule, but they hold a roster slot and show in the UI. Fix: after N days (say 14) without an accepted zone, the owner writes `left`. Same for a joiner stuck at `.requested`: show "no answer yet" after 7 days and offer cancel (cancel exists: `leaveGroup`).

**19. Should-fix. `participants(of:)` is a network call on every sync.**
`GroupSharing.swift:303`. `CloudKitBackend.participants` fetches the share record every time, for every group, after every push and every 1.5 s debounce. Expect rate limiting. Cache participants (they change only on our own add/remove) and refresh on a timer or on error.

**20. Nice-to-have. Concurrent actions.**
`AppModel+Sharing.swift:~125` (`perform`) sets `sharingBusy` but does not check it, so a leave or join can run while `syncGroups` is awaiting. `GroupSharing` holds no state across awaits except via the store, but `importRemote` copies `g.ledger` at the start and overwrites the ledger at the end, which can discard a day that `refresh()` appended in between. Serialize the work: one task queue (or make `GroupSharing` an actor) and merge the ledger inside the `store.update` closure.

**21. Nice-to-have. Leaving while a write is in flight.**
After `leaveGroup` deletes the zone, pending saves for it stay in the engine and fail on every send. Clear them with the zone (item 14).

**22. Should-fix. `shareGroup` is not restartable.**
`GroupSharing.swift:64-95`. The local group is marked remote (`store.update`) before the first `save` of `group` and `roster`. If that save throws, the group stays remote with an empty hub. The next reconcile builds the roster from the hub (empty) and the owner's own entry is never rewritten, so the owner's own phone shows an empty group. Fix: in the owner branch of `reconcileMember`, if the hub has no `group` record or no roster entry for me, write them from the local `RemoteGroup`.

**23. Should-fix. Decision missing means stuck pending.**
Covered by 1 and 6. Add the "owner rewrites a decided Decision while the door exists" rule and a test that deletes the record.

---

## E. CloudKitBackend (question 4)

**24. Should-fix. Errors are not mapped.**
`CloudKitBackend.swift` throws raw `CKError` almost everywhere. `AppModel.syncGroups` only stays quiet for `BackendError.offline` and `.notSignedIn`, so a normal network drop shows "Something went wrong with iCloud". Map: `.networkUnavailable`, `.networkFailure`, `.serviceUnavailable`, `.requestRateLimited`, `.zoneBusy` → `offline` (retry later); `.notAuthenticated` → `notSignedIn`; `.quotaExceeded` → new `quota`; `.zoneNotFound` → `zoneNotFound`; `.changeTokenExpired` is handled inside CKSyncEngine (check; if you ever use raw operations you must reset the token); `.partialFailure` → unpack. `accountStatus()` returns `.unavailable` for every error (`:63`), hiding the cause.

**25. Should-fix. Cache and engine state are persisted separately, synchronously, on every event.**
`CloudKitBackend.swift:401` (`saveCache`) rewrites the whole JSON under the lock, on whatever thread delivers the event, for every `fetchedRecordZoneChanges` and every `sentRecordZoneChanges`. `loadCache()` is read in `init` on the main thread at launch (`FunStreakApp` creates the model synchronously). With 20 members and a year of results this is megabytes per event. Fix: debounce the write (0.5 s), write off the main thread, use a file per zone or SQLite, and write the state together with the cache (item 4). Set `.completeFileProtectionUntilFirstUserAuthentication` and `isExcludedFromBackup` on the cache file (see 33).

**26. Should-fix. Cold-launch share links are not delivered.**
`AppDelegate.swift:13` (`userDidAcceptCloudKitShareWith`). When the app is not running, iOS passes the metadata in `scene(_:willConnectTo:options:)` as `connectionOptions.cloudKitShareMetadata`, and does not call the delegate method (check; from memory of UIKit behaviour). Add `scene(_:willConnectTo:options:)` to `ShareSceneDelegate` and forward to `ShareLinkInbox`. U13 only tests warm links.

**27. Should-fix. `acceptShare` mixes two jobs.**
`CloudKitBackend.swift:248`. It accepts, inserts the zone into `zones` by hand, and fetches. If `container.accept` succeeds and the fetch throws, the zone is "visible" with an empty cache. Callers then treat the zone as empty and `reconcileJoiner` may find no Decision for one pass (harmless) or `reconcileMember` may compute an empty roster (harmful: `r.roster` is overwritten with empty at the end of step 6, `GroupSharing.swift:~320`). Guard: do not overwrite the stored roster with an empty one when the hub has no `roster-*` records.

**28. Should-fix. Zones created outside the engine; `deleteZone` and `leave` bypass it.**
`ensureZone`, `deleteZone`, `leave` call the database directly, not through `state.add(pendingDatabaseChanges:)`. That is allowed, but the engine has no knowledge of it, so it can send stale record changes to a deleted zone (item 14) and may keep an old zone in its state. Use `.saveZone`/`.deleteZone` pending database changes, or clear engine state for the zone.

**29. Nice-to-have. Main thread.**
`AppModel+Sharing.swift:9-12` uses `DispatchQueue.main.sync` from the async code. It will not deadlock while callers await (the main actor is released), but any code that waits synchronously on the sharing tasks from the main thread will. `commit` also writes the whole app file synchronously on the main thread for every update, and `GroupSharing` calls `store.update` several times per reconcile. Batch, and write the file off the main thread.

**30. Push and entitlements.**
`FunStreak.entitlements` and `FunStreak-TestFlight.entitlements` both say `aps-environment = development`; Xcode replaces it with `production` when signing for TestFlight with a distribution profile, so this is normal, but check the archive's entitlements (`codesign -d --entitlements :-`). `FunStreak-Info.plist` has `remote-notification` and `CKSharingSupported`. `registerForRemoteNotifications()` is called at launch (U22): the engine needs the CloudKit and remote-notifications capabilities (CKSyncEngine page). The main entitlements file also sets `icloud-container-environment = Development`; make sure no Release/TestFlight configuration uses that file. The production schema must be deployed (U11) and shares made in Development are not valid in Production.

---

## F. Data safety (question 5)

**31. Should-fix. A failed read of the local file empties the app, and the next save overwrites it.**
`AppModel.swift:39` `self.data = (try? repository.load()) ?? AppData()`, then `refresh()` calls `commit`, which writes. `JSONFileRepository.load` handles damaged JSON well (backup, lenient decode). But any thrown error before that (`Data(contentsOf:)` fails: file protection while the phone is locked, I/O error) gives an empty `AppData`, and the first commit replaces the real file. Fix: if `load()` throws, keep the app read-only (do not save) or retry, and surface an error. `funstreak.v1.backup.json` is written once and never refreshed, so it protects only the v1→v2 step.

**32. Make this a real group.**
`GroupSharing.shareGroup` (`:64`). Habits and my results are not touched. It removes pretend people and, if no other group uses them, their results. My own `isMe` membership is kept. Good. Remaining risks: the first failed `save` leaves a half-made group (item 22); a failure after `store.update` is not rolled back. Delete-all is limited to zones the app knows about, which is good for scope, but see 34.

**33. Should-fix. Other people's data is kept in an unprotected, backed-up file.**
`funstreak.cloudcache.json` in Application Support holds every member's name, link names, results and `updatedAt`. It is not marked excluded from backup, not removed by `deleteAllSharedData`/leave (the zones are removed from it, but a crash can leave it), and has default file protection. Fix: exclude from backup, set file protection, delete it when the last shared group is removed.

**34. Should-fix. `deleteAllSharedData` only deletes zones in the local cache.**
`GroupSharing+Leaving.swift:96`. `visibleZones()` shows what this phone has seen. On a new phone, after an account change, or after cache loss, zones in the user's private database stay on iCloud. Fix: add `backend.allOwnedZones()` using `database.allRecordZones()` and delete every zone except the default one, then confirm with a second fetch. Also delete the share records the user accepted (shared database `allRecordZones`) and clear engine state. The confirmation text says others may keep cached copies (review point 28); good.

**35. Nice-to-have. Leaving as owner with others present writes nothing first.**
`leaveCloud` deletes the hub immediately, relying on the successor logic (items 4, 17). If the hand-off fails, the group is dead. Prefer: write a `handoff` record (the kind exists in `Kind.handoff` and `HandoffPayload`, but I found no code that writes or reads it) naming the successor, wait for their ack, then delete the hub.

---

## G. Privacy (question 6)

**36. Should-fix. Default display name may be "iPhone" or a real first name.**
`AppModel+Sharing.swift:20`. From iOS 16, `UIDevice.current.name` returns a generic model name unless the app has a special entitlement (check; from memory). Everyone would be "iPhone". If it does return "Christine's iPhone", the first name is sent without the person typing it. Fix: ask for a name in the share and join screens, prefilled empty, and never default from the device.

**37. Should-fix. More than pass/fail leaves the device.**
`GroupSharing.swift:365-375`. Each result carries `updatedAt` (exact time of the check-in or bedtime tap), `timeZoneID` (rough location, changes show travel), `habitID`, and the habit name and emoji. Heartbeat days show every day the app was opened. The CloudKit user record name is a stable ID for the person in this app, visible to all members and in share URLs. Sleep results with `updatedAt` reveal bedtime. The plan promises "pass/fail and chosen names". Fix: send `updatedAt` rounded to the day, or drop it and use a counter; keep `timeZoneID` (needed for final-day rule) but say so in the privacy text; update `docs/PRIVACY_LABEL.md`; show in the share sheet what is sent.

**38. Logging.** I found no `print`, `NSLog`, `os_log` or `Logger` on the sharing path outside `Debug/` (the spike log is compiled under `DEBUG || M0_SPIKE`). Keep it that way; do not put `localizedDescription` of CKError (can contain record names) in logs.

---

## H. Test gaps (question 7)

Missing tests, most important first:
1. Door closing with real semantics (item 1). Fake must remove public participants.
2. Forged `FlameDay` (future day, wrong counts) and conflicting flame days between phones (items 2, 13).
3. A failed or offline `save` followed by relaunch must resend (item 3). Needs a fake `save` that fails and a new `GroupSharing`.
4. Cache lost while engine state kept → no group is left, no zone deleted (item 4).
5. Another door participant deletes `req-*` or `dec-*` (item 6).
6. Hub announce from a non-successor (item 8) and two phones both rebuilding (item 17).
7. Payload limits: huge arrays, future days, long names, unknown time zone, 100000 records (item 9).
8. Sign-in event with a new engine state does not purge groups; account switch purges only groups of the old account (item 16).
9. Owner's own zone purged (item 15), `.encryptedDataReset`.
10. Partial first publish (item 22) and `shareGroup` failure rollback.
11. `deleteAllSharedData` with zones not in the cache (item 34).
12. Ghost members: person who left before the owner accepted (item 18).
13. Error mapping (item 24): `CloudKitBackend` has no unit tests at all; make a thin `CKErrorMapper` and test it, and test `backendRecord` mapping of `__defaultOwner__` (item 12).
14. Two members offline at day end, then both sync (the timeout rule).
15. Concurrency: `leaveGroup` during `reconcile`.
16. Removal while the removed person's phone is online and writing.
17. Localization strings for the new error messages.

---

## Needs the USER to decide

1. How should a joiner get in, given item 1? Options: (a) keep the public link door but never close it by `.none` (close by deleting the door after the decision); (b) invite-only: the joiner sends their user ID or a one-time code, the owner adds them to a private door. (a) is smaller; (b) is safer. I recommend (a) now.
2. What is sent for each check-in (item 37)? Recommend the day only, not the minute, and a name typed by the person. This changes what the privacy text can promise.
3. Which flame wins when two phones disagree (item 13)? Recommend the owner's entry wins, else the lowest user ID, and a day is never finalized by timeout until each counted member has been reachable once after the day ended. This makes the flame slower to settle for offline people.
4. Cold-launch link and spike scope (items 26, 12): add to the M0 spike steps, which needs the user's two phones and Apple IDs.
