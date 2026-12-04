# Plan B: Shared Streaks on the CloudKit public database

Status: PLAN ONLY, for review. No code yet.
Why: with CKShare, every shared streak lives in the owner's private database and uses their personal iCloud storage.
On build 65 a full iCloud blocked Invite (`save CKShare · CKError 25 quotaExceeded`), and Production also lacked
`cloudkit.share`. The public database counts against the app's container quota, not the person's.

## 0. Summary of the design

| Part | Today (private/shared DB) | Plan B (public DB) |
|---|---|---|
| Where data lives | owner's private DB zones, shared by CKShare | public DB, default zone |
| Who can read | invited iCloud users only (server enforced) | any signed-in app user who finds a record; content is **end-to-end encrypted** |
| Who can write a record | zone permission | record creator only (public DB default role) |
| Invite | Apple's sharing sheet, CKShare URL | a link with a secret key, sent with the normal share sheet |
| Discovery | zone change fetch | `CKQuery` on one opaque, queryable `tag` field |
| Updates | CKSyncEngine | query on open / after a write / on push from a `CKQuerySubscription` |
| Personal iCloud storage | used | **not used** |

Records: per streak, **one hub record** (owner) plus **one member record per person**. Not one record per result.
This keeps requests, metadata and rate-limit risk small (at most 9 records per streak).

## 1. Challenges to the brief (my recommendations)

1. **Do not force the new transport through `SharingBackend`.** That protocol is about zones, shares and participants
   (`createShare`, `acceptShare`, `addParticipant`, `peekShare`, `deleteZone`...). Faking zones on the public DB would
   hide a real change: ownership becomes per record, not per zone. Recommend a new, small protocol `PublicStore`
   (save my boxes, query by tag, delete mine, subscribe) with an `InMemoryPublicStore` fake and a `CloudKitPublicStore`.
   The domain layer (`SharedStreakRules`, `SharedStreakPeriods`, payload validation, finality, owner authority, rejoin
   as a new stint) is reused unchanged. `SharingBackend`/`CloudKitBackend`/`InMemoryCloud` stay only for the old-data
   clean-up (P7) and the people-groups migration leaver, then can go.
2. **One record per person, not one per result.** The old design wrote a record per result/heartbeat/break. On the
   public DB that means many queries, visible activity patterns and more rate limiting. A member record holds the
   person's whole state for that streak (link, heartbeat days, last 60 days of results, breaks, public key).
3. **No `recordName` / `modificationDate` index.** Any QUERYABLE field lets a modified client enumerate records
   (`tag != ""`, `modTime > distantPast`). We need one queryable field (`tag`) and accept that its existence leaks
   metadata (see 3.4). Do not add more indexes "to be safe": Production is add-only.
4. **Join needs the owner's Yes/No.** A link is a bearer secret: anyone it is forwarded to can ask to join. With CKShare
   the server checked the invitee; here nothing does. Recommend: a join request shows on the owner's phone as one
   Yes/No question ("Sam wants to join Walk"); max 8 people stays. (User decision D1.)
5. **Removal needs key rotation to mean anything.** A removed person keeps the key and could keep reading. Plan includes
   rotation (P6); without it, "Remove" only stops counting and showing them. (User decision D3.)

## 2. Record type and schema (exact Console steps)

One new record type in the **public** database. Use plain types (lesson from `payload` Bytes (List): pick once, it is
permanent in Production).

| Record type | Field | Type | Index | What it holds |
|---|---|---|---|---|
| `SSBox` | `tag` | String | **Queryable** | 32 hex chars = HMAC(tagKey, "fs-tag-v1"); same for every record of one streak (per key generation) |
| `SSBox` | `box` | Bytes (single, not List) | none | sealed, padded payload (section 3) |

- No other fields. `kind`, version, names, days: all inside `box`.
- System fields used (no index needed): `recordID.recordName`, `creatorUserRecordID`, `modificationDate`, `recordChangeTag`.
- Security role: keep the public DB default for the type: **World: Read, Authenticated (iCloud): Create, Creator: Write**.
  Check it in Console > Schema > Security Roles. Nothing else may write a record.
- `cloudkit.share` and `FSRecord` are no longer needed for shared streaks (they stay deployed; harmless).

User steps (Console, YOU DO THIS):
1. CloudKit Console > `iCloud.com.christinezhou.funstreak` > **Development** > Schema > Record Types > **+** > `SSBox`.
2. Add field `tag`, type **String**; add field `box`, type **Bytes** (not List). Save.
3. Schema > **Indexes** > `SSBox` > add **QUERYABLE** on `tag`. Save.
4. Security Roles: confirm `SSBox` has World Read, iCloud Create, Creator Write.
5. Deploy Schema Changes to Production (add-only, cannot be undone). The list must show only `SSBox`, `tag`, `box`,
   the `tag` index.
A Debug-only "Public DB probe" (P0) writes, queries and deletes one `SSBox` in Development, so 1-3 can also be created
by running it once on a signed-in simulator (iCloud storage is not used by public DB writes, so a full iCloud is fine).

## 3. Crypto and identifiers

### 3.1 Keys (CryptoKit)
- Per streak, the owner makes a random 256-bit **master key** `K` (`SymmetricKey(size: .bits256)`).
- HKDF-SHA256 from `K` with distinct info strings: `encKey` ("fs-enc-v1"), `tagKey` ("fs-tag-v1"), `nameKey` ("fs-name-v1").
- `K` is stored only on members' phones (in the app's data file, which already has file protection; consider Keychain:
  see risk R6) and in the invite link. **Never** in any CloudKit record.

### 3.2 Sealing
- `box = ChaChaPoly.seal(pad(zlib(JSON)), using: encKey, authenticating: AAD)`; random 12-byte nonce per seal (CryptoKit default).
- AAD = `"fs-box-v1|" + tag + "|" + recordName + "|" + kind`, so a record cannot be moved to another slot or streak.
- Padding to 512-byte buckets hides small size differences (e.g. one result more). Record cap 1 MB; a member record with
  60 days of results is about 3-6 KB before compression.
- Inner JSON carries `schemaVersion`; unknown versions are skipped (`unsupported`), never crash.

### 3.3 Record names (deterministic, opaque)
- Hub: `h-` + hex(HMAC(nameKey, "hub|" + ownerUserID))[0..32].
- Member: `m-` + hex(HMAC(nameKey, "member|" + userID))[0..32].
- Deterministic names make upsert simple and let a reinstalled phone find its own record again.
- Squatting: a fellow member (who knows `nameKey` and my user ID) could create my record name first. Readers always
  bind a record to the person by the **server-set `creatorUserRecordID`**, never by name or payload; a squatted name is
  ignored. My phone then writes to `name + "-1"` (and readers accept the member's record under either name).
- Member identity inside payloads: `memberKey = hex(HMAC(nameKey, "who|" + userID))` (opaque per streak). Display names
  and habit names are only inside `box`.

### 3.4 What an outsider can still see (be honest)
Any signed-in app user can, with a modified client, enumerate `SSBox` records by querying `tag`. They see: how many
streaks exist, records per tag (group size + 1), record sizes (padded), modification times, and creators' iCloud
user record IDs (opaque, per-container; not names or emails). They cannot read goal, names, habits, results or breaks.
The privacy label and policy must say so (docs/PRIVACY_LABEL.md update in P7).

## 4. Payloads (inside `box`)

| kind | record | writer | contents (existing types reused) |
|---|---|---|---|
| `hub` | `h-...` | owner | goal (`SharedGoalPayload`), roster (`RosterEntry` with `memberKey`, name, state, stints), owner ledger (`periodRuns`), `ended`, `handoff` (successor memberKey), `rotation` (section 7), owner heartbeat day |
| `member` | `m-...` | each person (owner too) | link (`StreakLinkPayload`), heartbeat days, results (last 60 days, `ResultPayload`), breaks (`ExceptionPayload`), display name, X25519 public key, `leftDay` |

- A join request is simply a member record whose `memberKey` is not in the roster yet. The owner's phone asks Yes/No.
- Readers keep every existing check: `Limits.clean`, plausible days, `Limits.emoji`, roster caps, author binding.

## 5. Invite link

Recommendation: **universal link with the key in the fragment**, plus a `funstreak://` fallback.

| Option | For | Against |
|---|---|---|
| `funstreak://join#k=...` only | no web or entitlement work | often not tappable in Messages/Mail; if the app is missing nothing happens |
| `https://<domain>/j#k=...` universal link | tappable everywhere; app missing -> a web page says how to install | needs associated domains + an `apple-app-site-association` file at the **domain root** |

- Link: `https://christinezh0u.github.io/j#k=<base64url 32 bytes>` (43 chars). The fragment is never sent to the web
  server, so GitHub never sees the key. Link previews fetch the page without it.
- **Gotcha:** the existing site is a project page (`christinezh0u.github.io/funstreak-support/`). Universal links read
  `/.well-known/apple-app-site-association` at the **root**, which only a user site repo named `christinezh0u.github.io`
  serves. It needs that repo with `.nojekyll`, the AASA file (appID `8GJMM3BB96.com.christinezhou.funstreak`, path
  `/j`), and a `j/index.html` page: "Open in Fun Streak" (`funstreak://join#k=...` built by the page's JS from the
  fragment) and "Get Fun Streak" (TestFlight link now, App Store later). **Publishing needs the user's yes** (D2).
- App side: Associated Domains capability `applinks:christinezh0u.github.io` (App ID + both entitlements files) and a
  `CFBundleURLTypes` entry for `funstreak`. Both routes feed the same `JoinLink.parse(url)`.
- Cases: opened twice / already a member -> open that streak. Ended -> "This shared streak has ended." Rotated key (old
  link) -> hub says "rotated" and the phone is not in the new wrap list -> "This invite link was reset. Ask for a new
  one." Full (8) -> existing message. Not signed in -> "Sign in to iCloud in Settings to join." Bad/garbled link ->
  existing "This link does not work any more."

## 6. Sync

- **Fetch**: `CKQuery(recordType: "SSBox", predicate: tag == T)` on the public DB, `desiredKeys` all, results ≤ 9 + old
  hubs. Skip decrypting records whose `recordChangeTag` is cached. No zone change tokens exist on the public DB.
- **When**: on app foreground, after my own write (debounced 1.5 s, as today), on pull-to-refresh, and on a silent push.
  Minimum 30 s between fetches per streak unless forced.
- **Push**: one `CKQuerySubscription` per streak on `tag == T`, options create/update/delete, silent
  (`shouldSendContentAvailable`). Subscriptions are saved per device; removed on leave. Pushes are hints only.
- **Write**: `CKModifyRecordsOperation`, save policy `.changedKeys` for my one record; retry `serverRecordChanged` by
  re-reading and re-writing (I am the only writer of my record). `requestRateLimited` / `zoneBusy` / network: back off
  by `retryAfterSeconds`, keep the change pending (persisted), resend later.
- **Rate limits**: per streak per sync = 1 query + at most 2 writes. A user with 5 streaks opening the app = 5 queries.
  Batch writes across streaks in one operation (≤ 400 records).
- **Errors**: reuse `CKErrorMapper`, step names (`CloudStep`) and Copy details.

## 7. Leave, end, remove, hand-off, rotation

Existing rules stay; only the transport changes.
- **Leave**: I write my member record with `leftDay`, then delete it after the others' grace (or at once; readers keep
  my past days from their own cache, as now). Remove my subscription. My own habit stays.
- **End** (owner): hub `ended = day`; everyone keeps a read-only copy; members delete their records; owner deletes the hub
  after `abandonAfter` (30 days).
- **Owner leaves (hand-off)**: owner writes hub `handoff = oldest active memberKey`, then leaves. The successor writes a
  new hub record (`h-` from their own user ID) copying roster and ledger. Readers accept a hub only along the chain:
  creator == original owner, or creator == the `handoff` named by the previous accepted hub.
- **Owner vanished** (no hand-off, no owner heartbeat for `abandonAfter` = 30 days): the oldest active member takes over
  the same way; readers accept it under the same 30-day rule (existing `missingGrace`/`abandonAfter`).
- **Remove someone** (owner): roster state `removed`; everyone stops counting/showing them at once. Honest limit: they still
  hold `K`. **Rotation (P6)** fixes forward secrecy: owner makes `K2`, wraps it for each remaining member with
  X25519 (owner private key + member public key from their record) + HKDF + ChaChaPoly, writes the wraps into the old
  hub (`rotation: {newTagHint, wraps: {memberKey: box}}`), then writes the new hub under the new tag. Members move
  over on next sync. The removed person can still read what was written before the rotation, and nothing after.
  "Reset invite link" uses the same rotation.
- **Delete all my shared data**: delete every `SSBox` I created for each streak I know (names are deterministic), and my
  subscriptions. Records on phones that never come back stay as encrypted leftovers (no way to query by creator
  without another index; not worth it).

## 8. Account states

| State | Read | Write | App shows |
|---|---|---|---|
| Signed in | yes | yes (no personal quota) | normal |
| Not signed in | public DB reads work without an account (UNVERIFIED U-P3) | no | existing streaks read-only; Invite/Join: "Sign in to iCloud in Settings to …" |
| Restricted / switched account | as above | per new account | existing account-switch purge: drop streaks of the other account (keys too) |

Writes need an account because CloudKit must set `creatorUserRecordID`.

## 9. Old TestFlight data (no migration, no crash)

- `SharedStreak.cloud` (zone-based `SharedCloud`) decodes leniently already. On first launch of the new build, a streak
  with old `cloud` and no `publicKey` becomes **local-only** (history kept, "Invite again" to share it on the new system).
- Best-effort clean-up while signed in: delete my own `ss-hub-*`, `ss-m-*`, `ss-inbox-*` zones from the private DB once
  (frees the testers' iCloud space); leave shares I accepted. Failures are ignored and retried next launch.
- Old CKShare links: `acceptInvite(url:)` answers "This link does not work any more. Ask for a new one."
- Remove UICloudSharingController / `CloudSharingPresenter` / `createShare` use for shared streaks.

## 10. Milestones (each small, each with tests)

| # | What | Tests | Effort |
|---|---|---|---|
| P0 | Debug-only "Public DB probe": save/query/delete one `SSBox` and one `CKQuerySubscription` in Development; the user creates + deploys `SSBox` (section 2) | probe log on a signed-in simulator / device | 0.5 d + user |
| P1 | `StreakKeys` (K, HKDF, tag, names, memberKey), `Box` seal/open + padding + AAD, `JoinLink` format/parse | pure unit tests: round trip, wrong key, moved record (AAD), garbled links, fragment-only key | 1 d |
| P2 | `PublicStore` protocol, `InMemoryPublicStore` (creator-only writes, server-set creator, query by tag, rate-limit + failure injection), `CloudKitPublicStore` | store contract tests run against the fake | 1 d |
| P3 | `PublicStreakSync`: share (hub + my record + link), accept link -> join sheet, join (member record), owner Yes/No approval -> roster, reconcile (validate, import into the existing model), publish mine; existing rules reused | multi-phone tests on the fake (port the M3/M4 scenarios: join, both check in, Together count, finality, rejoin stint, forged/squatted records ignored) | 2 d |
| P4 | Leave, end, remove (no rotation yet), hand-off, abandoned owner, delete-all | ported M4/M4b tests | 1.5 d |
| P5 | Invite UI: ShareLink with the link; universal link + `funstreak://` handling; `j/index.html` + AASA (publish needs yes); associated-domains entitlement | link routing unit tests; UI test with a seeded join link | 1 d + user |
| P6 | Key rotation for Remove and "Reset invite link" (X25519 wraps) | rotation tests: removed member cannot open new boxes; others move over | 1 d |
| P7 | Old-data handling (section 9), remove CKShare paths, docs: TESTFLIGHT schema steps, DEVICE_TEST rewrite, UNVERIFIED, PRIVACY_LABEL | decode of old files; clean-up best effort | 1 d |
| P8 | TestFlight device pass, 2 phones (DEVICE_TEST) | — | user |

Total about 9-10 working days of code, plus user steps (schema, site publish, App ID capability, TestFlight upload).
Reviews: a separate review of this plan before P0; a code review after P3 and after P6.

## 11. Decisions for the user

- **D1** Join approval: owner Yes/No per request (recommended) or auto-accept up to 8.
- **D2** Publish the user site `christinezh0u.github.io` (new repo) with the AASA file and `/j` page (recommended), or
  ship with `funstreak://` only (links may not be tappable; no install page).
- **D3** Key rotation in the first public-DB TestFlight (recommended before App Store) or later.

## 12. Risks

- **R1** Metadata visible to other app users (section 3.4). Content is safe; counts/times/creator IDs are not.
- **R2** Public DB rate limits under many users are not documented as numbers; backoff + 1-record-per-person design.
- **R3** Universal links on a GitHub Pages user site: AASA content type and `.well-known` serving (U-P5).
- **R4** A leaked link lets strangers ask to join (D1 mitigates) and, before rotation, read the streak.
- **R5** Owner who never returns leaves a stale hub; 30-day take-over handles it, with a visible "taken over" note.
- **R6** `K` in the app data file: readable by anyone with the unlocked phone's backup. Keychain (`AfterFirstUnlock`,
  not synced) is safer; small extra work in P1. Recommended.
- **R7** Push for public DB `CKQuerySubscription` can be delayed or dropped; foreground fetch is the real sync.
- **R8** Production schema is add-only: `SSBox` fields must be right the first time (P0 probe before deploy).

## 13. UNVERIFIED (needs real CloudKit / devices)

| id | What |
|---|---|
| U-P1 | Public DB default security role on `SSBox` refuses an update/delete by a non-creator (`permissionFailure`) |
| U-P2 | `CKQuery` on `tag ==` works with only `tag` QUERYABLE (no `recordName` index), in Development and Production |
| U-P3 | Public DB reads work when not signed in; writes fail with `notAuthenticated` |
| U-P4 | `CKQuerySubscription` on the public DB delivers silent pushes on TestFlight builds |
| U-P5 | Universal link from `christinezh0u.github.io/.well-known/apple-app-site-association` opens the app and keeps the `#k=` fragment in `webpageURL` |
| U-P6 | `creatorUserRecordID` of public DB records is the same opaque ID on every reader's phone |
| U-P7 | Public DB writes use no personal iCloud storage (a full iCloud can still create/join) |
| U-P8 | `.changedKeys` upsert of an existing record by its creator works without fetching it first |
| U-P9 | Rate-limit behaviour (`requestRateLimited` + `retryAfterSeconds`) with 2-9 phones syncing |
