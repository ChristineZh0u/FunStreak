The following is a read-only code review of the public-database sharing code in FunStreak (commits 9c3a5fd to ce98d71). No code was changed and nothing was built or run.

Paths are relative to `/Users/zhouchrs/workplace/iphoneApp/FunStreak/FunStreak/`. Line numbers are from master at ce98d71.

**Result: 0 blockers, 7 major, 17 minor (24 findings).**

The crypto design is sound. Every item below is a robustness or trust-boundary gap, not a break in the cryptography. The "Checked and fine" section lists what I verified.

---

## Major

**1. Zlib decompression is not size-capped. One approved member can crash every phone in a streak at launch.**
- `PublicDB/StreakCrypto.swift:83-88` and `:111`. `Box.open` checks only the sealed size (900 KB), then `decompress` runs `NSData.decompressed(using: .zlib)` with no output limit.
- A 900 KB deflate stream expands to about 900 MB. Any holder of K can write such a record, and every member's `importOthers` (`PublicStreakSync.swift:465`) opens it on each sync. The result is an out-of-memory crash on every launch until the person is removed. Photo boxes (`Box.open`, 300 KB cap) have the same hole.
- Fix: put the uncompressed length in the header, before the compressed bytes. Reject it if it is over a cap: about 2 MB for member/hub/invite, about 32 KB for a photo box. Then decode with `compression_decode_buffer` into a buffer of exactly that size.
- Add a test with a crafted zlib bomb.

**2. Photo record names from another member are used as file names and are not validated.**
- `PublicStreakSync+Photos.swift:114-132` takes `ref.name` from the other member's sealed `MemberPayload.photos`.
- `PhotoFiles.swift:48,63,68,73` then does `appendingPathComponent(name + ".box")` and `removeItem`.
- A name like `../../Documents/x` writes attacker-controlled bytes to, or deletes, `*.box`/`*.full`/`*.json` files outside the cache folder, inside the app sandbox. It needs only a member's K, and the box must open with it.
- Fix:
  - Accept only `^p-[0-9a-f]{32}(-1)?$` when reading `PhotoRef` (in `refreshPhotos` and when decoding `MemberPayload`).
  - Make `PhotoFiles` reject any name that does not match, as a second line of defence.
  - Check `ref.gen` is within 1...current.
- Add a test with a `../` name.

**3. Another member's image bytes go straight to `UIImage(data:)` with no pixel limit.**
- `PublicDB/AppModel+Photos.swift:47` (thumb) and `:55` (full photo).
- The thumb inside the sealed box is unbounded in size. The full photo is at most 300 KB, but a small PNG or JPEG can declare 30000×30000 pixels, and decoding it crashes the app.
- Fix: before decoding, read `CGImageSourceCopyPropertiesAtIndex` and refuse if width or height is over 4096 or the pixel count is over 12 million. Decode through `CGImageSourceCreateThumbnailAtIndex` with a max pixel size. Also check that the thumb is ≤ 24 KB and ≤ 256 px on the long edge. On the read side, check the image type is JPEG or HEIC.

**4. A link holder can flood the join tag. This hides real join requests and costs the owner bandwidth.**
- `PublicStreakSync.swift:365-368`: `readRequests` runs `store.query(tag: joinTag, creator: nil)`. `PublicStore.swift:292` limits that to 2 pages, which is 200 records. The query downloads `box` for each record (`smallKeys`, `:200`).
- One account can create unlimited records under the join tag. If it creates 200 junk records, no real request is ever seen, because the order is unspecified. If each junk record is 1 MB, every owner sync downloads about 200 MB.
- The same applies to `openInvite`'s fallback scan (`:155`, 10 pages) and to `finishLeaving`'s `creator: nil` query (`Leaving.swift:49`).
- The invite lookup by creator is safe. Only the request lookup, which cannot filter by creator, is exposed.
- Fixes, cheapest first:
  - Query with `desiredKeys: ["tag"]` first, then fetch `box` by name for at most about 50 candidates. Raise the page limit for the tag-only listing to 10.
  - Add a queryable Int64 `sz` field (box length) and query `sz < 8192` for request lookups. The client still re-checks `box.count`.
  - Show "Many unknown requests. Reset the invite link." in the UI when a request listing hits the cap.
  - Cap the displayed `requests` list at 50.
- The residual risk is accepted if documented: the owner can always reset the link.

**5. Takeover fails open on a network error.**
- `PublicStreakSync+Leaving.swift:180`: the "second look" before a takeover is `(try? await store.query(...)) ?? []`. A failed query counts as "hub missing", and the oldest member then takes over ownership.
- The first look has the same weakness. `PublicStore.swift:277` and `:266` drop per-record errors with `try?`, so a partial failure looks like a missing hub (`readHub` `hasOwnerHub`, `PublicStreakSync.swift:~310`).
- Fix:
  - Use `try`, so errors propagate.
  - Have `run` throw when any per-record result fails.
  - Persist `hubMissingSince` and take over only after at least 24 h of continuous "missing" across at least 2 syncs. The current rule is 1 h of grace right after a key move and nothing otherwise.

**6. The old owner never learns that someone took over.**
- `PublicStreakSync.swift:309`: `if pub.isOwner { return }` in `readHub`.
- After a takeover because the owner was quiet for 30 days (`Leaving.swift:173`), the old owner's phone still thinks it is the owner.
- The old invite and link still work. New people ask the old owner, who approves them into a hub nobody reads. The old owner also keeps re-publishing a hub that is ignored.
- Fix: in `readHub`, the owner also looks for a hub in the successor's records with a higher epoch, signed by a roster key. If it finds one, it applies it, pins the new owner and drops owner mode. The old invite record should be deleted at that point.

**7. Clean-up deletes the keys even when the record deletes failed, so records are orphaned for good.**
- `PublicStreakSync+Leaving.swift:75-80` (`cleanUpMine`): `try? await store.delete` for member, request, invite and hub records, then `keys.delete` and the streak is dropped. Photo deletes are queued and retried; record deletes are not.
- `:223-229` (`deleteAllMyData`): `try? leave`, then `try? delete` for each record. Any failure is swallowed, and then every key and every `pub` is wiped. Records that stay on the server can no longer be tied to any key or name. This undermines the 5.1.1(v) "delete my data" promise.
- Fix: queue every record name in a persisted `recordDeletes` list (like `photoDeletes`) before dropping keys or `pub`. Retry the list in `reconcileAll` until it is empty. In `deleteAllMyData`, report failure and keep the keys if any delete failed.

---

## Minor

**8. Owner epoch can go back after a restore.**
- `PublicStreakSync.swift:133` increments only the local epoch (`pub.epoch += 1`), and `pub` is saved after the network write (`:~245` `answer`, `Leaving.swift:137`).
- A phone restored from an older backup writes hubs with epochs that readers already have (`minEpoch: pub.epoch`, `:~300`). Readers then ignore the hub forever.
- Fix: in `writeHub`, first read the owner's current hub epoch from the server and use `max(local, server) + 1`.

**9. The invite link goes to the general pasteboard.**
- `PublicStreakViews.swift:39`: `UIPasteboard.general.string`. The link carries Kj. Other apps and Universal Clipboard can read it.
- Fix: use `setItems(..., options: [.localOnly: true, .expirationDate: now+600])`.

**10. The link parser accepts an empty owner ID and has no input caps.**
- `JoinLink.swift:54-56`: an empty owner ID passes. `openInvite` then falls back to a 1000-record page scan (`PublicStreakSync.swift:155`), which is the flood path in finding 4. Reject empty in production. The test-only case can use a separate initializer.
- `JoinLink.swift:30-43` and `:65-69`: `parse(text:)` has no length cap. `b64urlDecode` loops with `s.count % 4`, which is O(n²) on huge pasted text.
- Fix: cap the pasted text at about 4 KB and each fragment part at about 100 chars before decoding. Also truncate `TextField` and `PasteButton` input.

**11. `requestJoin` overwrites state without checking it.**
- `PublicStreakSync.swift:177-200`: it overwrites the Keychain identity and invite secret for the streak, then removes the local copy. `openInvite` blocks only when `joinState == .joined` (`:~170`).
- A second tap while `.requested` or `.leaving` loses the first request's record name. That record is orphaned and never deleted, and the old identity key is gone.
- Fix: refuse unless there is no copy or the state is declined, removed or ended. If a copy exists, clean it up first. Write the keys only after the request save succeeds, or delete them on failure.

**12. A pending request never times out.**
- `PublicStreakSync.swift:~262` (`checkAnswer`): if the owner ends the streak (`Leaving.swift:93` deletes the invite) or resets the link, a joiner waits forever.
- Fix: after 30 days, or when no invite is found for 7 days, set the state to declined and delete the request record.

**13. Join requests carry only a self-chosen name, and removed people can come back.**
- `PublicStreakSync.swift:365-381`: the signature check `isValid(..., expectedSigner: env.signer)` proves nothing, because it is self-signed.
- The real bindings are `r.signingKey == env.signer` and the sealing to the owner. Any link holder can ask as "Mom".
- `remove` (`Leaving.swift:114`) does not block the same iCloud user. They can ask again with a new key, and the owner sees only a name.
- Fix: show "waiting since" and "asked with a link you shared on <date>". Mark a request whose `userID` was removed with "was removed before". Add a rule to skip repeat requests from a removed `userID`.

**14. Dead CKShare code remains.**
- `Sharing/CloudKitBackend.swift:238-331` (`createShare`, `addParticipant`, `sharingContext`) and `Sharing/SharingBackend.swift:121-131`. They have no callers. Confirmed by grep: only `accountStatus`, `deleteZone`, `ownedZones` and `updates` are used outside `Sharing/` and `Debug/`.
- Fix: delete them so a future caller cannot write a CKShare by accident.

**15. `SharedCodec.encode` returns an empty `Data` when encoding fails.**
- `Sharing/SharedRecords.swift:157`: the failure is silent. In the sealing paths (`writeHub`, `writeInvite`, `publishMine`, photo seal) it would seal and sign an empty payload.
- Fix: add a throwing `encodeStrict` for the sealing paths.

**16. Error scrubbing misses public-database fields.**
- `Sharing/CloudErrorReport.swift:137` (`scrub`) handles `zoneID=`, `ss-` zones and `_<32hex>` user IDs. It does not handle `recordID=<name>`, 32-hex join or streak tags, or recordName text that CKError descriptions can carry. That text goes to Copy details and to the `.public` log at `:53`.
- Fix: add rules for `recordID=\S+` and `\b[0-9a-f]{32}\b`.
- Nothing secret is logged. Only status codes and error kinds are printed.

**17. A corrupt cached full photo is never refetched.**
- `PublicStreakSync+Photos.swift:164-172`: if `Box.open` fails on the cached sealed copy, the code throws `photoGone` and keeps the cache. `thumb` has the same problem (`:157`).
- Fix: on open failure, `photos.uncache` the file and refetch once.

**18. Photo source size is unbounded.**
- `PhotoProofViews.swift:54` (`loadTransferable(type: Data.self)`) and `PhotoPrep.swift:20-25`. The thumbnail path subsamples JPEG and HEIC, but a PNG or TIFF of 100 MP is fully decoded.
- Fix: refuse sources over 30 MB or over 40 megapixels (read the size from the image properties first).
- The metadata strip itself is correct (see "Checked and fine").

**19. "Hide photos from this person" has no undo.**
- `AppModel+Photos.swift:60` and `Models.swift:234`: the list is only appended to. A wrong tap hides a person forever, and the list is not shown anywhere.
- Fix: add a "Hidden people" list under Settings with an Unhide button. Also store the person's name at the time of hiding.

**20. The funstreak:// scheme can be claimed by another app, and any other URL shows "old invite".**
- `AppDelegate.swift:22,27` and `FunStreakApp.swift:77-78`: another app that registers `funstreak://` receives the link and Kj.
- Any non-join URL shows the "old invite" error.
- Fix: no change to the scheme is needed now (D2 chose no universal link). Document the risk and ignore URLs with a non-`join` host silently. Prefer the universal link when it is added.

**21. The wrapped streak key is not bound to the streak.**
- `StreakCrypto.swift:170-178`: `wrap` uses `purpose: "wrap"`. The streak ID is not in the AAD, only the generation inside the plaintext.
- It is safe today, because wraps live only inside signed hub and invite records. It would matter if a wrap were ever stored loose.
- Fix: use `purpose: "wrap|\(streakID)|g\(generation)"`.

**22. A new owner after a takeover has no key history for old photos.**
- `PublicStreakSync+Rotation.swift:60-68` and `PublicStreakSync+Photos.swift:179-189`: `hubClosedAt` is local to the old owner. After a hand-off or takeover, `keyChain` is empty and members lose photos from older generations.
- Fix: carry `hubClosedAt` in the hub payload, or have the new owner build the chain from the hub it read (`absorbKeyChain` already has it).

**23. `moveToNextGeneration` accepts any jump.**
- `PublicStreakSync+Rotation.swift:85`: `n > pub.generation` is the only check. A signed hub with `nextGeneration: 999999` makes a phone look for a key and a tag that never exist.
- Fix: require `n == pub.generation + 1`.

**24. Keychain keys are removed on all devices.**
- `KeyStore.swift:59`: `delete` on synchronizable items removes them from every device on the Apple ID. This is intended, but a phone that leaves a streak kills the keys on a second phone that has local state still saying joined.
- Fix: document it. Or give each device a `device` suffix on non-sync data. At minimum, treat `.noKeys` on the second phone as "left elsewhere" rather than "lost key".

---

## Checked and fine

- **AEAD and keys.**
  - ChaCha20-Poly1305 (`ChaChaPoly`), with a random 96-bit nonce from CryptoKit for each seal. Volume per key (a few thousand records) is far below the birthday bound.
  - K, Kj, and the identity keys are 256-bit.
  - HKDF-SHA256 uses a distinct `info` for each use: `fs-enc-v2|g`, `fs-join-enc-v2`, `fs-sealed-to-key-v2|purpose`. Tags use HMAC with distinct labels.
- **Associated data.**
  - `fs-box-v2|tag|recordName|kind|generation|epoch` binds each box to its place.
  - A box cannot move to another record name, kind, streak (via tag) or generation.
  - Join requests bind the record name in `purpose`.
  - The key chain binds `g` and `to`.
- **Key agreement.**
  - Each message uses an ephemeral X25519 key.
  - The HKDF salt is ephemeral key plus recipient key, so the key is bound to both parties.
- **Signatures.**
  - The Ed25519 message is `fs-signed-v2|tag|gen|epoch|` followed by the exact sealed bytes.
  - The signer is pinned to the owner's key from the link, and the creator ID is checked.
  - Epoch moves up only (`minEpoch`).
- **Comparisons.** Constant-time compare is not needed: the compared values are public keys, tags and digests.
- **Keychain.**
  - `kSecClassGenericPassword`, `kSecAttrSynchronizable = true`, `AfterFirstUnlock`, not `ThisDeviceOnly`. The trade-off (iCloud Keychain and backups, U-P14) is documented in the code.
  - No access group is set, so the default group applies.
  - `set` does update then add, and `get` and `delete` use the same synchronizable base query, so they match.
- **Link parser.**
  - It accepts only `funstreak://join` (or the `https` form with host and `/j`), `v1.` with exactly 4 parts, secret and owner key of exactly 32 bytes, user ID of ≤ 128 bytes and ASCII letters, digits, `_`, `-`.
  - Everything else returns nil and nothing force-unwraps garbage. The secret is never logged.
- **Forwarded link.** A holder can read only the invite: goal name, emoji, schedule, owner name, the declined list as key IDs, and wraps that open only for their owners' keys. They cannot read hub or member records, and they never get K without the owner's Yes.
- **Hub verification.** It uses the pinned owner and creator, `epoch >=` the accepted one, and a roster cap of 29. A member record must match the roster signing key. Hand-off is accepted only when it is in a hub signed by the current owner and names an approved roster member. Takeover needs the deterministic successor, a hub signed with a roster key, and an epoch above the accepted one.
- **Reads from the public database.**
  - Names are cleaned with `Limits.clean`.
  - Days must be plausible, `updatedAt` is capped at now + 24 h, time zones are validated, and results and breaks per member are capped.
  - Reads work with `try?` for single members, so one bad record does not drop the others.
- **Rotation and retry.**
  - The new hub is written first, then the closing hub with the next wraps, then the invite. A retry reuses the key and the hub name.
  - The removed person gets no wrap and cannot read anything written after.
  - All AppModel entry points go through `withSharingGate`, so syncs and user actions do not interleave.
- **Photos.**
  - Re-encode uses ImageIO thumbnail decode, a redraw into an sRGB bitmap and an encode with only the quality key. EXIF, GPS, TIFF, IPTC and maker data are gone (there is a test).
  - Sizes: 200 KB plain, 300 KB sealed, in 16 KB buckets, and the reader checks the 300 KB cap too.
  - Photos are fetched by name only, expire after 30 days by server time, and carry a creator check and a roster key check. The cache holds sealed bytes only.
- **Report email.** It contains the record name, the photo tag (an HMAC, not a key), a hash of the creator ID, the day and the version. It has no key. The photo goes along only if the reporter attaches it, and the screen says so.
- **No CKShare is written.**
  - `PublicDB/*` uses only `publicCloudDatabase`.
  - There is no caller of `createShare`, `addParticipant` or `sharingContext`.
  - `acceptInvite` is a stub that shows the old-invite message.
  - Shared streaks keep no data in personal iCloud storage.
  - The private database is still used only to delete old `ss-*` zones and for the groups migration.
  - `PublicDBProbe` is behind `#if DEBUG`.
- **Logs.** The only logger writes the step, the CKError code name and a non-CK error description with `.public`. For the public-database errors that description holds status codes and error kinds (`KeyStoreError.keychain(OSStatus)`, `PublicSyncError`), never keys or payloads. `SpikeLog` is DEBUG only.

## Test gaps

1. A zlib bomb (finding 1) for member, hub and photo boxes.
2. A photo `ref.name` with `../`, with a wrong length and with a bad `gen` (finding 2).
3. An oversized-pixel PNG and an oversized thumb (finding 3).
4. A flood of 200+ records under the join tag with large boxes. The existing test (`testAFloodUnderTheJoinTagCannotHideTheInvite`) covers the invite lookup only, not `readRequests`.
5. A takeover where the second query throws (finding 5), and a partial result with one failing record.
6. The old owner returning after a takeover (finding 6).
7. `cleanUpMine` and `deleteAllMyData` with `failNext` on a delete: records must be retried (finding 7).
8. A restored owner with a lower epoch (finding 8).
9. A request by a removed user who comes back, and a second `requestJoin` while `.requested`.
10. An all-zero or low-order X25519 ephemeral key in `SealedToKey.open`. I could not confirm that CryptoKit rejects it, so add a test that it throws.
11. A link with an empty owner ID and with a 1 MB pasted text.
12. `moveToNextGeneration` with `n = generation + 5`.
13. The Keychain test needs a real keychain. Check that it is skipped, not failed, on a CI runner without one.
