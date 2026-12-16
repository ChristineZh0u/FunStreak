# Review: docs/PUBLIC_DB_PLAN.md (commit 2b0f97c)

Read-only review. Facts marked (VERIFY) come from my memory of CloudKit and must be proven by the P0 probe.
Repo facts checked: `FunStreak.entitlements` already has `aps-environment`; `FunStreak-Info.plist` already has
`remote-notification`; iPhone only (`TARGETED_DEVICE_FAMILY = 1`). Push setup is not new work.

Counts: **3 blocker, 9 major, 9 minor** (21 findings).

## Blockers

**1. Blocker. Sections 4, 5, R4, D1. Owner approval gives no privacy.**
The link carries `K`. Anyone holding the link can query the tag, read every box (goal, names, results) and write valid
boxes before the owner taps Yes. Approval only decides who is counted. A forwarded link equals full read access until
rotation (and rotation only runs on Remove).
Fix: two keys. The link carries a join secret `Kj` and the owner's X25519 public key, never `K`. A request is a record
under a join tag, sealed to the owner's public key (ephemeral ECDH + HKDF + ChaChaPoly). On Yes, the owner wraps `K` to the
joiner's public key, written in the hub. The wrap code is already needed for P6, so cost is small. "Reset invite link" then
only changes `Kj` and the join tag (no full rotation).

**2. Blocker. Sections 3.3, 4, 7. Anyone with `K` can forge a hub, and the joiner cannot tell who the owner is.**
Readers bind records to `creatorUserRecordID`, but a joiner has no way to know which creator is the owner. The link has
no owner identity. Two hubs with different creators can both be valid boxes. A former owner after hand-off can also
rewrite their old hub (still creator-write, still chain-valid) and fork the group.
Fix: put the owner's identity in the link (owner public key fingerprint) and have the hub carry an owner signature
(Ed25519) over a monotonic `epoch` + roster. Readers accept only the highest-epoch hub signed by the key named by the previous accepted hub.
Pin the first owner at join time from the link. Hand-off = new hub with epoch+1 signed by the old owner naming the successor key.
Takeover after 30 days: define one deterministic successor (oldest roster order); others reject any other.

**3. Blocker. Sections 3.1, 7, R6. Key loss: new phone, restore, or second device kills access with no recovery.**
`K` lives only on phones. If the Keychain item is `ThisDeviceOnly` ("not synced" in R6), an iPhone upgrade or restore
loses `K` and the owner's private key. The owner loses the hub forever (nobody else can write it). Same for a second device
of one iCloud account: it shares the creator ID, cannot read the box, and would overwrite the member record.
Fix: store `K`, the member private key and the owner key in Keychain with `kSecAttrAccessibleAfterFirstUnlock`
(no `ThisDeviceOnly`; included in encrypted backups/transfers). Decide on iCloud Keychain sync
(`kSecAttrSynchronizable`) for multi-device; it uses no iCloud storage quota. Add a "lost key" path: the app detects
"my record exists but I cannot open the hub", offers "Rejoin as new stint" (needs a fresh link). State this in the plan. Test the restore case on a real phone (VERIFY whether device-to-device transfer keeps non-ThisDeviceOnly items).

## Major

**4. Major. Sections 3.3, 3.4, 6, 7. Spam/DoS on a tag, and junk that nobody can delete.**
Tags are visible to every user (`tag != ""` or any query). Any signed-in user can create unlimited `SSBox` records with a copied tag,
up to 1 MB each. Only the creator can delete them, so the owner cannot clean up; they fill the app's quota; every member's query
must page through them (100 per page, cursor). The plan only says "readers ignore" them, which costs requests.
Fix: add a QUERYABLE index on the system field `creatorUserRecordID` (Console shows it as `___createdBy`). Query per known
member `tag == T AND creatorUserRecordID == X` (≤9 small queries, or one query per creator batch), plus a join-tag query
capped at 2 pages. Ignore a creator beyond 1 pending request. Keep a developer-side purge path (Console delete, or a server-to-server
key script) and a Console storage alert. The plan's "no extra indexes" (section 1.3) is too strict: the tag already leaks enumeration,
and this index adds filtering, reinstall recovery and "delete all my data" (finding 10).

**5. Major. Section 3.3. Deterministic member names can be squatted, and the `-1` fallback can be squatted too.**
Any `K` holder (including a link-leaker) can pre-create `m-...` and `m-...-1`, `-2`. A squat makes my save fail with `permissionFailure`
(not `serverRecordChanged`), which the plan does not map.
Fix: use random record names (UUID), store the name in Keychain. After reinstall, recover by querying `tag + creator == me`.
Readers do not need names at all: take the newest `modificationDate` per creator. Drop the name HMAC and the `-1` rule. Keep recordName in AAD.

**6. Major. Section 6. Public DB queries are eventually consistent.**
After a save, a `CKQuery` may not return the new record for seconds (query index lags; fetch by recordID is consistent) (VERIFY). "Fetch after my own write" can show stale state, and a subscription push can arrive before the query sees the record.
Fix: after my write, merge my own saved record locally and do not treat "missing from query" as "deleted". Re-query once after about 5 s. Test with a probe: write then query 10 times.

**7. Major. Section 3.3, 7. `creatorUserRecordID` quirk.**
For the current user, the creator ID on the writer's own device often reads `__defaultOwner__`; other devices see the real ID (VERIFY). Roster binding (`memberKey = HMAC(userID)`) breaks if the phone compares the wrong form.
Fix: resolve my own ID with `fetchUserRecordID()` and map `__defaultOwner__` to it everywhere. Add to U-P6 and unit-test the mapper.

**8. Major. Section 7 rotation. Race and retention gaps.**
(a) Old-generation hubs and wraps must stay readable for members offline across two or more rotations; the plan lets the owner delete the hub on end/abandon and never says old-tag hubs are kept. (b) An old client keeps writing to the old tag after rotation; those records stay forever (owner cannot delete them). (c) The removed person reads the old hub and learns `newTagHint`; harmless for content but tells them the new tag exists. (d) Window between "state removed" and "rotation written" leaves them able to read.
Fix: write the new hub and wraps first, then the roster change in one step; keep a `generation` counter in AAD and payload; keep the last 3 generations; members delete their own old-generation records after moving; document that old-tag junk from the removed person cannot be cleaned (finding 4 purge).

**9. Major. Section 7 Remove / hand-off / end / leaver cleanup.**
Confirmed: owner cannot modify or delete others' records (default role: Creator write). So: Remove cannot delete the person's records; End cannot delete members' records (the plan relies on members deleting theirs, which fails for anyone who never opens the app again); a leaver who deletes late leaves records behind; hub hand-off needs a new hub record because the old one is owner-only (the plan already does this).
Fix: say it plainly in section 7 and add: a record is "dead" when its creator is removed/left or the streak ended, readers ignore it, and a client deletes its own dead records on next launch. Accept that abandoned records stay until the developer purges them. Add a monthly Console purge step to the runbook. Make the hub `ended` record and `leftDay` the only liveness inputs; do not use payload heartbeat for the 30-day owner rule, use the server `modificationDate` (payload dates can be forged by any `K` holder only for their own record, but the owner rule must use the owner's record).

**10. Major. Section 7 "Delete all my shared data" and App Store rule 5.1.1(v).**
If names or keys are lost, records cannot be found. Apple expects users to be able to delete data they created.
Fix: with the `creatorUserRecordID` index (finding 4), query "all `SSBox` created by me" and delete them. Put this in P4 tests.

**11. Major. Section 5. Install path loses the key.**
A person without the app opens the link, goes to TestFlight/App Store, installs, and the fragment is gone. After install they must tap the original link again; the plan says "Get Fun Streak" only.
Fix: page text: "After install, tap the link again." Optionally the page copies the full link to the clipboard (iOS shows a paste prompt; use `UIPasteboard` detection for patterns only). Add to DEVICE_TEST. Also note universal links do not fire when typed in Safari or tapped on the same domain; the button must use `funstreak://` as planned.

**12. Major. Section 6 push (CKQuerySubscription).**
Supported in the public DB, per user and per device, predicate on queryable fields (`tag == T` works). Silent push needs `aps-environment` (present) and `remote-notification` (present), `shouldSendContentAvailable = true` and nothing else. iOS throttles silent pushes (a few per hour) and drops them when the app was force-quit. Also your own writes trigger your own push. The `development` aps value in `FunStreak.entitlements` is fine: TestFlight and App Store builds are re-signed as production.
Fix: keep "pushes are hints" (the plan already says so). Recreate the subscription after every rotation (tag changes). Use a deterministic `subscriptionID` per tag and handle "already exists". Add a cap (VERIFY max subscriptions per user) check for 5+ streaks.

## Minor

**13. Minor. Sections 1.3, 2, R8. "Production is add-only" is overstated.**
Adding fields, record types and indexes in a later deploy works. Only removing or retyping is impossible. So the real risk is wrong field TYPES, not missing indexes.
Fix: reword. Also you can add the `creatorUserRecordID` index later, but do it now to keep one deploy.

**14. Minor. Section 2. Type choices.**
`String` tag and single `Bytes` box are right. Do not use a `Reference` (public DB references with deletion rules can cascade). Set a plan limit: `box` must stay under about 900 KB; Bytes over a few hundred KB may become an asset write on some paths. The 6 KB size is far below, so only state it. Also confirm security roles are shown per record type after deploy.

**15. Minor. Section 3.2. Crypto detail.**
Random 96-bit nonces with one key shared by up to 9 writers is safe at this volume (about 2^32 seals limit; you will do thousands). Fix: use a length-prefixed pad (4-byte length + data + zeros), not "pad to 512", so unpad is unambiguous. Zlib before sealing is fine because the sealed size is bucketed. Add salt-free HKDF is fine with distinct info strings. Add `generation` and `epoch` to AAD (finding 2, 8). Failures of `open` must not log plaintext or keys.

**16. Minor. Sections 3.4 / 3.2. Metadata the plan missed.**
(a) `modificationDate` of each creator's record equals their check-in time. With a stable creator ID across all streaks, an observer can see each person's daily habit timing and which people share groups (a social graph). Fix: batch/delay member writes by a random 0-10 minutes, or write at most once per hour; say it in the privacy text. (b) Tag stays constant for the life of a streak, so group lifetime and size are visible; rotation changes tag only on removal. Fix: derive the tag per generation and, optionally, per month (`HMAC(tagKey, "t|" + yyyymm)`) at the cost of more queries; recommend leaving as is and documenting. (c) Padded size growth over the first 60 days reveals streak age; acceptable. (d) Number of records = members + requests.

**17. Minor. Section 5. AASA hosting.**
Needs the user-site repo `christinezh0u.github.io`; `.well-known` needs `.nojekyll` (or Jekyll `include`). GitHub Pages serves the extension-less file as `application/octet-stream`; Apple's CDN accepts it in practice (VERIFY). `/j` redirects to `/j/` on Pages (301), so list both `/j` and `/j/*` in the AASA `components`. Apple caches AASA on its CDN for TestFlight/App Store installs, so changes can take hours to days; developer mode (`?mode=developer`) only applies to dev-signed builds. Associated-domains capability needs the App ID capability, a regenerated profile, and both entitlements files (plan says so). `webpageURL` keeps the fragment (VERIFY U-P5; test with an actual Messages tap). Messages/Mail previews do not send the fragment, but some chat apps, email scanners, browser history sync and screenshots store the full URL; say that the link is a secret and prefer a short-lived join secret (finding 1).

**18. Minor. Section 9 migration.**
Zone deletes should succeed with a full iCloud (VERIFY; deletes normally free space). Also remove old `CKDatabaseSubscription`s and leave accepted shares by deleting the share record from the shared DB, or old push keeps firing. Local-only streaks lose the "Together" history with partners (they start fresh); say so in the UI. Old CKShare links already answer "does not work". Do the clean-up once, flagged in settings state, not on every launch.

**19. Minor. Section 8.**
Public reads without an account: works (VERIFY U-P3). Add: iCloud Drive off does not block the public DB (VERIFY). The Keychain account-switch purge must delete keys for the old account.

**20. Minor. Sections 10, 13. Milestones and tests.**
9-10 days is light given findings 1, 2, 3: add about 2 days (join wrap, signed hub/epoch, Keychain and recovery). P0 should also probe: query consistency (6), `__defaultOwner__` (7), the `creatorUserRecordID` query/index (4), `permissionFailure` on foreign update and delete (U-P1), subscription push on a TestFlight build (U-P4), quota with a 1 MB record. Add tests: forged hub from non-owner, former-owner rewrite, flood of 200 junk records with a copied tag (reader cost bounded), double rotation with an offline member, restore without keys, squatted name. Add UNVERIFIED rows: query consistency, `__defaultOwner__`, request limits (the plan lists no numbers; do not invent them, read the Console dashboard), AASA via Pages, Keychain restore.

**21. Minor. Section 1 / D1-D3. Alternatives dismissed too fast.**
- *Keep CKShare, handle the quota error.* The root cause on build 65 was partly the missing Production `cloudkit.share` plus a full iCloud. A full free-tier iCloud is common, so keeping CKShare still blocks real users; the plan's goal is right. But the plan should record this reason and the data (how many testers had full iCloud).
- *Minimal public-DB version first:* link with `K` only, no approval, no rotation, "Remove" = soft. This is what the plan would be without findings 1, 2, 8 and is about half the work. It is only acceptable if the link is treated as a password and the UI says so. Finding 1 shows it cannot be called "private" with approval on top. Recommend either this minimal version labelled honestly, or the two-key design. Not the plan as written (approval implies a privacy the design does not give).
- *Tiny backend (for example a Worker + KV with per-streak write tokens).* Server-side ACLs give owner delete, join approval, rate limits and purge, and need no creator-ID tricks. Costs: an account, ops, a privacy policy for a server. Worth one paragraph as the fallback if P0 shows rate limits or consistency problems.

## Summary of what to change before P0
1. Two-key join (finding 1) and signed, epoch-numbered hub (2).
2. Keychain accessibility and recovery path (3).
3. Add the `creatorUserRecordID` queryable index; random record names (4, 5, 10).
4. Extend the P0 probe list (20).
