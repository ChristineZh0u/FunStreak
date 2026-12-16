# Things that are NOT verified on a real iPhone

The sharing code was written from Apple's documentation and tested only against `InMemoryCloud`, a fake that follows the
same rules. **No real CloudKit call has run.** Each row names where the guess is used in the code (a comment
`UNVERIFIED(Mxx)` marks the spot) and which step of `docs/M0_SPIKE.md` checks it on two phones.
The real layer is the single file `FunStreak/Sharing/CloudKitBackend.swift`; a wrong guess is a fix there, not in the group logic.

| # | What we assume | Where | Check on a device | Fake behaviour |
|---|---|---|---|---|
| U1 | The owner can add a person to a **private** share by their user record ID, and that person's phone can then accept the share by URL without tapping the link in Messages | `CloudKitBackend.addParticipant`, `acceptShare` | M0 steps 2 and 3 | `addParticipant` then `acceptShare` works; an uninvited person gets `notInvited` |
| U2 | A **read-only** participant's write is refused by the server | `CloudKitBackend.save` (maps `permissionFailure`) | M0 step 6 (must say PASS "refused") | `permissionDenied` |
| U3 | ~~A share with `publicPermission = .readWrite` lets a person with the link write into the zone (the "door")~~ Obsolete: the door flow was removed for invite-only groups (§19) | — | — | — |
| U4 | `creatorUserRecordID` and `lastModifiedUserRecordID` name the real writer in a shared zone and cannot be forged | `CloudKitBackend.backendRecord`, forged-request checks | M0 step 7 | `creator` / `lastModifiedBy` set by the fake server |
| U5 | Setting `publicPermission = .none` closes the link but people who already joined keep their access | door closing | M0 step 8 (look at "participant(s) still listed") | participants stay |
| U6 | A silent push arrives for the **shared** database and CKSyncEngine fetches because of it | `CloudKitBackend` engines | M0 steps 9 and 10 | `updates` stream |
| U7 | A removed participant loses read access, and how fast | `removeParticipant`, "removal pending" UI | M0 steps 11 and 12 | gone on the next sync |
| U8 | A zone deleted by its owner (or a share removed) reaches the other phone as a **database deletion** in the shared engine | `handleEvent(.fetchedDatabaseChanges)` | M0 steps 13 and 14 | `zonesRemoved` on next sync |
| U9 | A participant leaves by deleting the share record from the shared database | `CloudKitBackend.leave` | M0 step 15 | `leave` |
| U10 | Fields written with `encryptedValues` can be read in a shared zone. **Not used:** payloads are plain Bytes (`encryptPayload = false`) | `CloudKitBackend.encryptPayload` | M0 step 4b | n/a |
| U11 | The record type `FSRecord` (`kind` String, `payload` Bytes (List), see U54) is created by the first save in Development and must be deployed to Production before a TestFlight build can write | `CloudKitBackend.recordType` | `docs/TESTFLIGHT.md` steps 8 and 9 (by hand in the Console) | n/a |
| U12 | CKSyncEngine on the shared database starts delivering a zone right after `accept`, we resolve `serverRecordChanged` by overwriting (we are the only writer of our records), and the cache we keep matches the engine state | `CloudKitBackend.handleEvent`, `acceptShare` | M0 steps 3 and 4 | n/a |
| U13 | Tapping a share link opens the app and delivers the share metadata through the scene delegate (`userDidAcceptCloudKitShareWith`). The spike used paste only | M6 `ShareLinkOpener` | not covered by the spike: tap a link in Messages on a TestFlight build | paste a link |
| U16 | The owner's phone can read the join request a joiner wrote into the door, and the joiner can read the owner's `Decision` there (the door stays shared after it is closed) | `GroupSharing.collectRequests`, `reconcileJoiner` | M0 steps 5, 6b, 7, 8 | the door keeps its participants |
| U17 | A zone I accept but that is not the zone the roster names is left again with `leave(zone:)` | `GroupSharing.reconcileMember` step 3 | M0 step 15 | `leave` |
| U18 | When a member deletes their zone, the other phones see that zone disappear from their shared database (not an error), so "a zone I had accepted vanished" can mean "left" | `GroupSharing.reconcileMember` step 1b | M0 steps 13 and 14 | the zone leaves `visibleZones()` |
| U19 | When the owner deletes the hub, every member sees the hub vanish and nothing else changes; the oldest member can then create a new hub zone with the same name under their own account and share it | `handleHubGone`, `rebuildHub` | M0 steps 2, 13, 14 | same as above |
| U20 | A person who is removed from a share (hub or someone's zone) sees it vanish, and cannot tell it apart from a deleted zone. A removed person is told apart from "the owner left" by the owner's own zone: if it is still there, wait; if no other member's zone is reachable, treat it as removed | `handleHubGone` steps 2 and 3 | M0 steps 11 and 12 | same as above |
| U21 | A joiner can leave the door share right after the hub is accepted without losing the hub | `reconcileJoiner` | M0 step 15 | `leave` |
| U22 | `registerForRemoteNotifications` at launch plus the CloudKit entitlement is enough for CKSyncEngine's silent pushes (no notification permission prompt needed) | `AppDelegate` | M0 steps 9 and 10 | n/a |
| U23 | Signing out of iCloud or switching Apple ID reaches the app as a CKSyncEngine `accountChange` event; the app then drops every shared group | `CloudKitBackend.handleEvent`, `AppModel.purgeSharedGroups` | sign out in Settings on a TestFlight build | `switchAccount` |
| U24 | The simulator now shows Apple's real Screen Time prompt (it used to fail at once). The UI test turns it down; on a device the person allows it with their passcode | `HabitEditorUITests` | real iPhone | n/a |
| U14 | Zone names such as `m-<group>-<user hash>` are accepted by CloudKit | `GroupZones` | any spike step that creates a zone | any name |
| U15 | Looking up a person by user record ID for `addParticipant` works for people who are not in the owner's contacts | `CloudKitBackend.addParticipant` | M0 step 2 uses two Apple IDs that may not know each other | n/a |

How to read the log: if a spike line fails, find its row here, and fix `CloudKitBackend.swift`. The group rules and tests
do not change, because they only see `SharingBackend`.

## Added after the code review (v2.2)

| # | What we assume | Where | Check on a device |
|---|---|---|---|
| U25 | A share's metadata (zone id and owner) can be read with `shareMetadata(for:)` BEFORE accepting, so a forged pointer is refused with nothing imported | `CloudKitBackend.peekShare` | M0 step 16 (peek a share you were sent, before accepting) |
| U26 | A tapped invite link while the app is NOT running arrives in `scene(_:willConnectTo:)` as `connectionOptions.cloudKitShareMetadata` | `ShareSceneDelegate.scene(_:willConnectTo:)` | M0 step 17 (cold launch) |
| U27 | A zone deleted by its owner, and a zone the user purged in iCloud settings (`.purged`/`.encryptedDataReset`), both arrive as database deletions; our own purged zones are rebuilt from the local file | `CloudKitBackend.handleEvent`, `handleHubGone` | M0 step 18 |
| U28 | Setting `publicPermission = .none` removes every public (link-joined) participant but keeps the ones the owner added by user ID | `InMemoryCloud` models this; the real path never calls `.none` | M0 step 19 |
| U29 | `allRecordZones()` on the private database lists every zone I own, for a full delete-all even after a cache loss | `CloudKitBackend.ownedZones` | M0 step 20 |
| U30 | CKSyncEngine `accountChange` names the new user (signIn / switchAccounts / signOut), so groups of the signed-in account are kept and others dropped | `CloudKitBackend.handleEvent(.accountChange)` | sign out / switch on a TestFlight build |
| U31 | The owner can find a person by Apple ID **email or phone** (`shareParticipant(forEmailAddress:)` / `forPhoneNumber:`) and add them read-only; a person with no iCloud on that address throws, and we show "This person isn't using iCloud with that email or phone" | `CloudKitBackend.addParticipant(lookup:)`; in the app Apple's sharing sheet does the lookup | M0 step 5 | `directory` lookup; unknown → `lookupFailed` |
| U32 | An accepted participant (not only the owner) can read the hub share's participant list with acceptance status, so every member knows who accepted | `CloudKitBackend.participants(of:)`, `reconcileMember` step 2 | M0 step 7 on B as well as A | owner and accepted participants only |
| U33 | A person the owner invited has role `.privateUser` (and a link-joiner `.publicUser`), so `invited = role == .privateUser` | `CloudKitBackend.participants(of:)` | M0 step 7 (role 3) | `invited` flag set by `addParticipant` |
| U34 | `UICloudSharingController` with `availablePermissions = [.allowPrivate, .allowReadOnly]` hides "anyone with the link" and "can make changes", and adds people as private read-only participants of the existing hub share | `CloudSharingSheet` | M0 step 19 | not modelled (UI only) |
| U35 | A `sharedGoal` record in the hub reaches read-only members through CKSyncEngine as fast as `group` does | Shared streaks M3 | two phones | fake delivers on next sync |
| U36 | An invitee can accept a hub that carries a `sharedGoal`; a read-only participant cannot write one (`permissionFailure`) | Shared streaks M3 | two phones | read-only write refused |
| U37 | The goal's stored first weekday gives the same week on two phones with different regions | `SharedStreakRules` period math | two phones, two regions | pure function, tested |
| U38 | Whole-period quiet (no heartbeat, no check-in) is the right "inactive" signal for a weekly goal | `SharedStreakRules` member state | a real quiet week | pure function, tested |
| U39 | After a person leaves, the other phones keep the ledger and show `waiting` without a destructive inference (two-sync rule) | Shared streaks M4 | two phones | modelled |
| U40 | `UICloudSharingController` can add people to an existing hub after creation (Invite on the detail screen) | Shared streaks M3 | device | not modelled (UI) |
| U41 | An older build ignores a hub whose group record has `schemaVersion >= 2` | M3a | an old TestFlight build next to a new one | decode test only |
| U42 | The campfire look on every restyled screen in light, dark, large text and Reduce Motion; the completion banner and its haptic | M2, M6 | device, or simulator screenshots when the Mac is free | screenshots only |

## UI consistency (ui-campfire branch)
- Light and dark screenshots of 12 screens were reviewed on the simulator (iPhone 17 Pro). Not covered: the Screen Time check page (Sleep habits need Screen Time access, unavailable in the simulator), largest Dynamic Type, Reduce Motion, the sharing sheet and alerts (system UI).
- `campfire.screen` accessibility id per screen was not added (an identifier on a Form can spread to its rows).
| U43 | `creatorUserRecordID` / `lastModifiedUserRecordID` are set by the server for records others write in shared zones (every owner-only and author check rests on it) | `CloudKitBackend` record mapping, `SharedRecordRules` | two phones, CloudKit Development | fake sets them |
| U44 | A read-only participant's write is refused, and a removed participant's access ends at once | shared streak zones | two phones | modelled |
| U45 | `leave(zone:)` by deleting the share record works for shared-streak hubs and member zones; `participants()` returns invited, accepted and displayName as assumed | `CloudKitBackend` | two phones | modelled |
| U46 | A tapped shared-streak invitation on a cold launch arrives through `connectionOptions.cloudKitShareMetadata` | `ShareSceneDelegate` | device | not modelled |
| U47 | How a deleted zone and a removed participant show up in `visibleZones()` (hand-off and "I was removed" depend on it) | `SharedStreakSharing+Leaving.handleHubGone` | two phones | modelled |
| U48 | Two accepted shares with the same hub zone name (old owner's and the successor's) can exist side by side during a hand-off | `rebuildHub`, `handleHubGone` | three phones | modelled by owner |

## Groups migration (M5c, docs/MIGRATION_REVIEW_M5a.md)
| U49 | A second iPhone/iPad on the same iCloud account that still runs an old build sees my zone gone and may rebuild the old group from its copy. New builds have no group code, so a tombstone would not help; the sheet asks the person to update the other device too | `LegacyGroupLeaver`, old `handleHubGone` | two devices, one account | not modelled |
| U50 | TestFlight downgrade: an older build rewrites `funstreak.json` without `sharedStreaks` and `groupsMigration` (kept at version 2 on purpose: an older build treats any other version as a v1 file and would lose all results) | `AppData`, `JSONFileRepository` | old and new TestFlight builds | not modelled |
| U51 | The backup file gets `.completeFileProtectionUntilFirstUserAuthentication` and stays out of the device backup (`isExcludedFromBackup`); ShareLink can still read it after first unlock | `GroupMigration.writeBackup` | device | exclusion tested, protection not |
| U52 | An owner's hand-off on old builds: after my zone and the hub go, the oldest member's phone rebuilds the hub and writes `hubAnnounce` into its zone, which my phone sees before leaving it (30-day cap) | `LegacyGroupLeaver.finishHandOver` | an old build next to a new one | modelled |
| U53 | `leave(zone:)` of an already-gone share maps to `.zoneNotFound`, and `visibleZones()` drops a left or deleted zone after the next fetch, so the leave check does not keep a group pending forever | `CloudKitBackend.leave`, `LegacyGroupLeaver.leave` | device | modelled |
| U54 | `FSRecord.payload` as Bytes (List): a one-element `[Data]` saves, syncs through CKSyncEngine to a shared zone and reads back as `[Data]`; plain-Bytes records from before still read | `PayloadField`, `CloudKitBackend.fill` | two phones, CloudKit Production (TestFlight) | unit-tested on CKRecord only, never on real CloudKit |
| U55 | `funstreak-store/schema-with-share.ckdb` imports in the Console and its `cloudkit.share` field list and grants match what Apple creates (hand-written, fallback for TESTFLIGHT 8c) | CloudKit Console Import Schema | Console, Development only, after an Export Schema backup | not checked |

## Public database (Plan B, docs/PUBLIC_DB_PLAN.md)

Simulator probe on 2026-12-04 (CloudKit Development, iCloud signed in, personal storage full): save, creator ID
(`__defaultOwner__` on the writer's own phone), query by tag (seen on try 2), query by tag + creator, 900 KB box, delete,
1 and 6 subscriptions all PASS. Still open:

| # | Assumption | Where it matters | How to check | Today |
|---|---|---|---|---|
| U-P1 | A non-creator's update or delete of an `SSBox` record is refused (`permissionFailure`) | every "only my own record" rule | two phones (DEVICE_TEST 9) | fake refuses |
| U-P2 | Query by `tag` and by `tag` + `___createdBy` works in **Production** after the deploy | invite, hub, member reads | TestFlight (DEVICE_TEST 3) | Development PASS |
| U-P3 | "Delete all my shared data" finds every record I made (query by creator only) | App Store 5.1.1(v) | device | fake |
| U-P4 | `CKQuerySubscription` silent pushes arrive on TestFlight builds | quick updates | two phones | Development save PASS, delivery not seen |
| U-P6 | `creatorUserRecordID` is the same opaque ID on every reader's phone (the writer itself sees `__defaultOwner__`) | owner pinning, roster | two phones | mapped in code |
| U-P7 | Public writes use no personal iCloud storage (a full iCloud can still share) | the reason for Plan B | device with full iCloud | Development PASS on the sim |
| U-P8 | `.allKeys` save replaces my existing record without fetching it first | every re-publish | device | fake |
| U-P9 | Rate limits with 2-9 phones (`requestRateLimited` + retry) | busy groups | two or more phones | mapped to "offline, try again" |
| U-P10 | The key rotation reaches a phone that was offline for several removes (hubs kept 30 days) | Remove | two phones, one offline | fake |
| U-P11 | The old CKShare clean-up deletes my `ss-*` zones and leaves accepted ones on a real account | P7 clean-up | a phone with a build-65 streak | fake |

| U-P12 | Public-database free limits cover photos (about 60 MB per busy streak) | P9 | Console > Usage | estimate only |
| U-P13 | A `photoData` Bytes field (up to 300 KB) saves and is left out of queries by `desiredKeys` | P9 | Development, then Production | fake |
| U-P15 | `PhotosPicker` gives the image with no library prompt; the ImageIO re-encode drops every metadata block | P9 | device | metadata stripping unit-tested |
| U-P16 | Console Production can fetch and delete a public record by `recordName` (report takedown) | P9 | Console | not checked |
| U-P17 | `SensitiveContentAnalysis` for a sender-side filter (not in v1) | P9 | docs + device | not used |
| U-P18 | Guideline 1.2: report + hide + blur accepted for an invite-only group app | P9 | App Review | only Apple can say |
| U-P19 | `___createdBy` index exists in Production | invite lookup | Console after deploy | Development only |
| U-P20 | A 200 KB sealed photo downloads fast enough on cellular, and 8 in a row | P9 | device | not checked |

| U-P21 | iCloud key-value storage (`ubiquity-kvstore-identifier` entitlement) is in the TestFlight provisioning profile, and a hidden person shows as hidden on a second phone of the same Apple ID | P9 hide list | two phones, one Apple ID | in-memory fake only |

U40, U43-U47 (CKShare shared streaks) no longer apply: that path is removed in P7.
