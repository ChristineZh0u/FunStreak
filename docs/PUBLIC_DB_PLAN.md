# Plan B: Shared Streaks on the CloudKit public database

Status: **v2** (review docs/PUBLIC_DB_PLAN_REVIEW.md folded in, all 21 findings accepted). Section V2 below
**overrides** sections 0-13 wherever they differ. Decisions: D1 owner Yes/No per join request; **D2 decided: `funstreak://` links only** (no universal link, no
`christinezh0u.github.io` site, no associated-domains entitlement, no AASA; V2.5 and the web parts of P5 are dropped);
D3 key rotation in the first public-DB TestFlight.

**D2 in practice (replaces V2.5):**
- Link: `funstreak://join#v1.<b64url Kj>.<b64url owner signing key>`. The `v1.` fragment is versioned and the parser
  also accepts a future `https://…/j#v1…` form, so a universal link can be added later without breaking old links.
- The share sheet sends a short message (en / zh-Hans): `Join my shared streak "<name>" on Fun Streak. Open this link
  on your iPhone: funstreak://join#v1.…  Don't have the app yet? Ask me for the TestFlight invite.`
- **Copy invite link** button on the streak screen, and **Paste invite link** (Shared Streaks + menu, and Settings):
  pasting the whole message works (`JoinLink.parse(text:)`), for chat apps that do not make `funstreak://` tappable.
- No install page: the message tells people to ask for the TestFlight invite; after installing they tap or paste the
  link again. `CFBundleURLTypes` gets the `funstreak` scheme (P5).

## V2. Review findings and their fixes

### V2.1 Keys and identities (findings 1, 2, 3, 15)

| Key | Who has it | Where it lives | Use |
|---|---|---|---|
| Identity: Curve25519 **signing** key + **key-agreement** key | each person, one pair per streak | iCloud Keychain | sign hubs (owner), receive wraps, seal join requests |
| Streak key `K` (256-bit), per **generation** | approved members only | iCloud Keychain | seal hub + member boxes (HKDF: `encKey`, `tagKey`) |
| Invite secret `Kj` (256-bit) | anyone with the link | link + owner's Keychain | find and open the invite record, nothing else |

- **The link never carries `K`.** It carries `Kj` and the owner's 32-byte signing public key:
  `https://christinezh0u.github.io/j#v1.<b64url Kj>.<b64url ownerSigningKey>` (fallback `funstreak://join#…`).
- **Invite record** (tag = HMAC(Kj, "fs-join-tag-v1")): sealed with `Kj`, **signed by the owner**: streak name,
  emoji and schedule (only what the owner chose to show), owner's key-agreement public key, `inviteEpoch`. This is all
  a joiner (or anyone with a forwarded link) can see before approval.
- **Join request** (same join tag): the joiner makes their identity keys, then seals a request **to the owner's
  key-agreement key** (ephemeral X25519 + HKDF-SHA256 + ChaChaPoly): display name, the joiner's two public keys, and
  their signature over it. Other link holders cannot open it.
- **Approval (Yes)**: the owner adds the joiner to the roster in a new signed hub (epoch + 1) that carries `K` wrapped
  to the joiner's key-agreement key. **No (or not answered)**: nothing; the request is ignored and dead.
- **Reset invite link** = new `Kj` + new join tag + new signed invite record; old links stop working. No full rotation.
- **Signed hub** (finding 2): hub envelope = `{format, generation, epoch, signerKey, sealedBox, signature}`; the
  signature (Ed25519-style Curve25519 signing) covers `tag | generation | epoch | sealedBox`. Readers accept only:
  signer == the pinned owner key (pinned from the link at join), or a key named by an accepted transfer; and only the
  **highest epoch**; equal epoch from two signers = reject both, keep the last accepted (fork guard).
- **Hand-off** = the old owner signs a hub (epoch + 1) whose payload names the successor's signing key; the successor
  then writes their own hub (epoch + 2) signed with their key. A former owner's later hubs are rejected (not the
  current signer).
- **Owner vanished**: after 30 days without a **server `modificationDate`** change on the owner's hub (finding 9, not a
  payload date), the one deterministic successor (oldest active roster entry) may sign a takeover hub; readers accept
  only that successor and only after 30 days by their own clock against the server date.
- **Storage** (finding 3): all keys in Keychain with `kSecAttrSynchronizable = true` (iCloud Keychain, uses no iCloud
  storage quota) and `kSecAttrAccessibleAfterFirstUnlock` (never `ThisDeviceOnly`), one service per app, account =
  `"<kind>.<streakID>.<generation>"`. A second device on the same Apple ID gets the same keys and the same creator ID,
  so it is the same member (writes the same record; last writer wins on that person's own record).
- **iCloud Keychain off**: keys stay on this phone (still in encrypted backups). A new phone without them sees "my
  record exists but I cannot open the hub" -> **lost key** path: "This phone does not have the key for this shared
  streak. Ask for a new invite link to rejoin." (a new stint). If the lost key belongs to the **owner**, the owner can
  no longer manage the streak; the app says "Turn on iCloud Keychain to manage this streak from a new phone" in
  Settings and on the streak; after 30 days the successor rule takes over.
- **Crypto details** (15): length-prefixed padding (4-byte big-endian length + data + zeros to a 512-byte bucket),
  zlib before sealing, AAD = `"fs-box-v2|" + tag + "|" + recordName + "|" + kind + "|" + generation + "|" + epoch`,
  random 96-bit nonces (safe at this volume), HKDF without salt and distinct info strings, `open` failures never log
  plaintext or keys.

### V2.2 Records, names, indexes, schema (findings 4, 5, 10, 13, 14)

| Record type | Field | Type | Index |
|---|---|---|---|
| `SSBox` | `tag` | String | QUERYABLE |
| `SSBox` | `box` | Bytes (single) | none |
| `SSBox` | system `creatorUserRecordID` (Console: `___createdBy`) | Reference (system) | QUERYABLE |

- **Random record names** (UUID) for every record; my record names are kept in Keychain with the keys. After a
  reinstall I find mine by `tag == T AND creatorUserRecordID == me`. Readers never trust names; per creator they take
  the newest `modificationDate`. recordName stays in AAD. No deterministic names, no `-1` fallback.
- **Queries**: one query per known member (`tag == T AND creatorUserRecordID == X`) for at most 9 members, plus one join-
  tag query capped at 2 pages for the owner; more than 1 pending request per creator is ignored. A flood of junk under
  a copied tag costs the reader at most those 2 pages.
- **Delete all my data** (10): query `creatorUserRecordID == me` (all streaks) and delete every result, page by page.
  Also covers lost names/keys. Required for App Store 5.1.1(v).
- **Schema wording** (13): adding types, fields and indexes later works; only removing or retyping is impossible. The
  risk is a wrong field type. Both indexes go in the first deploy.
- **Types** (14): no `Reference` fields of our own; `box` stays under 900 KB (planned size about 6 KB); check the
  per-type security role (World read, iCloud create, Creator write) after deploy.
- **Developer purge** (4, 9): runbook step "monthly: Console > Public DB > query `SSBox` by old tags / dead creators >
  delete", and a Console storage alert. Junk only the developer can remove.

### V2.3 Sync behaviour (findings 6, 7, 12)

- **Eventual consistency** (6, VERIFY): after my save, merge my saved record locally; "missing from a query" never
  means deleted; re-query once about 5 s later. Deletion is learned only from a tombstone in a payload (`leftDay`,
  `ended`) or a hub roster change.
- **`__defaultOwner__`** (7, VERIFY): resolve my own ID once with `fetchUserRecordID()`; map `__defaultOwner__` (and
  `CKCurrentUserDefaultName`) to it in every reader; unit-test the mapper (reuse `CloudKitBackend.resolveUser`).
- **Push** (12): one `CKQuerySubscription` per tag with a deterministic `subscriptionID` (`"ss-" + tag`), "already
  exists" is success; recreate after every rotation/tag change; silent only; pushes are hints (throttled, dropped after
  force-quit, my own writes fire my own push). Max subscriptions per user is a P0 VERIFY with 6 streaks.
- **Timing metadata** (16a): member writes are delayed by a random 0-10 minutes and at most once per hour (a check-in
  still shows at once on my own phone; "complete together" banners use my local state).

### V2.4 Leave, end, remove, rotation (findings 8, 9)

- **Plain truth** (9): nobody can modify or delete someone else's record. Remove cannot delete the person's records;
  End cannot delete members' records; a late leaver leaves records behind. A record is **dead** when its creator is
  removed/left, the streak ended, or it belongs to an old generation; readers ignore dead records; each client deletes
  its own dead records on its next launch; the rest waits for the developer purge.
- **Liveness inputs**: only the signed hub (`ended`, roster states, `leftDay`) and server `modificationDate`. Payload
  heartbeat days are shown but never used for the 30-day owner rule.
- **Rotation order** (8): (1) new `K'` (generation + 1), (2) new hub under the new tag, signed, epoch + 1, with wraps for
  the remaining members, (3) the old hub's final signed version: "moved to generation g+1" + wraps (no roster with the
  removed person), all in one save batch. The removed person sees only that a new tag exists; documented.
- **Retention**: hubs and wraps of the last 3 generations stay; members move over and delete their own old-generation
  records. Old-tag records written by the removed person cannot be cleaned (purge). The tag is per generation (16b).
  As built (P6): a closed hub is deleted only when it is past the last 3 **and** closed 30+ days ago, because a phone
  that finds no owner hub under its tag would start the takeover check. Members move their own record by saving the
  same record name under the new tag. The owner's two hub saves and the invite are three saves (not one batch); a
  retry reuses the already stored next key, so members who moved already are not stranded.
  Reset invite link: requests still waiting under the old link are dropped; those people ask again.

### V2.5 Link and install path (findings 11, 17)

- Page text: "Install Fun Streak, then tap this link again." The page shows "Copy link" (the page copies the full URL,
  fragment included, to the clipboard). No automatic clipboard reading in the app.
- AASA in a user-site repo `christinezh0u.github.io` with `.nojekyll`, `components` for both `/j` and `/j/*`; Apple
  CDN caching delays changes (hours to days) for TestFlight/App Store builds. Not published until the user says yes.
- Universal links do not fire when typed in Safari or tapped on the same domain: the page's button uses `funstreak://`.
- The link is a secret but only for asking to join (finding 1); chat apps and history may keep it, so "Reset invite
  link" is offered on the streak screen.

### V2.6 Migration and account (findings 18, 19)

- Old-data clean-up runs **once** (flag in the data file), signed in: delete my own `ss-*` zones (VERIFY works with a
  full iCloud), delete old `CKDatabaseSubscription`s, leave accepted shares. Local-only streaks say "Together history
  with your partners starts fresh on the new sharing".
- Public reads without an account and with iCloud Drive off: VERIFY in P0. On account switch, delete the old account's
  keys from Keychain with the streaks (existing purge).

### V2.7 Alternatives (finding 21)

- **Keep CKShare, handle the quota error**: rejected. Build 65 failed on a full free-tier iCloud (the user's own account),
  which is common; the friend's case was the missing Production `cloudkit.share`. Either blocks real people.
- **Minimal public-DB version** (link carries `K`, no approval, soft remove): half the work, but the link would be a
  password and the UI would have to say so. Rejected by D1/D3.
- **Tiny backend** (e.g. a Worker + KV with per-streak write tokens): server ACLs would give owner delete, approval and
  purge. Kept as the fallback if P0 shows rate limits or consistency problems that the public DB cannot meet.

### V2.8 P0 probe checks (all VERIFY items)

| Check | How |
|---|---|
| save / query by `tag` / subscription / delete | P0 (done, `860ea3f`) |
| query consistency | write, then query 10 times 1 s apart; report the first query that sees it |
| `__defaultOwner__` | compare `creatorUserRecordID` of my saved record with `fetchUserRecordID()` |
| `creatorUserRecordID` index | query `tag == T AND creatorUserRecordID == me` |
| 1 MB record | save a 900 KB box, then delete it |
| subscriptions per user | save 6 subscriptions, delete them |
| foreign update/delete -> `permissionFailure` | two accounts: phone B updates/deletes phone A's probe record (manual step, logged) |
| reads signed out / iCloud Drive off | run the query step signed out (manual) |
| push on TestFlight | device step in DEVICE_TEST (U-P4) |

### V2.9 Milestones (replace section 10)

| # | What | Effort |
|---|---|---|
| P0 | probe (done) + the V2.8 checks | 0.5 d |
| P1 | identity keys, `K`/`Kj`, HKDF, sealed boxes with padding + AAD, signed hub envelope, sealed join request, key wraps, link format, Keychain key store (+ in-memory fake) | 1.5 d |
| P2 | `PublicStore` + `InMemoryPublicStore` (creator-only writes, server creator incl. `__defaultOwner__`, eventual-consistency and flood injection) + `CloudKitPublicStore` | 1 d |
| P3 | invite record, join request, owner Yes/No, signed hubs, member records, reconcile with existing rules | 2.5 d |
| P4 | leave, end, remove, hand-off, takeover, dead records, delete all my data | 2 d |
| P5 | invite UI, link routing (universal + `funstreak://`), `j/index.html` + AASA files in the repo (not published) | 1 d |
| P6 | rotation (remove) + reset invite link, 3-generation retention | 1 d |
| P7 | old-data clean-up, remove CKShare paths, docs, privacy text | 1 d |
| P8 | device pass | user |

About 11-12 days. New tests (finding 20): forged hub from a non-owner, former-owner rewrite, equal-epoch fork, flood of
200 junk records under a copied tag (bounded cost), double rotation with an offline member, restore without keys,
squatted record name, `__defaultOwner__` mapping.

### V2.9b As built: P6 retry and P7 clean-up

- Rotation order (fix found in the P7 review of P6): the new hub is written **first** (higher epoch), then the last old
  hub that points at it, then the invite. A member therefore never learns of a key whose hub is not saved yet, which would
  look like "owner hub gone". The next hub's record name is stored on the phone before any save, so a retry after a
  failed save rewrites the same records (no stray second hub). After a key change a member waits 1 hour before a missing
  hub may start the takeover check (lag, not a gone owner).
- P7: the CKShare shared-streak code is removed (`SharedStreakSharing`, Apple's sharing sheet, the old join sheet). The
  private-database backend stays only for leaving old people-groups and for the clean-up. One-time clean-up
  (`AppData.legacySharingCleanup`): on the phone at once, an old streak becomes local-only (my habit and days stay; the
  other people, their days and the together history go; the detail says it starts fresh). In iCloud once signed in: my
  `ss-*` zones are deleted and `ss-*` shares I accepted are left; people-group zones are not touched. CKSyncEngine owns its
  one database subscription; it stays for the groups migration. A tapped old iCloud invite says it is from an older version.

### V2.10 New UNVERIFIED rows

U-P10 query consistency delay; U-P11 `__defaultOwner__` on the writer's device; U-P12 `creatorUserRecordID` QUERYABLE
query; U-P13 subscriptions per user (6+); U-P14 iCloud Keychain restore and device-to-device transfer of
synchronizable keys; U-P15 AASA served by GitHub Pages as `application/octet-stream`; U-P16 request limits (read the
Console dashboard; no invented numbers); U-P17 public reads with iCloud Drive off; U-P18 zone delete with a full iCloud.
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

## 14. P9 plan: photo proof on check-in

Scope (user defaults): shared streaks only; optional; at most 1 photo per person per check-in day; camera or library;
shrunk to about 200 KB; no EXIF or location; sealed with the streak key like every other box; members see it on the
streak detail and in the check-in row; ~~gone after 30 days~~ **kept until deleted (see 14.13)**. Personal (non-shared) habits get no photos in v1.

### 14.0 v2: review findings and their fixes (`docs/P9_PHOTO_PLAN_REVIEW.md`, all accepted; 14.0 overrides 14.1-14.12)

User decisions: P9-D1 yes (report + hide), P9-D2 yes (declare Photos), P9-D3 yes (field added before the first `SSBox` deploy).

| # | Sev | Finding | Fix (as built) |
|---|---|---|---|
| 1 | blocker | Photo query per member per sync breaks the request count and needs cursors | No photo query at all. Record name `p-` + HMAC(current key, "fs-photo-name-v1" + user + day). My member record lists `photos: [{day, name, gen}]`; readers fetch **by record ID** only names they have not cached, and check the record's creator is that member. Same name = 1 photo per day; "Change photo" overwrites it. Squatted name (other creator) -> the writer uses `name-1`. `photoTag` stays for a uniform AAD/schema and is never queried. (The `___createdBy` index exists in Development, but photos do not need it.) |
| 2 | blocker | "Report photo" did nothing; nobody could take a photo down | Report sheet: reason + switch "Attach the photo so the developer can look" (default on; the reporter chooses). Sent with Mail, or the share sheet when Mail is not set up, to xinyinaonao@gmail.com. Body: streak tag, photo record name, a hash of the creator ID, day, app version; never a key. The developer deletes the record by `recordName` in CloudKit Console > Production (see 14.13). The app hides the photo and that person's photos at once; the owner can also Remove them. Response target: 24 hours, in the help text. |
| 3 | major | Guideline 1.2 has four parts: filter, report, block, contact | Block = "Hide photos from this person", keyed by creator ID, stored in the data file, applied in every streak. Filter = every photo is blurred until tapped ("Tap to view"), with Report on it. Sender-side `SensitiveContentAnalysis` is not in v1 (needs an entitlement; U-P17). Contact = Settings > About (support email + URL). Photo rules shown once before the first photo. Review notes say groups are invite-only, owner-approved, at most 9. Fallback if rejected: ship without P9. |
| 4 | major | Rotation: old photos unreadable after reinstall; removed member keeps old keys | Each new hub carries a **key chain**: older keys still needed for photos (closed in the last 30 days), sealed under the new key. Members and new joiners restore missing old keys from it (decision: a new joiner may see the last 30 days, same group). A member drops an old key when the hub chain no longer lists it. Listings carry `gen`. Honest text: a removed person can still open photos from **before** the removal until they expire; photos after it are closed to them, and their own later photos are ignored (not in the roster). |
| 5 | major | Asset or Bytes? | **Bytes**, field name **`photoData`** (so a later Asset `photo` stays possible). A sealed photo is at most 300 KB, far under the 1 MB record limit; no temp files, no CloudKit asset cache. Every query and thumbnail fetch leaves `photoData` out (`desiredKeys`). |
| 6 | major | Plaintext and temp files | No asset temp file (Bytes). A photo waiting to upload is kept **sealed** in Application Support/PendingPhotos (file protection until first unlock, excluded from backup), deleted after the save. The picker result is loaded into memory only. Caches keep only **sealed** bytes; decryption happens in memory when a view opens; thumbnails in memory only. |
| 7 | major | Expiry used the writer's local day and clock | Expiry = server time of the photo record + 30 x 24 h, on every phone. A photo whose `day` is more than 2 days from the server time is ignored. Deletes after leave, removal or end are queued in the data file and retried (offline). Photo records are deleted before the member record that lists them. A phone not opened for 40 days leaves its photos on the server longer; readers ignore them after 30 days. |
| 8 | major | Stripping and Live Photos | ImageIO thumbnail decode (max 1600 px, transform applied), redraw into sRGB, encode with **no properties** (only the quality key). HEIC for the photo, JPEG fallback; JPEG 160 px thumb. `PhotosPicker(matching: .images)`: Live Photos arrive as stills, no videos. Tests use fixtures with GPS, EXIF, TIFF, IPTC and orientation 6. |
| 9 | major | Permissions and localization | Camera button only when the camera exists; denied/restricted shows "Open Settings". Camera string in `InfoPlist.xcstrings` (en + zh-Hans), like the app name. `PrivacyInfo.xcprivacy` declares Photos or Videos (not linked, no tracking, App Functionality). Buttons have en + zh accessibility labels. |
| 10 | minor | Metadata a photo record leaks | Added to 3.4 (below): check-in times and photo counts per member are visible to anyone who has the tag; creator IDs link one person across streaks. No upload delay in v1. |
| 11 | minor | Inconsistent names | `photoTag = HMAC(key, "fs-photo-tag-v1|g<gen>")`. Indexes: `tag` and `___createdBy` QUERYABLE (both exist in Development). |
| 12 | minor | Ordering | Photo record first, then the member record that lists it. A failed upload stays pending and never delays the check-in sync. Listings older than 30 days are ignored. |
| 13 | minor | Quota | Worst case 9 x 30 x ~220 KB = about 60 MB per busy streak on the server. Thumbnails are fetched once per photo and cached sealed. U-P12 must be read in Console > Usage before a wide TestFlight. |
| 14 | minor | Kids | The age-rating answer for user-generated content changes when P9 ships (SUBMIT_STEPS). |
| 15 | minor | Deploy order | Field is `photoData` (Bytes). Add it in Development before the first `SSBox` deploy. |

Milestones (review check 9): built as one commit as the user asked, but in this order: P9a PhotoPrep, P9b1 payload/names/seal on the fake store, P9b2 CloudKit save/fetch by name + pending queue, P6 key chain, P9c expiry and deletes, P9d1 UI, P9e report/hide/blur/rules/contact/manifest.

### 14.13 Taking a reported photo down (developer, no server)

1. Read the report email: it names the photo record (`p-...`) and the day.
2. CloudKit Console > container `iCloud.com.christinezhou.funstreak` > **Production** > Records > Public database >
   record type `SSBox` > look up by record name > Delete. (UNVERIFIED U-P16: lookup by name without a recordName index.)
3. If the photo was attached and breaks the rules, ask the streak owner to Remove that person, or reply to the reporter.
4. Target: within 24 hours. Keep the report email; do not forward the photo.

### 3.4 addendum (P9): what photo records show an outsider

Anyone who knows a streak's photo tag (members only; the tag is derived from the key) sees per photo: the time the
record was written (about the check-in time), its creator ID and its rounded size. Outsiders without the tag can still
list public records by creator, so the count and times of a person's photos are visible. Creator IDs are the same
across streaks, so one person's records can be linked. No content, name, habit or day is readable.

### 14.1 Where photos live: a new `photo` Asset field on `SSBox`, one record per photo

| Option | Verdict | Why |
|---|---|---|
| `photo` Asset on my existing member record | no | That record is re-saved on every sync with `.allKeys`, so the asset would upload again or be dropped; 30 days of photos would not fit one asset; one expired photo could not be deleted alone. |
| New `SSPhoto` record type | no | Needs a second type and two more indexes in Development and Production, for no gain over the row below. |
| **`SSBox` + new `photo` (Asset) field; each photo its own record** | **yes** | One new field, no new index (queries use the `tag` and `___createdBy` indexes that exist). Each photo record is deleted on its own at 30 days. Hub and member queries never see photos, because photos use their own tag (below). |

- Photo tag: `photoTag = HKDF(streakKey, "photo")`, per key generation, like `StreakKey.tag`. A reader finds a
  person's photos with `query(tag: photoTag, creator: that person)`, the same strong index path as member records.
- `box` (small, sealed): `PhotoPayload { streakID, signingKey, day, habitID, createdAt, thumb }`. `thumb` is a 160 px
  JPEG (about 8 KB) so the check-in row shows it without downloading the full photo.
- `photo` (Asset): the full image, sealed with `Box.seal` (ChaChaPoly, AAD = photo tag + record name + kind `photo` +
  generation) and padded to the next 16 KB, so the server sees only noise of a rounded size. The file is written sealed
  to a temp file for `CKAsset(fileURL:)` and removed after the save.
- My member record lists my photo record names by day (`photos: [LocalDay: String]`, last 30 days). A reader accepts a
  photo only if it is listed there AND its `signingKey` matches the roster (same forgery rule as member records).
- Reads are lazy: the row uses `thumb`; the full asset downloads only when someone opens it (`desiredKeys` leaves
  `photo` out of every query). Decrypted photos are cached in Caches (file protection until first unlock, not in
  backups) and deleted with the 30-day expiry.

### 14.2 Shrinking and stripping

- Source: `PhotosPicker` (no library permission needed: the picker runs outside the app and hands over only the chosen
  image) and the camera (`UIImagePickerController`, `.camera`; needs `NSCameraUsageDescription`). Live Photos and videos
  are refused in v1 (still image only).
- Draw the pixels into a new bitmap with orientation applied, long edge 1600 px, then encode with ImageIO with **no
  properties copied**: no EXIF, no GPS, no TIFF/maker data, no depth or Live Photo parts. HEIC when the phone can encode
  it, else JPEG. Lower the quality in steps (0.8 down to 0.4), then the long edge (1280, 1024) until the file is at most
  200 KB. A test decodes the result and checks that `kCGImagePropertyGPSDictionary` and `kCGImagePropertyExifDictionary`
  are absent.

### 14.3 Keys and rotation

- New photos use the current streak key. A removed person never gets the next key, so photos after the removal stay
  closed to them (they could already see the earlier ones).
- Change to P6: a member keeps an old generation key **only for opening photos** until that generation's last photo is
  30 days old, then deletes it. Without this, photos from before a rotation would turn unreadable for everyone at once.

### 14.4 The 30-day delete (honest limit)

- Writer side (the real delete): on every sync my phone deletes my own photo records older than 30 days, and all of them
  when I leave, am removed, the streak ends, or I use "Delete all my shared data" (that last one already covers every
  record I made).
- Owner side: the public database lets only the creator delete a record, so the owner **cannot** delete another
  person's photo. What the owner side does: readers ignore and un-cache any photo older than 30 days, and the hub never
  lists one. A photo whose writer deleted the app stays on the server, sealed, until a developer purge. shortcut: no
  purge job in v1; if orphan photos add up, add a server-to-server job (CloudKit Web Services) that deletes `SSBox`
  records with a `photo` older than 31 days (needs a QUERYABLE index on modification time; UNVERIFIED U-P14).

### 14.5 Schema change the user makes (Development first, then one deploy)

1. CloudKit Console > container > **Development** > Schema > Record Types > `SSBox` > add field `photo`, type **Asset**.
   No index. Nothing else changes.
2. Best done **before** the first `SSBox` deploy (TESTFLIGHT step 9), so Production gets `SSBox` with `tag`, `box`,
   `photo` and both indexes in one deploy. If `SSBox` is already deployed, deploy again later: adding a field is allowed.
3. Asset fields cannot change type later; the field stays even if photos are dropped.

### 14.6 Public database quota (estimate)

Apple no longer publishes the public-database free limits. The last published numbers (WWDC 2015) were: asset storage
10 GB plus 250 MB per active user, database 100 MB plus 10 MB per user, data transfer 2 GB/day plus 50 MB per user.
UNVERIFIED U-P12: read the real ones in CloudKit Console > Usage before a wide release.

| Per person, per shared streak | Size |
|---|---|
| One photo (sealed, padded) | about 208 KB asset + 10 KB box |
| 30 days kept, 1 a day | about 6.5 MB |
| Upload per day | about 0.2 MB |
| Download per day, 8 others all open every full photo | about 1.7 MB (thumbnails only: about 0.1 MB) |

So a person in 3 photo-heavy streaks stores about 20 MB and moves about 5 MB a day at worst: under the old per-user
allowance (250 MB stored, 50 MB a day). Requests: one extra save per photo and one query per member per sync (the same
query count as member records today). Guard rails: 1 photo per person per day per streak (the app refuses a second, the
reader ignores extras), 300 KB hard cap on the sealed asset (readers refuse bigger), 30-day expiry.

### 14.13 Update (December 2026, feed-1.1): photos do not expire

Decision from the user. This **overrides every 30-day statement in section 14** (scope, 14.0 #4 and #7, 14.3, 14.4, 14.6, the
12th review row). What the code does now (`PublicStreakSync.photoRetention`, one constant; `nil` = forever, the default):

- **No expiry delete.** The writer's phone no longer deletes photo records by age. Readers no longer ignore a photo by age.
- **Deletes that remain:** same-day replace; **check-in taken back** (new: `removePhoto`); leave; removal; **owner ends the group**
  (new: the owner's photos and likes record go at once; members already did this when they read the end hub); "Delete all my shared data".
- **Keys:** a member keeps old generation keys for as long as photos stay, i.e. forever, and the hub's key chain lists every closed
  generation (each key is about 60 bytes; rotations are rare).
- **Listing and loading:** a member record lists the newest 400 photo names (`photoListMax`, about 13 months at one a day). A phone loads
  each person's newest 60 days of photos (`photoReadDays`); older photos stay on the server and are not shown anywhere yet.
- **Storage:** see `docs/FEED_COMMENTS_PLAN.md` section 5 for the growth per year and when the free limit runs out.
- **Honest limit, now permanent:** photos of a person who never opens the app again, or who deletes the app, stay on the server. Only a
  developer purge removes them, and the purge cannot use age any more.
- **Privacy:** App Store Connect answers unchanged; policy and in-app text changed (`docs/PRIVACY_LABEL.md`).
- **Production deploy list:** unchanged. No new field, type or index.

### 14.7 Usage strings (en + zh-Hans)

| Key | English | 简体中文 |
|---|---|---|
| `NSCameraUsageDescription` | Take a photo to show your check-in to the people in your shared streak. | 拍一张照片，向共同打卡的伙伴展示你的打卡。 |

`NSPhotoLibraryUsageDescription` is not needed: `PhotosPicker` asks for no library access. The add-only key
`NSPhotoLibraryAddUsageDescription` is not needed either (the app never saves to the library).

### 14.8 Privacy and App Review

- App Privacy label (user decision): add **User Content > Photos or Videos**, purpose **App Functionality**, **not used
  for tracking**. Note for the user: the photos are end-to-end sealed, so by Apple's wording ("data we can access") the
  label could stay "Data Not Collected"; declaring them is the safer answer and is what the user chose. Update
  `docs/PRIVACY_LABEL.md` and the privacy policy page together with the build that ships P9.
- App Review 1.2 (user-generated content): apps that let people share photos must offer a way to report and block. The
  streak is invite-only and the owner can already Remove someone, but plan for: "Hide photos from this person" (on this
  phone) and "Report photo" (sends the developer an email with no photo attached, only the streak's opaque IDs). Needs
  the user's yes (decision P9-D1).
- Children (D5): photos raise the bar for a kids' audience. Keep the app out of the Kids category; recheck before release.

### 14.9 UI

- After Complete on a shared-streak habit (Today card, detail, completion banner): an optional "Add photo" button
  (camera or library). One photo per day; "Change photo" replaces it (deletes the old record) until the day ends.
- Detail > Everyone: a small thumbnail next to the person's check-in for the shown period; tap opens the full photo.
- Check-in row (Today card's member list, where it exists): the same thumbnail. Missing or expired: nothing shown.
- Upload fails (offline, quota): the check-in still counts; the photo waits and retries on the next sync, and the row
  says "Photo not sent yet".

### 14.10 Milestones and tests

| # | Work | Tests |
|---|---|---|
| P9a | `PhotoPrep` (shrink, strip, HEIC/JPEG fallback) | size <= 200 KB; no EXIF/GPS after; orientation kept; huge and tiny inputs |
| P9b | `PhotoPayload`, photo tag, seal/pad asset, `PublicStore` asset save/fetch (fake + CloudKit) | a removed member cannot open a post-removal photo; a forged photo (wrong signing key or not listed) is ignored; 2nd photo same day ignored; 300 KB cap |
| P9c | 30-day expiry (writer delete, reader ignore), old-key keep-for-photos, leave/end/delete-all clean-up | expiry at day 31; photos survive a rotation for members; delete-all leaves none of mine |
| P9d | UI: Add photo (camera + picker), thumbnails, full view, report/hide (if D1 yes), en + zh | UI test with a seeded photo; screenshots light + dark |

### 14.11 Decisions for the user

| # | Question | My default |
|---|---|---|
| P9-D1 | Add "Hide photos from this person" and "Report photo" for App Review 1.2? | yes |
| P9-D2 | Keep the privacy label "Photos" declaration even though photos are end-to-end sealed? | yes (your call already) |
| P9-D3 | Add the `photo` field now, before the first `SSBox` deploy (one deploy)? | yes |

### 14.12 New UNVERIFIED rows

| # | Assumption |
|---|---|
| U-P12 | Current public-database free limits (storage, transfer, requests) cover the 14.6 numbers |
| U-P13 | A `CKAsset` on a public `SSBox` record saves and fetches with `desiredKeys` leaving it out of queries, and its upload counts against public, not personal, storage |
| U-P14 | A server-to-server key can query by modification time and delete other users' public records (only for a later purge job) |
| U-P15 | `PhotosPicker` hands over the image with no library prompt on iOS 17-27, and ImageIO's re-encode drops every metadata block |
| U-P16 | Console Production can fetch and delete a public record by `recordName` (report takedown path) |
| U-P17 | `SensitiveContentAnalysis` availability, entitlement and minimum iOS for a sender-side filter (not in v1) |
| U-P18 | Guideline 1.2 wording, and whether report + hide + blur is accepted for an invite-only group app (only Apple can say) |
| U-P19 | `___createdBy` index exists in Production (not needed by photos after finding 1) |
| U-P20 | Download time of a 200 KB sealed photo on cellular, and 8 in a row, on a real device |

## 16. Code review of P1-P9 (`docs/PUBLIC_DB_CODE_REVIEW.md`) and what changed

| # | Fix |
|---|---|
| 1 | Every box carries its plain length; open refuses more than 2 MB (photo box 32 KB, photo 300 KB) before inflating, then inflates into a buffer of exactly that size. Zlib-bomb test. |
| 2 | Photo names must be `p-` + 32 hex (+`-1`) and the generation 1...current; `PhotoFiles` refuses any other name. |
| 3 | Other people's images: JPEG/HEIC only, size read before decoding (photo <= 4096 px, 12 MP; thumb <= 256 px, 24 KB), bounded ImageIO decode. |
| 4 | Join requests: names-only listing (10 pages), newest record per person, at most 50 boxes fetched by name, request boxes over 8 KB ignored; "Many unknown requests. Reset the invite link." when the cap is hit. `finishLeaving` reads only the owner's and the successor's records; the invite fallback lists names only. Residual: a determined flooder can still delay requests until the owner resets the link (documented). While a listing hits the cap, the owner lists at most once per 10 minutes (rate limit). |
| 5 | A failed record in a query fails the whole query; the second look before a takeover propagates errors; the successor takes over a missing hub only after 24 h over at least two syncs. |
| 6 | Every 6 h the owner checks the successor's records; a higher roster-signed hub means a takeover happened: the old owner follows it and deletes its dead invite and hub. |
| 7 | Every record delete (leave, removal, end, delete-all, request give-up) is queued in the data file and retried on each sync. A streak's keys stay until its record deletes worked (`keyCleanups`); delete-all reports "could not be deleted yet" and keeps keys until the queue is empty. |
| 8 | Before a hub write the owner reads its own newest hub epoch from the server and continues from the higher one. |
| 9 | Copy invite link: this device only, expires after 10 minutes. |
| 10 | Links need a non-empty owner ID; pasted text is cut to 4 KB and each link part to 100 characters before decoding. |
| 11 | A second request while one waits is refused; an old declined/removed/ended copy is cleaned up first; keys are written only after the request saved. |
| 12 | A request ends as "not let in" after 7 days with no invite visible or 30 days in all; its record is deleted. |
| 13 | Requests show "Asked <day>"; someone removed before is marked "Was removed before" and listed last. The owner decides (not skipped). |
| 14 | CKShare making, changing, peeking and accepting are gone from `SharingBackend` and `CloudKitBackend` (only the in-memory fake keeps them, for old-group tests). The M0 CKShare spike is Debug-only now: the TestFlight build no longer compiles it (`M0_SPIKE` removed). |
| 15 | Everything sealed or signed is encoded with a throwing encoder. |
| 16 | Copy details also removes record names, 32-hex tags and UUIDs. |
| 17 | A corrupt cached box or photo is dropped and fetched again. |
| 18 | Picked sources over 30 MB or 40 MP are refused before decoding. |
| 19 | Settings > Hidden people lists them with Unhide; the iCloud copy uses newest-change-wins, so Unhide sticks on every phone. |
| 20 | Other `funstreak://` URLs are ignored; only iCloud share links show "older version". Risk documented: another app could claim the scheme (D2 chose no universal link; prefer it when added). |
| 21 | Wrapped streak keys are bound to their streak. |
| 22 | Hubs carry when older generations closed, so a new owner builds the same key chain. |
| 23 | A key move must be exactly one generation. |
| 24 | Keys are in iCloud Keychain (synchronizable): leaving on one iPhone removes them on the others too. The "missing key" message now says so. Documented, not changed. |

Also found while fixing #14: the app never acted on the public-database silent pushes (only the Debug spike logged them).
`AppDelegate` now turns a push from an `ss-<tag>` subscription into a sync (U-P4 on a device still open).


## Update (build 92): join day and debug report

- The hub's `joinDay` for a new member is the day they asked, or the owner's day when the owner answers after that period ended. Members count from that day (period containing it).
- Settings > "Send debug report": user-initiated e-mail of a scrubbed text (versions, device, iCloud status, per-streak salted short hash, role, state, check results, last 20 scrubbed errors). No names, notes, photos, keys, iCloud IDs or record names. Nothing is sent automatically.
