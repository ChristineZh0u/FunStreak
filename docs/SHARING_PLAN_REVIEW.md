# Review of SHARING_PLAN.md at 89e0922

I read the plan and the code (`Models`, `SleepSettler`, `SleepNightStore`). I did not read `Repository.swift` or `FunStreakMonitor.swift`, so point 31 does not check them. I checked the CloudKit docs for CKShare, CKShare.init(recordZoneID:), publicPermission, CKFetchShareParticipantsOperation, LookupInfo, CKSyncEngine and CKDatabaseSubscription. I did not open the quota, schema-deploy or App Store label pages. Where those come up, I say what I could not confirm.

## A. CloudKit facts

1. **Confirmed.** One share per record or zone ([CKShare](https://developer.apple.com/documentation/cloudkit/ckshare)). A share holds at most 100 participants, each needing an iCloud account ([CKFetchShareParticipantsOperation](https://developer.apple.com/documentation/cloudkit/ckfetchshareparticipantsoperation)). A private share cannot be accepted until the owner adds the person. A zone share lands in the participant's shared database ([init(recordZoneID:)](https://developer.apple.com/documentation/cloudkit/ckshare/init(recordzoneid:))). `LookupInfo` accepts a user record ID. CKSyncEngine allows one engine per database and needs the Remote notifications entitlement ([CKSyncEngine](https://developer.apple.com/documentation/cloudkit/cksyncengine-5sie5)). Database subscriptions work in the shared database ([CKDatabaseSubscription](https://developer.apple.com/documentation/cloudkit/ckdatabasesubscription)).
2. **Blocker. §3.3 contradicts itself.**
   - The invite sets `publicPermission = .readOnly`. A joiner who accepts through that link therefore gets read-only access.
   - Way A needs that joiner to write a `RosterPointer` into the hub.
   - Fix: pick one.
     - Set the invite share to `.readWrite`. Then anyone with the link can write to the hub, so point 8 becomes mandatory.
     - Or give the joiner a separate write path. The simplest is a per-joiner "inbox" zone.
3. **Should-fix. Zone and share IDs for members.** `userRecordID` identifies a member inside this container only. Removing a participant by ID needs the stored participant entry, so keep it. The plan never says where a joiner's `userRecordID` comes from before the first accept. The first accept happens through the hub, so I assume the hub share's participant list. Spell this out in §3.3 step 1. M4 must test it.
4. **Should-fix. Adding a participant does not notify them.** The invitee still needs the share URL, then `CKFetchShareMetadataOperation` and `CKAcceptSharesOperation`. The plan assumes this works silently between phones. It should, but M4 must prove it. Add the sequence to §3.3: the URL comes from the pointer, then fetch metadata, then accept.
5. **Should-fix. Field encryption in shared zones (§4).** `encryptedValues` is cited to the CloudKit overview page, not to a page that covers shared zones. I could not confirm it works for fields in a shared zone. Test it in M4 and write down the result.
6. **Should-fix. M4 must also test these behaviours.**
   - Whether a removed participant can read stale data.
   - Delivery of subscription pushes in the shared database.
   - Zone deletion by the owner, as seen by participants. CKSyncEngine reports `.zoneDeleted`.
   - A read-only participant leaving a share.
7. **Nice-to-have. Environments (§8.5).** TestFlight and App Store builds use Production. Development shares and share URLs do not work in Production. Say that a group made on a dev build cannot move to TestFlight. Add "Reset Development" as a step before the TestFlight test. I did not open the quota or schema-deploy pages, so the "under 1 MB" figure and the additive-only schema rule are unchecked.

## B. Design flaws

8. **Blocker. Anyone with the link joins and sees everyone, with no approval (§3.3, §5, Q3).** Every member's phone adds any new pointer as a participant automatically. A forwarded link then exposes every member's results, including children's. Fix: a new pointer is "pending". Phones add the person only after an existing member taps Allow, or the creator does.
9. **Blocker. The group flame changes when someone leaves (§3.6, §4 "Leaving").** The flame is computed from members' own zones. Leaving deletes that zone, so their past results and roster card disappear. Every phone then recomputes history. A break caused by the leaver can vanish. Past days can also become non-final. This breaks "leaving never breaks the flame". Fix, either one:
   - Keep a small `FlameDay` ledger per group: date and counted/complete flags only, no habit names. Phones append it when a day becomes final.
   - Or keep the leaver's zone, read-only, with a tombstone card, until the group ends.
10. **Blocker. "Final" has no timeout (§3.6).** A day is final only when every counted member has settled.
    - A member who never opens the app, never taps "going to bed", or is offline leaves the day "waiting" forever.
    - In `SleepSettler`, no check-in gives `.notCheckedIn` and never settles.
    - Fix: add an explicit rule. Examples: a day is final when each counted member's zone has a heartbeat after the end of their local D (use the server's modification time), or when a grace period expires (for example 48 hours after their local end of D). After that, a missing result counts as a miss. This needs a user decision (see the end).
11. **Should-fix. Nothing stops edits to finalized days.** A member can flip an old result. The flame then changes after the fact. Fix: results for a final date are write-once. Readers ignore later changes. The merge rule must say so.
12. **Should-fix. Merge rule loses unchecks (§8.3).** "Failed beats passed beats done beats nothing" means an un-check on one device never wins. Today's app toggles check-ins. Fix: store `none` as an explicit status with a timestamp. Use latest-write-wins for daily habits before they settle. Use "fail wins" only after settle.
13. **Should-fix. Sleep results are computed late.**
    - `SleepSettler.outcome` computes `.passed` lazily, only when the app runs after the wake time.
    - Nothing publishes the result at wake time.
    - Screen Time extensions have tight memory and time limits, so do not call CloudKit from `FunStreakMonitor`.
    - Expect delays of hours, and long "waiting" states.
    - Fix: say so in the plan. Add a background refresh task and a local notification at wake time. Treat the delay as normal in the UI copy.
14. **Should-fix. Bedtime after midnight conflicts with the `latestBedtime = 01:00` rule.** `SleepSettler.settleTime` has a shortcut: bedtime is assumed before midnight. A 01:00 limit needs after-midnight bedtimes. Fix: M1 must lift that shortcut and add tests, or the plan must set a 23:59 cap.
15. **Should-fix. Time zones and the night key.**
    - A sleep result for "D" belongs to the night starting on D. Group day D settles on D+1.
    - Make the key `localDate = night start date` explicit.
    - Case 12 covers a moving time zone. Add a trip that skips or doubles a date: a flight across the date line gives 0 or 2 nights in one calendar day.
    - Store the time zone per result.
    - Test join and leave on the member's local date, not UTC.
16. **Should-fix. Mirror drift (§3.4).** `streakShown` is a stored number, so it goes stale when mirrors fall behind. Fix: store the streak base, or compute the streak on the reader side from results. Turning `showHistory` off must delete old mirrors. Turning it on must backfill.
17. **Should-fix. A removed member keeps read access until each owner phone acts (§4 "Removing").** A phone that is offline or deleted never removes them. Fix: say so in the plan. Show "removal pending" in the UI. Rotate by recreating the member zone and share when removal matters, for example for kids.
18. **Should-fix. Way A lets any member edit the `Group` record, or delete it.** Fix: put pointers and `Group` in separate zones, or keep a local cache and restore the `Group` record. Also check `lastModifiedUserRecordID` on every hub record. CloudKit sets it, so it cannot be forged.
19. **Should-fix. Accepting a pointer forgery.** The owner check ("share owner = pointer memberID") is good. Also verify the share owner's ID is in the member's accepted roster. Otherwise anyone can add themselves as a pointer without being approved (see 8).
20. **Should-fix. Q5, the creator leaves. "Group ends" is the worse option.** The hub is only for finding people, not for results. Fix:
    - Every phone caches the roster.
    - If the hub zone is deleted, or the creator announces a hand-off, the oldest member rebuilds a new hub from the cache. They post the new hub URL in their own member zone, and the others accept it.
    - The flame survives because it lives in member zones and the ledger (point 9).
    - Keep "end group" as an explicit choice, not the default.
21. **Should-fix. Account changes.** Signing out of iCloud, or switching Apple ID, must clear the previous account's cache. CKSyncEngine reports account changes. Add this to M5 with a test. Also cover a new phone or restore: `MyData` comes back from iCloud, but Screen Time selections and the night store do not.
22. **Nice-to-have. Concurrent joins.** Two people joining at the same moment each add the other as a participant. Make the participant adds idempotent. Add a test.
23. **Nice-to-have. Time-zone cheating** is accepted for v1 (risk 6). Fine.

## C. Privacy

24. **Should-fix. §4 says data "never leaves the device" for unshared habits.** But `MyData` syncs to the user's iCloud private database. Fix: reword. Say it stays in the user's own iCloud and nowhere else. Offer a switch for local-only mode if wanted.
25. **Should-fix. UGC rules.** Group names, display names and emoji are text shown to other users. App Review guideline 1.2 asks for ways to report and block, plus contact info. Fix: add a "report or remove member" path and a support link. Also add a privacy policy URL.
26. **Should-fix. Kids.**
    - Link approval (point 8) is the main control.
    - Say plainly that a child's name and pass/fail are shared with the group.
    - Confirm the app is not in the Kids category.
    - Check parental consent rules in the countries you ship to (COPPA in the US, GDPR-K in the EU).
    - I could not confirm these legal points. Treat them as questions for a lawyer or the user.
27. **Should-fix. App Store label (Q9).** "Data Not Collected" is probably right only if you can never read the data, which holds for CloudKit private and shared zones. Re-check if you ever add analytics, crash reports, or a public database record. I did not open Apple's label page. The user must confirm the answers in App Store Connect.
28. **Nice-to-have. Deletion.** "Delete all data" removes zones you own. It does not remove copies other members already cached. Say so. Also add a delete-account path if the app ever gets accounts (not now).

## D. Milestones

29. **Should-fix. Move the CloudKit spike (M4) first, or run it alongside M1.** The central premise (private shares, silent accept, read-only zones) is untested, and M1-M3 are wasted if it fails. It needs the user and two Apple IDs, so schedule it early.
30. **Should-fix. M5 and M6 are underestimated.** Multiple zones, a shared-database engine, conflicts, zone deletion, account change and share accept are each their own work. Estimate M5 at 4-6 days and M6 at 3-4 days. Add a fake CloudKit layer (protocol plus in-memory fake) in M5, or the tests cannot run without devices.
31. **Should-fix. Missing tests.**
    - Concurrent joins.
    - Removal while the other phone is offline.
    - Hub deletion and rebuild.
    - Account switch.
    - Merge of two devices of one user.
    - Final-day timeout.
    - A write-once check on finalized days.
    - A forged pointer.
    - Sleep result published late.
    - Migration with a corrupt or partial old JSON file.
32. **Should-fix. Hidden dependencies for the user.**
    - The signing team 8GJMM3BB96 is needed before M4, not only M8.
    - The App Group and the monitor extension must be re-provisioned under the paid team.
    - Family Controls (Distribution) approval can take days or weeks. Request it now, before M8.
    - Simulator is weak for CloudKit sharing and push. Plan for real devices.
33. **Nice-to-have. Split or merge.**
    - Split M7: leave/remove, hub hand-off, and delete-all are three pieces.
    - Merge M2 into M1 as one "pure logic" milestone, since both are unit-test-only.
    - Add a first-run "no iCloud" state to M3, not M8.

## E. Decisions Q1-Q10

34. **Q1 (Way A).** Default is acceptable only with points 2, 8, 18 and 19 applied. Otherwise it is risky.
35. **Q2 (`UICloudSharingController`).** Fine. But it cannot enforce approval (point 8), so the approval step needs your own screen.
36. **Q3 (close after 7 days).** Risky as a default for groups with kids. Use close after first join, and require approval.
37. **Q4 (20 members).** Fine for v1.
38. **Q5 (end the group).** Wrong default. Use point 20.
39. **Q6 (leave day).** Fine, but add the ledger (point 9) or it does not hold.
40. **Q7 (empty day pauses).** Fine.
41. **Q8 (strictest rule wins).** Fine. Show the member which group set the limit.
42. **Q9.** Fine, but confirm earlier than M8, because it can change the design (point 27).
43. **Q10 (pokes after).** Fine.

## Needs the USER to decide

- Does a member who never checks in (or stays offline) break the flame? How long is the grace period (for example 48 hours)? (Point 10.)
- Must a new member be approved by an existing member or the creator before they can see anyone's data? (Point 8. I recommend yes, especially for kids.)
- When the creator leaves: hand the group to the oldest member automatically, or end it? (Point 20. I recommend hand-off.)
- When someone leaves, may the group keep an anonymous pass/fail history for the flame? (Point 9.) This decides whether "leaving" fully deletes their data.
- Are children in scope for v1? If yes, who has to approve: a parent, or the group creator? Is a legal review wanted? (Point 26.)
- Is a bedtime after midnight needed, or is a 23:59 cap fine? (Point 14.)
- Is a local-only mode wanted, for people who do not want their habits in iCloud at all? (Point 24.)
- Will you start the Family Controls (Distribution) request and set up the paid team now? (Point 32.)

**Not checked:** CloudKit quotas, the Production schema deploy page, the App Store privacy label page, `encryptedValues` in shared zones, and `Repository.swift` and `FunStreakMonitor.swift` (point 31 and its code references are unverified against those two files). No edits, builds or cloud calls were made.
