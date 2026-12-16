# P9 photo plan review (docs/PUBLIC_DB_PLAN.md section 14, commit aecf426)

Read-only review. Nothing was built or run. Sections 0-7 were read for the scheme.
Severity: blocker = cannot ship as written; major = fix in the plan before code; minor = fix while coding.
Check numbers (1)-(9) match the review brief.

## Blockers

**1. [blocker] 14.1 / 14.6 / 1.3: the photo query design breaks the plan's own rules and its request count.**
- "Query `photoTag` + creator" needs a queryable `___createdBy` index. Section 1.3 says to add no extra indexes, and section 2
  lists only `tag`. Whether that system index exists in Production is not known. It is UNVERIFIED.
- Even with the index, it is one query per member per sync: 8 queries per streak, not the "same query count as member
  records" claimed in 14.6. Each query result carries the 8 KB `thumb` inside `box`.
- A streak can hold 8 x 30 = 240 photo records. Query pages are capped (about 100), so the plan's "results <= 9" fetch
  logic needs cursors.
- Fix: make photo record names deterministic: `p-` + HMAC(nameKey, "photo|" + userID + "|" + day).
  - The member record lists `photos: {day: name}`. The reader fetches **by record ID** (`CKFetchRecordsOperation`) only the
    names it has not cached. Photos never change, so there is no query, no creator index and no polling.
  - Check that the fetched record's `creatorUserRecordID` equals that member's creator, as in section 3.3.
  - The name gives "1 per day" for free. "Change photo" is an overwrite of the same record (`.changedKeys`).
  - A squatter (section 3.3) is handled the same way: wrong creator, ignored, and the writer uses `name-1`.
  - Then `photoTag` is only needed so the AAD and the schema are uniform. Keep it, but it is no longer queried.

**2. [blocker] 14.8 / check 5: "Report photo" as written does nothing useful, and nobody can take a photo down.**
- Email with no photo and only opaque IDs: the developer cannot decrypt (no key) and cannot judge. Apple reviewers will
  ask "what happens next".
- The owner cannot delete another person's record (14.4). A hostile or departed member's photo stays on the server.
- Proposed workable chain (no server needed):
  1. Report sheet: reason, and a switch "Attach the photo so the developer can look" (default on, one line says that this
     shares this one photo with the developer; the reporter chooses). Without the attachment the report is still sent, but
     only for removal.
  2. Send with `MFMailComposeViewController` to a published address; fall back to `mailto:` or the share sheet when Mail is
     not set up. The body holds the streak's tag, the photo record name, the creator hash, the day, app version. No key.
  3. The developer opens CloudKit Console > Production > Records, fetches the record by `recordName`, and deletes it
     (the Console owner can edit public data). This is a real takedown with no server. UNVERIFIED (new U-P16): fetch and
     delete by recordName in Production Console without a recordName index.
  4. The app also hides the photo and that person's photos on this phone at once (see 5), and offers the owner's Remove.
  5. State a response target (for example "within 24 hours") in the in-app help and App Review notes.
- Without steps 1-5 the 1.2 answer is weak. With them it is honest and workable.

## Major

**3. [major] 14.8 / check 5: Guideline 1.2 has four parts. The plan covers two.**
- Apple asks for: filtering of objectionable content, a report path with timely response, a way to block abusive users,
  and published contact information. (This is from memory of guideline 1.2. Re-read the live text before submit. UNVERIFIED.)
- Report = point 2 above. Hide-from-person = block. Make "Hide" persistent, keyed by the creator ID (not the display name),
  survive restart and reinstall (store in iCloud KVS or app data), and apply it in every streak.
- Filtering: the server sees only noise, so filter on the devices.
  - Sender: run `SensitiveContentAnalysis` (`SCSensitivityAnalyzer`, iOS 17+, needs the client entitlement and works only
    when the user has the warning on) and block upload if flagged. Otherwise the only filter is the receiver.
  - Receiver: blur every photo until tapped ("Tap to view"), with "Report" on the blur.
  - Both are UNVERIFIED for availability, entitlement approval and deployment target (new U-P17). Say in the review notes
    that groups are invite-only, owner-approved and max 8.
- Contact: put a support email and URL in Settings > About and on the App Store page (the plan has no contact today).
- Add a short "Photo rules" acceptance (no objectionable content, you can be removed and reported) shown once before the
  first photo. Apple often wants terms for UGC.
- Is report+hide enough for a private invite-only group app? It is likely acceptable (reviewers accept small closed groups),
  but there is no guarantee. Mitigation: make steps 1-5 above visible in the App Review notes and demo account. If rejected,
  the fallback is to ship without P9 (the schema field costs nothing).

**4. [major] 14.3 / check 2: key rotation and old photos.**
- Remaining members: they keep old generation keys (14.3), so they read old photos. This works only on the same phone.
  A reinstall, a new phone or a restore loses the old keys, and then every photo from before the rotation is unreadable
  although the 30-day clock has not run out. Section 7's wrap only gives `K2`.
  - Fix: in the rotation wrap, include a **key chain** (`K1` sealed under `K2`, and so on back 30 days). Remaining members
    and new joiners then recover old keys from the hub. A new joiner could then read old photos too: decide that it is
    fine (30 days, same group), or wrap only the last generation.
  - Drop each old key at "newest photo of that generation + 30 days", as the plan says, but do not delete a key
    while any listed photo still needs it.
- Removed member: they hold all old keys, and the old photo records stay public for up to 30 days. They can read every
  photo from before the removal until it expires. This is acceptable for v1 only if the privacy text says so
  (as in section 7 for data). Their post-removal photos are ignored by readers because they are no longer in the roster.
  Fix wording in 14.3: "closed to them" holds only for new photos, not for the 30-day tail.
- Owner "Reset invite link" also rotates keys. Photos written under the old generation must stay listed. The member record
  `photos` map needs a generation per entry (`{day: {name, gen}}`), or readers try all kept generations (slow, avoid).
- The removed person's phone is not obliged to delete its photo records (14.4). Server leftovers are sealed under keys they
  already know. Name it in 3.4.

**5. [major] 14.1 / check 1: Asset or Bytes?**
- At about 200 KB sealed (cap 300 KB) a `Bytes` field fits easily in the 1 MB record limit. A `Bytes` field avoids: the
  temp file, the file URL, CloudKit's own cache copy, a second download step, and the Asset-vs-record quota question.
  Records are fetched whole, but `desiredKeys` can leave the field out of any fetch, so thumbnails stay cheap.
- Costs of Bytes: the full photo comes with the record when you fetch it (no separate lazy step), and big Bytes fields are
  discouraged near the 1 MB cap. Neither matters at 200-300 KB. Asset quota is counted separately from record quota and
  UNVERIFIED (U-P12/U-P13).
- Recommend: **`photo` as Bytes** (or keep Asset only if you want a larger photo later). The type of a field is permanent
  in Production, so decide now (before P9-D3's deploy). Put `thumb` in the same sealed blob or in `box`. If you keep Asset,
  fix items 6 and 7.

**6. [major] 14.1 / check 1: plaintext and temp files (if Asset stays).**
- The sealed file is written to a temp file and "removed after the save". But the save can be retried after an app kill, a
  network error or a rate limit (section 6 keeps changes pending). A temp file in `tmp/` may be purged before the retry.
  Fix: keep the sealed file in Application Support/`PendingPhotos/<recordName>` with `completeUntilFirstUnlock` protection,
  excluded from backup, deleted only after the save succeeded or on cancel. Sweep orphans at launch.
- Plaintext risk is elsewhere: `PhotosPicker` `loadTransferable(type: Data.self)` and the camera's JPEG can land in the
  picker's temp folder. Load into memory, never to a file we own; delete any `FileRepresentation` copy in a `defer`.
  Add a test that the app's tmp, Caches and PendingPhotos folders hold no decodable image after upload.
- Cache: 14.1 says decrypted photos go to Caches. Better: cache the **sealed** bytes on disk and decrypt in memory when the
  view opens. No plaintext at rest. Thumbnails: `NSCache` in memory only.
- Downloaded `CKAsset.fileURL` is CloudKit-managed; read it into memory at once, do not move or keep it.

**7. [major] 14.4 / check 7: expiry uses a local day and the writer's clock.**
- `day` is a `LocalDay` in the writer's time zone. Reader and writer can disagree by one day across time zones
  (UTC-12 to UTC+14), and "expiry at day 31" in P9c would differ per phone.
- A member can set `createdAt` in the payload far in the future so the photo never expires on readers' phones.
- Fix: expiry = **server `creationDate` + 30 x 24 h**, compared to `Date()` on every phone. Reject a payload whose `day` is
  more than 2 days from `creationDate`. If the reader's clock is wrong by more than a day, expiry is wrong only on that
  phone and only for display.
- Writer cleanup runs on sync only. A phone not opened for 40 days leaves photos on the server for 40+ days. Readers ignore
  them (fine). Say so in 14.4.
- Deletes triggered by leave/removal/end must be **queued and persisted** (offline). Delete photo records before the member
  record that lists them, or readers see listed-but-missing names.
- Test: expiry at the same instant for phones set to UTC-12, UTC+0, UTC+14; forged `createdAt`; DST change.

**8. [major] 14.2 / check 4: stripping and Live Photos.**
- Redrawing pixels then encoding with `CGImageDestination` and **no properties dictionary** is the right method. Keep it.
  Add: decode large sources with `CGImageSourceCreateThumbnailAtIndex` (`kCGImageSourceThumbnailMaxPixelSize` 1600,
  `kCGImageSourceCreateThumbnailWithTransform` true). This stops a 48 MP photo from using hundreds of MB of memory, and
  its output carries no source metadata. Do not use `UIImage.jpegData` on a source that still holds metadata only if you
  skip the redraw; the redraw is what removes it.
- Draw in a known color space (sRGB, or Display P3 once, consistently), or colors shift across devices.
- HEIC vs JPEG: HEIC at 200 KB looks better, but only iOS devices read it. That is fine here (iOS only). Keep one rule:
  JPEG for the 160 px thumb, HEIC for the photo, JPEG fallback when `CGImageDestinationCreateWithData` for HEIC returns nil.
  Test both paths.
- Live Photos: `PhotosPicker` with `matching: .images` already returns a still for a Live Photo (plus no motion data once
  redrawn). So "Live Photos are refused" is not needed. Accept them as stills, or use `.not(.livePhotos)` to hide them.
  Videos: use `matching: .images` so they never appear.
- iCloud-only photos: the picker may download the original first. Show progress and a timeout and handle failure.
- Test fixtures must contain real GPS, EXIF, TIFF, MakerApple and orientation 6, in both JPEG and HEIC, and the test must
  check the output has none (not just GPS and Exif: also TIFF, IPTC, MakerApple, and no auxiliary images).

**9. [major] 14.7 / check 6: permissions and localization.**
- Camera string en + zh-Hans is fine. Add: handle `.denied`/`.restricted` with a "Open Settings" action; hide the camera
  button when `UIImagePickerController.isSourceTypeAvailable(.camera)` is false (simulator, iPad without camera).
- Put the zh-Hans string in `InfoPlist.strings` (or the project's String Catalog for Info.plist keys) in the way the app
  already localizes its other strings. Check the app's existing mechanism; I did not open the repo's project settings.
- `PhotosPicker` needs no library permission: correct for iOS 16+ (UNVERIFIED on the device: U-P15 covers it).
- Update `PrivacyInfo.xcprivacy` (collected data type Photos or Videos, linked to user: no, tracking: no) with the
  label change in 14.8. The plan mentions the label and policy but not the manifest.
- Voice over, Dynamic Type and the "Add photo" button need en + zh accessibility labels.

## Minor

**10. [minor] 14.1 / check 3: metadata that photo records leak.** Add to section 3.4:
- A photo record is written once, at check-in time, with the server `creationDate`. An outsider who enumerates tags learns
  **when each member checked in** (to the second), more precisely than member records, which are re-saved on every sync.
- Counts per tag reveal who posts photos and how often. Deletes at day 30 reveal the same again.
- Size: 200 KB sealed padded to 16 KB steps lands nearly all photos in two or three buckets. Good. Keep the 300 KB cap.
- Creator IDs are visible (opaque, per container), so the same person is linkable across their streaks.
- Mitigation if wanted: delay the upload by a random 0-30 min (the check-in still counts at once). Not required for v1.
  The privacy text must say that time and count are visible.

**11. [minor] 14.1: inconsistent names.** Section 3.1 derives the tag by HMAC(tagKey, "fs-tag-v1"); 14.1 says
`HKDF(streakKey, "photo")`. Use one rule: `photoTag = HMAC(tagKey, "fs-photo-tag-v1")`. Also 14.5 says "both indexes";
section 2 has one (`tag`). Say which.

**12. [minor] 14.1: ordering.** Save the photo record first, then the member record that lists it (so no listed-but-missing).
Use a failed-upload state with retry; a photo should not delay the check-in sync (the plan says this in 14.9, keep it).
Reader rule "listed AND signingKey matches roster" is good; add: a listing for a day outside the last 30 is ignored.

**13. [minor] 14.6: quota numbers.** The 6.5 MB per streak estimate is right for one photo a day. Worst case 8 members x 30 days
x 218 KB = 52 MB per streak on the server. That is fine for tens of users but U-P12 must be answered in Console > Usage
before TestFlight with many people. Also count the 8 KB thumb in downloads: thumbs for 240 photos = 2 MB if fetched per
sync (see item 1; fetch by name and cache, do not refetch).

**14. [minor] 14.8: Kids.** Keep as written. Add that the age rating answer for "user-generated content" must change when P9 ships.

**15. [minor] 14.5: deploy order.** P9-D3 is good. Because field types are permanent, close the Asset-vs-Bytes choice (item 5)
and the field name before the deploy. If you pick Bytes, name it `photoData` so a later Asset `photo` stays possible.

## Tests to add (check 8)

- Pending sealed file survives an app kill and is deleted after success; no plaintext image in tmp/Caches/PendingPhotos.
- Wrong key generation, tampered AAD (moved to another day or streak), truncated box: all rejected, no crash.
- Old key chain: a fresh install of a remaining member opens a pre-rotation photo; a removed member cannot open a
  post-removal photo; a removed member's later photo is ignored.
- Squatted photo name, forged creator, duplicate day, 300 KB cap, listed-but-missing, missing-but-unlisted.
- Expiry in three time zones, forged `createdAt`, offline delete queue, delete order (photo before member record).
- Hide persists across restart; report builds the right mail body; no key in the mail.
- Memory test with a 48 MP image; HEIC and JPEG metadata fixtures; Live Photo input.

## UNVERIFIED (add to 14.12)

- U-P16: Console Production can fetch and delete a public record by `recordName` (report takedown path).
- U-P17: `SensitiveContentAnalysis` availability, entitlement and minimum iOS for the sender-side filter.
- U-P18: Guideline 1.2 wording and whether report+hide+blur is accepted for an invite-only group app (only Apple can say).
- U-P19: `___createdBy` index exists in Production (not needed if item 1 is adopted).
- U-P20: download time of a 200 KB sealed photo on cellular, and 8 photos in a row, on a real device.
- Already listed: U-P12 to U-P15.

## Milestone size (check 9)

- P9a (PhotoPrep) is small. P9b is too big: split into P9b1 (`PhotoPayload`, tag, names, seal/open, fake store) and P9b2
  (CloudKit save/fetch by name, pending queue).
- P9c now includes the key chain, which is a **P6 change**. Make P6 carry it, and mark P9c as depending on P6.
- P9d is large: split into P9d1 (Add photo, thumbs, full view, permissions, en + zh) and P9e (report, hide, blur, rules, contact,
  mail fallback, privacy manifest). P9e is the part Apple checks, so give it its own tests and its own review.
- Net: 6 small milestones instead of 4, same total work.

## Counts

15 findings: 2 blocker, 7 major, 6 minor. 5 new UNVERIFIED rows (U-P16 to U-P20).
