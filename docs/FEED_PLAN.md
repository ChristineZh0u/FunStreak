# Plan: Feed tab (group activity, likes, comments) for Fun Streak

Status: plan only, for review. Written against master at 5dc213e. Nothing was built, run or edited in the repo.
Reads: `docs/PUBLIC_DB_PLAN.md` (v2, section 14 photos), `docs/PUBLIC_DB_PLAN_REVIEW.md`, `docs/P9_PHOTO_PLAN_REVIEW.md`,
`reviews/PUBLIC_DB_CODE_REVIEW.md`, and `FunStreak/PublicDB/*`, `FunStreak/SharedStreaks/*`.
Marks: **(UNVERIFIED)** = from memory or untested; must be proven. **(CODE)** = read in the repo today.

## 0. Answer in short

- **Items need no new records.** Check-ins, joins and group milestones are derived from member records and the hub that every
  phone already syncs. Personal milestones and bests need one new optional JSON part inside the existing member box.
- **Likes and comments: one new record per person per streak** ("reactions record"). Same record type `SSBox`, same two
  fields `tag` and `box`. **No new CloudKit field, no new index, no schema deploy.** (The `photoData` field was already added.)
- **Sync cost:** the Feed adds 1 cheap query per streak plus a fetch of only the records that changed. Today-tab sync cost is unchanged.
- **Hard dependency:** code review finding 1 (zlib bomb) is still open at HEAD (**CODE**: `Box.decompress` has no output cap).
  Comments are the first free text that other members write, so this must be fixed before any comment code ships.
- **Ship-risk:** comments are text user-generated content. Plan has report, hide person, owner hide, on-device filter, rules, contact.
  Section 11 asks whether to ship likes first and comments after approval.

## 1. What an item is (derived, no new records)

Everything is computed on each phone from data it already has. The same data gives the same item on every phone.

| Item kind | Source (already synced) | Shown as | Notes |
|---|---|---|---|
| `checkin` | other members' `MemberPayload.results` with status `done`/`passed`; my own results | "Christine checked in: Exercise" + streak length | one per person per day. A day with status `failed`, `none` or a break/save makes **no item** (no shaming) |
| `joined` | hub roster `joinDay`, `stint` | "Sam joined Walk" | not shown for me |
| `togetherMilestone` | hub `periods` (owner ledger), folded with `SharedStreakRules.fold` | "Walk reached 30 days together" | 7, 30, 100, then each multiple of 100. Weekly goals count periods ("7 weeks") |
| `togetherBest` | same ledger | "New best together: 12 days" | only when the run is at least 5 periods (constant, tunable) and beats every earlier run |
| `milestone` (personal) | **new** optional `feed` part in my member box (below) | "Christine reached 30 days of Exercise" | same numbers: 7, 30, 100, multiples of 100 |
| `personalBest` | same `feed` part | "Christine has a new best: 21 days" | at least 5 and above the previous best |

**Why a new `feed` part for personal milestones.** A member box carries only the last 60 days of results (**CODE**:
`resultsPublished = 60`). A 100-day streak cannot be counted from that, and a phone that joined or was reinstalled yesterday has no
older results. The writer's own phone has the full history, so it writes the facts down.

```
MemberPayload.feed: FeedMarks?          // inside the sealed box; optional; old readers ignore it
FeedMarks { cur: Int, best: Int, marks: [FeedMark] }      // marks: last 30 days, at most 20
FeedMark  { kind: "m" | "b", n: Int, day: LocalDay }
```

- Readers accept a mark only if: `kind` is known, `day` is within the last 30 days and not in the future (+1), `n` is in {7, 30, k*100}
  for `m` or 5...3650 for `b`, and the record's creator and `signingKey` match the roster (the existing check in `importOthers`).
- A writer can lie about their own milestone. That harms nobody; it is the same trust as their own results. (**shortcut**: no proof;
  upgrade only if the Feed ever ranks people.)
- The check-in number ("12 days") is read from the person's synced results. If the run reaches back to the first synced day,
  show "60+" (or the writer's `cur` for the newest check-in). No guess, no blank.
- Which function counts a person's streak for the shared habit: the detail screen already shows "Best / current" per person
  (`SharedStreakDetailView`, `model.best(habit:)`). Reuse that. **(UNVERIFIED which call; one hour to confirm.)**

### 1.1 Stable item IDs

```
itemKey = base64url( SHA256( streakID | kind | userID | stint | day | n ).prefix(12) )     // 16 chars
```

- `userID` is the server creator ID (`__defaultOwner__` is already mapped to the real ID by the store, **CODE**/review finding 7).
- `day` is the writer's `LocalDay` carried in the data, never recomputed from a time zone. So two phones in different time zones agree.
- `n` is 0 for check-ins and joins. `stint` separates a person who left and rejoined.
- Not in the ID: key generation, record names, times. So IDs survive key rotation and reinstall.
- A phone with two devices on one Apple ID derives the same IDs for the same person.
- Test: two fake phones with different time zones and different history length derive identical IDs for the same item.

### 1.2 Window, order, caps

- Window: the last 30 days (by item `day`), all my joined, non-ended streaks. Ended streaks: items stay read-only until 30 days after `endedDay`.
- Order: newest day first. Within a day: milestones and bests, then joins, then check-ins that have a photo, then other check-ins; ties by `itemKey`.
  (Check-in minutes are not sent, by decision D9: `updatedAt` is coarsened, **CODE**/PRIVACY_LABEL.) Day headers: Today, Yesterday, date.
- Worst case about 9 people x 30 days x 1 item + a few = about 300 items per streak, 8 streaks. List is lazy (`LazyVStack`), the model builds
  at most 200 newest items per filter.
- Photos: a check-in item shows the existing 160 px thumb (`PublicStreakSync.thumb`) **blurred until tapped**, the existing rule.
  Matching: `SharedPhoto` with the same `userID` and `day`.

## 2. Likes and comments: storage

### 2.1 Options

| Option | Cost per Feed refresh | Writes per like | Verdict |
|---|---|---|---|
| A. Put likes and comments inside the existing member box | 0 extra (box already fetched), but the box grows and every Today sync downloads it | member box re-sent on every like | no: bloats the record read by every sync; one flaky field can break check-in sync |
| B. One record per comment or per like | one fetch per record; names must be listed somewhere | many saves | no: record count grows, deletes get hard, rate limits |
| **C. One reactions record per person per streak, found by tag** | 1 tag query (metadata only) + fetch of changed records | 1 save (plus 1 read of my own record when merging) | **yes** |

### 2.2 Option C in detail

```
SSBox {
  tag : reactTag   = HMAC(tagKey of the current key, "fs-react-tag-v1|g<gen>")   // String, same field as always
  box : sealed(ReactionsPayload), envelope kind "react"                             // Bytes, same field as always
}
recordName: random UUID, kept in the phone's data file (like my member record). After a reinstall: query tag + creator == me (index exists).
```

- **No schema change.** `tag` and `box` already exist and are indexed. The reactions tag is just another tag value. Production gets nothing new.
  Records are found by the existing `tag` and `___createdBy` indexes (**UNVERIFIED U-P19**: `___createdBy` index in Production; the plan v2 already needs it).
- **Why not by name from the member box** (what photos do): a name list in the member box means every first like also re-sends the member
  record, and a rotation must update it too. A tag query avoids that. The cost is one query; the reactions tag is known only to key holders.
- **Sealing:** same `Box.seal` with AAD `fs-box-v2|reactTag|recordName|react|generation|0`, bucket 4 KB (hides the number of comments),
  hard cap **32 KB sealed** (readers refuse bigger).
- **Payload (inside the box):**

```
ReactionsPayload {
  streakID: String, signingKey: Data,          // must match the roster, like member records
  likes:    [ItemKey: Like]                    // Like { on: Bool, at: Date, itemDay: LocalDay }
  comments: [CommentID: Comment]               // Comment { itemKey, text?, at: Date, itemDay, deleted: Bool }
}
CommentID = UUID string, made by the writer. text is nil when deleted (tombstone).
```

- **Likes:** one entry per person per item, so "one heart per person per item" holds by construction (a map, not a list).
  Unlike = `on: false` with a newer `at`.
- **Comments:** text up to **200 characters** (Swift `Character`s, not bytes; en and zh count the same), no newlines, trimmed, control characters
  removed with the existing `Limits.clean`. Per person per streak: at most **40 live comments**, at most **5 per item**, at most 20 sent per day, one per 5 seconds.
  The writer enforces it in the UI; readers enforce it again (take the newest, drop the rest).
- **Delete my own comment:** set `deleted: true`, clear `text`. Gone for everyone on their next fetch. Tombstones and old likes are dropped after 35 days.
- **Expiry:** an entry whose `itemDay` is older than 30 days is dropped by the writer on the next save and ignored by readers.
  Server-side the record stays as long as the person is a member; it is one record, not growing past 32 KB.
- **Item must exist:** a reader shows a like or comment only for an item it can derive (`itemKey` known). Unknown keys wait in the cache
  (the author's result may not have synced yet) and are dropped at 30 days. This stops a member from spamming a comment onto an item that does not exist.

### 2.3 Conflicts (the writer is the only writer)

- Only the creator can change a record (public DB role, **CODE**/plan). So two people never conflict.
- **Same person, two phones (same Apple ID):** both write the same record. Before every save: fetch my own record by name (consistent read),
  merge with my local state **per key by the newer `at`** (last-writer-wins map; tombstones win ties), then save. A race inside one second
  can still lose one entry. (**shortcut**: no `ifServerRecordUnchanged` retry; upgrade if the device pass shows lost likes.)
  `PublicStore.save` is an upsert today, so this needs a small `saveIfUnchanged` or a re-read after save. (**UNVERIFIED** which is cheaper; decide in F3.)
- **One phone, many taps:** all writes go through the existing `withSharingGate`; likes debounce 2 s and batch into one save.
- **Offline:** my state is the local source of truth; the save stays pending and retries on the next sync (same pattern as `PendingPhoto`/`photoDeletes`).
- **Clock:** `at` is the writer's clock. Readers clamp `at` to at most server `modifiedAt + 1 day` and use `at` only to sort comments and break ties.
  A wrong clock can only reorder that person's own entries.
- **Eventual consistency (review finding 6):** my own like shows at once from local state. Other people's records come from a tag query that may lag
  by seconds; the fetch by name is consistent. A missing record never means "deleted".

### 2.4 Key rotation

- Reactions are sealed under the current generation. On rotation each remaining member rewrites **their own** record under the new key and new tag
  (new record name; the old one is queued for delete, see 2.6). The writer has all of its own state locally, so nothing is lost.
- Other people's old comments: the reader's local cache keeps the last decoded copy (plain text in the data file, like names and results, file-protected)
  until the author's new record appears, or for at most **7 days**. So a rotation does not blank the Feed.
- Old generation reaction records stay on the server for members who have not moved; a remaining member may read an old one with a kept old key
  (the P9 key chain already holds keys for 30 days). **Decision: do not read old generations**; the cache bridges the gap and the author's phone migrates on its next sync.
  Simpler and the same visible result. (A member who never reopens the app loses visible comments after 7 days; acceptable.)
- Removed person: sees the old comments they could already read (30-day tail, same honest wording as photos). They cannot read anything written after the rotation.

### 2.5 Removed or departed members' old comments

- When the roster says `removed` or `left`: their items stop (no new check-ins anyway), and **their comments and likes are hidden at once on every phone**
  and dropped from the cache. Reason: a removed person is often removed *because* of what they wrote. Likes by them are dropped (counts shrink).
- Their records stay on the server until the developer purge (nobody else can delete them; same limit as every record, see plan V2.4).
  They are sealed under a key that is no longer current.
- A person who left and the owner's `ended` streak: items and comments stay readable on phones that still have the streak, read-only, until 30 days after the end.

### 2.6 Delete and leave

- Leave, removal, end, "Delete all my shared data": my reactions record is deleted with the existing delete queue. **Use the persisted `recordDeletes` list
  that review finding 7 asks for**; that finding is still open (**CODE**: `cleanUpMine` uses `try?`). The reactions record is a new reason to fix it first.
- "Delete all my shared data" already finds every record I created through the creator query (`queryMine`), so reactions are covered without new code.

### 2.7 Owner hiding a comment

The owner cannot change or delete another person's record. So hiding is a **signed decision in the hub**:

```
HubPayload.hidden: [HiddenEntry]?     // optional; HiddenEntry { commentID: String, authorUserID: UserID, day: LocalDay }; at most 100, dropped after 30 days
```

- Readers hide those comments for everyone ("Hidden by the owner"). Only a hub signed by the pinned owner counts (the existing hub rule).
- Costs one hub write (epoch + 1). Rare, so fine. Un-hide removes the entry.
- The owner can also hide a **person's** comments by Remove (which rotates keys). That stays the strong tool; hide-one-comment is the light tool.
- The comment's author keeps seeing their own comment as normal until they open it ("Hidden by the owner" shown to them too, so there is no secret shadow-banning).

## 3. Sync cost and quota

### 3.1 Per Feed refresh (one shared streak, N other members, N up to 8)

| Step | Requests | Notes |
|---|---|---|
| Existing `reconcile`: hub query + N member queries + photo fetch by name | 1 + N + at most 1 | unchanged; this is also what feeds the items |
| **New:** one query `tag == reactTag` (no creator), at most 2 pages, **metadata only** | 1 | `desiredKeys` = `["tag"]`; the server still returns creator and modification date. Use only creators on the roster. **(UNVERIFIED:** `desiredKeys: ["tag"]` returns `modificationDate`; the code's `smallKeys` is `["tag","box"]` today, so a `metaOnly` flag is a small `PublicStore.query` change) |
| **New:** fetch by name of the records whose `modifiedAt` is newer than my cache | 0 to 1 (batch of at most 9 names) | `store.fetch(recordNames:withPhoto:false)` already exists and is a consistent read |
| My own like or comment | 1 save (+1 fetch of my own record to merge) | debounced 2 s |

So the steady state of an idle Feed is **1 extra query of a few hundred bytes per streak**. Data comes down only when someone reacted.

### 3.2 When it runs

- Today tab: no change, no reactions fetch.
- Feed tab: refresh on first open per app launch and on pull to refresh; automatic refresh when the tab appears again after 60 s. Pull to refresh
  is limited to one run per 20 s. Whole-app limit: 5 streaks x (1 + 8 + 1 + 1) = about 55 requests per full pull. (**UNVERIFIED**: public DB request limits; the plan says
  "read the Console dashboard, do not invent numbers". `requestRateLimited` already backs off with `retryAfterSeconds`.)
- No new subscription in v1 (see 6). Subscriptions per user stay at one per streak (**UNVERIFIED U-P13**: the limit).

### 3.3 Size and quota

| Item | Typical | Worst (cap) |
|---|---|---|
| One reactions record | 1 to 4 KB (a few likes, a few comments) | 32 KB sealed (40 comments x 200 zh characters is about 24 KB before zlib) |
| Per streak on the server (9 people) | about 30 KB | 9 x 32 KB = 288 KB |
| Photos for comparison (already planned) | | about 60 MB per busy streak |
| Download per day, 5 streaks, 8 members each, 20 refreshes, **nobody reacts** | about 0.2 MB | the metadata query only |
| Download per day, same, **every record changed every time** (worst) | | 5 x 8 x 32 KB x 20 = about 25 MB |

The worst case is far above anything real and still inside the old published per-user allowance (50 MB a day, **UNVERIFIED U-P12**: current limits
are not published; read Console > Usage before a wide TestFlight). Storage is negligible next to photos.

## 4. UGC, App Review guideline 1.2, and what Report sends

Guideline 1.2 as I remember it asks for four things: filter objectionable material, report content with a timely response, block abusive users, and
published contact information. **(UNVERIFIED: re-read the live guideline before submitting; same as U-P18.)** Comments make this a text UGC
feature, on top of photos that already ship with report and hide.

| 1.2 part | What the plan does |
|---|---|
| Filter | (1) Groups are invite-only, owner-approved, at most 9 people. (2) **On-device text filter on send:** a small bundled list of slurs and abuse words in English and Chinese; a match refuses the send with "This can't be posted." (3) The same list on display: a matching comment shows as "Hidden comment, tap to view" with Report. (4) Photos: blurred until tapped (exists). Honest limit: a word list is weak; say so in the review notes. |
| Report | Long-press or menu on a comment: **Report comment**. Sheet: reason, and a switch **"Include the comment text so the developer can check"** (default on, one line says what is shared; the reporter chooses). Sent with Mail, or the share sheet when Mail is not set up, to the support address already in the app (`AppModel.supportEmail`). Reuses `ReportPhotoSheet` and `MailComposer`; generalise to `ReportSheet(kind:)`. |
| What Report sends | Streak reaction tag (an HMAC, not a key), **reactions record name**, comment ID, author hash (hash of creator ID), item day, reason, app version, and the text only if the switch is on. **Never a key.** Same fields and wording style as the photo report (`P9_PHOTO_PLAN_REVIEW` finding 2). |
| Takedown | Developer opens CloudKit Console > Production > `SSBox` and deletes the **reactions record by name** (**UNVERIFIED U-P16**: lookup by record name without a recordName index). That removes **all** of that person's likes and comments in that streak, not one comment. Honest limit: the author's app can write it again. The strong step is that the streak owner Removes the person (key rotation). Target: answered within 24 hours, stated in help text and review notes. |
| Block | **Hide person** (not only photos): hides their comments, their likes and their photos on this phone, in every streak, kept in iCloud key-value storage. It reuses `hiddenPhotoCreators` (**CODE**: `HiddenPhotosSync`). The list is widened and renamed in the UI ("Hidden people"). Needs the unhide screen that review finding 19 asked for; **CODE: no unhide exists today**, so build it here. |
| Reporter feedback | Reporting hides that one comment at once on the reporter's phone and offers "Hide <name>" in the same sheet. |
| Owner tool | Hide one comment (2.7) or Remove the person. |
| Contact | Support email and URL in Settings > About (exists), repeated in the report sheet, the privacy policy and the App Store page. |
| Rules | One screen before the first comment or photo: "Be kind. No harmful, hateful or sexual content. You can be reported, hidden or removed." Stored as accepted once (`feedRulesAccepted`). Shown in en and zh-Hans. |
| Age rating | The user-generated-content answer changes (already noted for P9 in SUBMIT_STEPS); keep the app out of the Kids category. |
| Fallback | If App Review rejects comments: ship without them. Likes are not text and are not a 1.2 risk. The storage design keeps `comments` optional, so removing the UI needs no migration. |

Also: a one-line note in the App Review notes that the demo account has a seeded group with a Feed.

## 5. Privacy label and policy changes

- **App Store Connect:** add **User Content > Other User Content** (comments), purpose **App Functionality**, **not linked to the user**, **no tracking**.
  Photos or Videos is already declared (P9-D2). Likes are not a separate type. Keep "Data Not Collected" arguments honest: the content is sealed so
  we cannot read it, but the declaration matches the photo decision (the user chose to declare). **(UNVERIFIED whether App Review treats the creator ID as User ID; the existing note stands.)**
- **`PrivacyInfo.xcprivacy`:** add `NSPrivacyCollectedDataTypeOtherUserContent`, not linked, no tracking, App Functionality.
- **`docs/PRIVACY_LABEL.md`:** a new "Update for the Feed" table with the same columns as the P9 table.
- **Privacy policy page:** comments and likes are optional; only the streak's members can read them; they are sealed on the phone; the server and the developer
  see only time, size, count and the opaque creator ID; a removed person can still read what was written before the removal until it expires; reports
  reach the developer only when the user sends them, with the text only if they choose.
- **`PUBLIC_DB_PLAN.md` section 3.4 addendum:** a reactions record's modification time shows when someone last liked or commented; its size shows
  roughly how much (4 KB buckets blur it); the count of reactions records per tag shows how many people ever reacted. No content.
- **`docs/PRIVACY_LABEL.md` D9 line stays true:** the Feed adds no exact check-in minute (items use the day).

## 6. UI, states, notifications, accessibility

### 6.1 Navigation

- Tabs: **Today | Feed | Settings**, tags 0, 1, 2. (**CODE**: `FunStreakApp.swift` has tags 0 and 2; `.onAppear { if tab != 0 && tab != 2 { tab = 0 } }` must allow 1.)
  Icon `bubble.left.and.bubble.right` or `flame.circle`; label "Feed" / "动态". The tab shows even with no shared streak.
- Feed screen: campfire page background (`Theme.page`), cards in the same style as Today cards (`CampfireStyle`).
- Filter pills across the top: **All** + one pill per shared streak (emoji + name). Default All. Remembered per launch only.
- Pull to refresh (`.refreshable`). A line "Updated just now / 3 min ago".
- A small dot on the Feed tab when there are items newer than `feedSeenAt` (local only; set when the tab is open for 2 s).

### 6.2 Item card

```
[avatar initial in a circle]  Christine · Exercise 🔥        Today
Checked in. 12 days in a row.
[ photo thumb, blurred until tapped ]          (only if there is a photo)
♡ 3   💬 2                                       <- like button + comment count
```

- Milestone and best items use the warm accent (`Theme.warn`) and bigger type, like "New best together" in `SharedStreakDetailView`.
- My own items say "You". No delete on items (they are derived).
- Tap a card or the comment count: **item sheet** with the full item, photo (existing full-photo view with Report and Hide), list of people who liked
  ("Sam, Lee"), comments (oldest first), composer.

### 6.3 Comment composer and comment row

- Text field with a live counter "142/200"; Send disabled when empty, over 200, or rate-limited; the filter message inline.
- Row: name, text, relative time. Long-press / swipe: **Delete** (mine), **Report**, **Hide <name>**, and for the owner **Hide for everyone**.
- En and zh-Hans strings in `Localizable.xcstrings` through `tr()`; Chinese names and text wrap; no fixed widths.

### 6.4 States

| State | What shows |
|---|---|
| No shared streak | Empty state: flame picture, "Your group's activity shows up here. Share a streak to start." + button "Share a streak" |
| Shared streak, no items in 30 days | "Nothing yet. Check in to be the first." |
| Loading first time | skeleton rows (no spinner wall) |
| Offline / error | the cached feed stays; a banner "Could not refresh. Pull to try again." with Copy details (existing `CloudErrorReport`) |
| Not signed in to iCloud | read-only cached feed; like and comment buttons disabled with "Sign in to iCloud in Settings to react" |
| Like or comment pending | small clock icon on that item; "Not sent yet" in the sheet |
| Streak unsupported / needs update | items from that streak hidden, one line "Update the app to see Walk" |
| Removed / left / ended | items read-only, no like or comment buttons |
| Hidden person | their items show "Hidden. Tap to unhide" only in the Hidden people list, not in the feed |

### 6.5 Notifications

**None in v1.** No push and no local notification. Reasons: public-DB silent pushes are throttled and dropped after a force-quit
(plan finding 12), the reactions tag would need a second subscription per streak (**UNVERIFIED U-P13**), and a text alert about a comment is a new
abuse path. Only the in-app dot on the Feed tab. A later version can add a local notification when a refresh finds a like or comment on my item
(needs a permission prompt and a cheap path; not planned).

### 6.6 Accessibility

- Every card is one accessibility element with a full sentence: "Christine checked in for Exercise, 12 days in a row, today. 3 likes, you liked it. 2 comments."
  Actions: Like or Unlike, Open comments, Report, Hide person (via `accessibilityAction`, so VoiceOver needs no long-press).
- Heart button: label "Like" / "Unlike", value "3 likes". Toggle trait. Haptic `.sensoryFeedback(.selection)`.
- Dynamic Type up to AX5: the card stacks; the photo stays a fixed ratio; no truncation of names (line limit off for the title).
- Reduce Motion: no flame animation on milestones (use the static flame). Contrast uses `Theme` colours already checked for light and dark.
- Photos: label "Photo from Christine, tap to view" (exists: "Photo of …"). Blurred photos are not read as an image.
- Accessibility identifiers for UI tests: `feed-list`, `feed-item-<key>`, `feed-like`, `feed-comment-field`, `feed-send`, `feed-empty`.

## 7. Code map (small, reuse first)

| New | Reuses |
|---|---|
| `Feed/FeedItem.swift` (pure: kinds, `itemKey`, derive from `[SharedStreak]` + local results) | `SharedStreakRules.fold`, `SharedStreak.members`, `LocalDay`, `SharedPhoto` |
| `Feed/FeedMarks.swift` (build `feed` for my member box; validate marks) | `MemberPayload` (add optional `feed`), `publishMine`, `importOthers` |
| `PublicDB/PublicStreakSync+Reactions.swift` (state, merge, seal, save, query meta, fetch changed, cache) | `Box`, `BoxContext`, `PublicStore.fetch`/`save`, `withSharingGate`, the pending/delete queue pattern from `+Photos` |
| `StreakKey.reactTag` (HMAC like `photoTag`) | `StreakCrypto` |
| `PublicStore.query(tag:creator:metaOnly:)` | `InMemoryPublicStore`, `CloudKitPublicStore` |
| `Feed/FeedView.swift`, `FeedItemSheet.swift`, `CommentComposer.swift`, `HiddenPeopleView.swift` | `Theme`, `CampfireStyle`, `PhotoProofViews` (thumb, full view), `ReportPhotoSheet` -> `ReportSheet` |
| `Feed/CommentFilter.swift` (bundled word lists en + zh-Hans) | `Limits.clean` |
| `HubPayload.hidden` | `writeHub`, `apply` |

Local data additions (all optional, lenient decode like `PublicShare`): `SharedStreak.reactions` (decoded cache per person), `PublicShare.myReact` (my LWW state,
record name, pending flag), `AppData.feedSeenAt`, `AppData.feedRulesAccepted`. No change to `PublicStreakModel` required fields.

## 8. Milestones (each with tests; estimates are working days)

| # | What | Tests | Est. |
|---|---|---|---|
| F0 | **Prerequisites from the code review:** finding 1 (zlib output cap, header with length; Box cap for reactions 32 KB), finding 7 (persisted `recordDeletes`), finding 10 (empty owner id, input caps) if still open, finding 16 (scrub `recordID=` and 32-hex tags), unhide list (finding 19) | zlib bomb for member, hub, reactions; delete retry; scrub; unhide round trip | 1.0 |
| F1 | `FeedItem` derivation + `itemKey` + `FeedMarks` write and read | IDs equal on two phones and two time zones; 7, 30, 99->100, 100, 200, 150 (no item); best needs 5 and a higher run; break and save days make no item; window of 30 days; leave and rejoin stint; mark validation (bad kind, future day, bad n); old member box without `feed` still loads | 1.5 |
| F2 | Feed tab, read only: filters, cards, photo thumbs, empty and offline states, pull to refresh, tab dot, en + zh | model tests for order and caps; UI test with a seeded two-person streak: empty state, list, filter, thumb blurred; screenshots light and dark | 1.5 |
| F3 | Reactions storage: `reactTag`, `ReactionsPayload`, LWW merge, seal and open, `metaOnly` query, fetch changed, cache, pending, rotation migration, removal | merge of two devices; unlike beats like only when newer; caps (40, 5, 20 a day, 32 KB); forged (wrong signing key, wrong creator, other streak ID) ignored; item unknown waits then expires; tombstone; rotation keeps cache 7 days then drops; removed person's reactions hidden; flood under the reactions tag stays bounded (2 pages); `failNext` on save keeps pending | 2.0 |
| F4 | Like and comment UI: heart, item sheet, composer, counter, delete own, pending marker | UI test: like then unlike, comment, delete, 200-character limit, zh text; VoiceOver labels exist | 1.5 |
| F5 | UGC: report comment (reuses mail flow), hide person widened, owner hide in hub, word filter, rules screen, contact link, privacy manifest and docs | report body has no key and text only if switched; hide persists across restart and reinstall (KVS fake); owner hide accepted only from a signed hub; filter blocks en and zh samples and does not block normal text; rules shown once | 1.5 |
| F6 | Leave, remove, end, delete-all clean-up of the reactions record; expiry sweep | delete-all leaves none of mine; late delete retried; expiry at day 31 in three time zones | 1.0 |
| F7 | Polish and device pass: DEVICE_TEST rows, accessibility audit, zh screenshots, a review by a separate agent after F3 and after F5 | device steps below | 1.0 + user |

About **10 to 11 working days**. A cut that lowers risk: F0 + F1 + F2 + a likes-only F3 + F4 (no comments) is about 6 to 7 days, and comments follow as F3b/F5.
Per the working rule: build once per commit, run only the touched test suites, and run the full suite at the end of a batch. Heavy builds take turns on the shared lock.

### 8.1 Device test rows to add (2 real iPhones)

1. Phone A checks in with a photo; phone B's Feed shows the item and a blurred thumb within one refresh.
2. B likes it; A sees 1 like. B unlikes; A sees 0.
3. A and B comment, en and zh; delete own; each side sees it vanish.
4. Airplane mode like and comment, then reconnect: delivered once, no duplicate.
5. Owner hides B's comment: both phones show "Hidden by the owner".
6. Report a comment: mail body check, no key.
7. Owner removes B: B's old comments vanish on A at once; A's new comments are not readable by B.
8. Reinstall A (keys restored through iCloud Keychain): Feed and own likes come back.

## 9. Risks

| Risk | Level | Mitigation |
|---|---|---|
| App Review rejects text UGC (1.2) | medium | section 4 package; fallback ship likes only |
| Zlib bomb and other open code-review items hit the first text a member can write | high until F0 | F0 is first and blocks F3 |
| Word filter misses abuse or blocks a harmless word | medium | small conservative list; display-side hide with tap to view; report path; no claim of full filtering |
| A takedown only removes the record, the author can rewrite it | medium | owner Remove (key rotation); say it in help text |
| Lost like when one person uses two phones in the same second | low | LWW merge; shortcut noted; device test row |
| Metadata: reactions record time and size show activity | low | 4 KB buckets; policy text; no delay in v1 (same decision as photos) |
| Feed items from marks can be forged by the writer | low | harmless, own claim only |
| 100-day streak numbers absent for members who joined late and old builds | low | show "60+"; marks fill it in for new builds |
| Request limits on the public DB are unknown | medium | tag query metadata only, 20 s and 60 s throttles, existing backoff |
| Large feed on a slow phone | low | lazy list, 200 item cap per filter |

## 10. UNVERIFIED (to prove, with a cheap probe where possible)

| id | Assumption | How |
|---|---|---|
| U-F1 | `CKQuery` with `desiredKeys: ["tag"]` returns `modificationDate` and creator, so a metadata-only query works | one probe line in the Debug "Public DB probe" |
| U-F2 | A query on `tag` without a creator returns every member's reactions record within the 2-page cap (9 records) and lags only seconds | probe: save 3 records from 2 accounts, query 10 times |
| U-F3 | `___createdBy` index is in Production (also U-P12/U-P19 in plan v2) | Console check before the first deploy |
| U-F4 | Public DB request limits for about 55 requests per full pull | read the Console dashboard; do not invent numbers |
| U-F5 | Guideline 1.2 wording today; whether report + hide + filter + blur + rules is enough for an invite-only app | re-read before submit; only Apple can say (U-P18) |
| U-F6 | Console Production can delete a public record by `recordName` (takedown path) | U-P16 |
| U-F7 | Which existing call gives a person's current and best streak for a shared habit | read `SharedStreakDetailView` and `AppModel+SharedStreaks` (1 hour) |
| U-F8 | A weekly or times-per-period streak reads sensibly as "7 weeks" in items and the "5 periods" best threshold | check with a seeded weekly streak in F1 |
| U-F9 | `NSUbiquitousKeyValueStore` quota (1 MB) is far from the hidden-people list size | already assumed in `HiddenPhotosSync`; the cap is 500 entries |
| U-F10 | A cheap `saveIfUnchanged` on `PublicStore` is possible (CloudKit `.ifServerRecordUnchanged`) | decide in F3; else keep the shortcut |
| U-F11 | The review notes explain the Feed well enough for the reviewer to find it with a demo account | review-notes draft in F5 |

## 11. Questions only you can answer

1. **Which release gets the Feed?** (a) Put the Feed in the first App Store submission of Fun Streak, or (b) submit 1.0 without it and ship the Feed in 1.1.
   My recommendation is (b): the key result is "Fun Streak approved", the Feed adds about 10 days and a new text-UGC review risk, and 1.0 already carries photos.
2. **Comments in the first Feed release, or likes first?** Likes are not text and carry no 1.2 risk; comments do. Recommendation: ship the Feed with likes, add comments in the
   same or next release once 1.2 holds (the design supports both, so this is only an order). If the Feed goes into 1.1 anyway, comments can ship with it.
3. **Hide person: one switch for photos, comments and likes** (my default), or keep photos and comments separate? One switch is simpler and safer for review; separate gives
   more control. This widens the meaning of the current "Hide photos from this person" list.

Everything else uses the defaults in your brief (30 days, one heart per person per item, 200 characters, no notifications in v1, campfire theme).

## 12. Not in this plan

No code, no schema deploy, no new indexes, no push, no Mail address change. Personal (non-shared) habits get no Feed. No reactions to photos separate from
their check-in item. No editing a comment after sending (delete and write again). No mentions, no replies, no emoji reactions other than the heart.

## v2. Review findings and their fixes (`docs/FEED_PLAN_REVIEW.md`, all accepted; v2 overrides the sections above)

Decisions: the Feed ships in the first release **0.1** (branch `feed-1.1`, merged with master). This branch builds F0 and the **likes-only** Feed first;
comments, owner hide and the comment filter follow after 1.0 is approved (marked "comments" below). Hide person = one switch
for photos and likes (and later comments).

| # | Sev | Finding | Fix |
|---|---|---|---|
| 1 | blocker | Zlib bomb | Done on master (`652d631`): plain length in the header, refused over a cap before inflating. Reactions boxes: 64 KB plain cap, 32 KB sealed, 4 KB bucket; a bomb test on the reactions open path; a bad reactions record is skipped, never fails the Feed refresh. |
| 2 | blocker | Creator-less reactions query lets one member hide the others | No creator-less query. One query per approved roster member: `tag == reactTag AND creator == X` (the invite lookup already uses the creator index), plus one for me. Per creator only records that open, fit the cap and match the roster key are used. Cost: 1 + N light queries per streak per Feed refresh (13). |
| 3 | major | Two phones on one Apple ID make two records | Before the first create: query my own records; reuse the lowest name. Readers union all records of one creator (counter merge). The writer merges, keeps the lowest name and deletes the extra one. Names stay random (no squat). |
| 4 | major | Likes uncapped | At most 150 live likes per person per streak (oldest item first dropped), tombstones kept 35 days within a 300-entry cap; the sealed record stays under 32 KB (test at the cap). Comments (later): 40 live, 600 UTF-8 bytes each. |
| 5 | major | Milestone marks wrong after undo, late check-in, reinstall | Marks are a pure function of the writer's local history, recomputed on every publish, last 30 days only. A reader never turns a lower `best` into anything. Tests: undo the milestone day, late check-in joining two runs. |
| 6 | major | Together milestones without finality | Together items only from periods that ended at least 2 days ago. `unit` (day/week/month/year) is in the item ID and text. A like on an item that disappears stays cached 30 days, never counted. |
| 7 | major | Day and time-zone cases | Items use the writer's day; a day ahead of the reader's today is shown under Today. Window and expiry use the reader's today minus 30/31; readers never delete server data. The tab dot uses "first seen on this phone", not the item day. Undo without redo: likes stay hidden. Moving a check-in to another day is a new item. Tests: reader 14 h ahead, DST day. |
| 8 | major | LWW on device clocks | Each like has a counter `v` (max seen + 1); higher `v` wins, a tombstone wins a tie; `at` is display only. Comments (later): `ifServerRecordUnchanged`, retry once. |
| 9 | major | Removed or left members | Likes by anyone not approved in the roster are not counted, at once. Comments rules (later). Rotation: my record moves to the new tag (new name, old one queued for delete); the cache bridges others for 2 days. |
| 10 | major | Forged records, text hazards | The reader maps creator -> roster member and checks the signing key; the payload never names its author (test). Text hazards: `Limits.clean` also strips U+200B (zero-width space); bidi controls were already stripped (test). Client-only rate limits stated. |
| 11 | major | Guideline 1.2 | Likes are not text. Photos keep report/hide/blur. Comments (later) bring report, filter, rules, owner hide, review notes. Block: hide person (local) + owner Remove. |
| 12 | minor-major | Privacy label | Likes: no label change (sealed, behaviour inside the box). Comments (later): Other User Content in the label and `PrivacyInfo.xcprivacy`, verified in an archive. |
| 13 | minor | Cost summary | A Feed refresh = the normal reconcile (1 hub + N members + photos) + 1 + N reactions queries per streak. Today sync is unchanged (no reactions). Pull to refresh at most once per 20 s. |
| 14 | minor | Change detection | Compare `modifiedAt` client-side; a missing record is "not seen yet". No query on modification date. |
| 15 | minor | `desiredKeys` | Reactions queries ask for `["tag","box"]` per creator (small records), so no metadata-only flag is needed. |
| 16 | minor | Download numbers | With 2 fixed, the junk-flood download is bounded by the 32 KB cap per record per creator. |
| 17 | minor | Hide switch, unhide | Storage key stays `hiddenPhotoCreators`; UI "Hidden people" with Unhide exists on master; hidden people's likes are not counted (counts may differ between phones; stated). |
| 18 | minor | Owner hide wording | Comments (later): the author sees "Hidden by the owner" at once; Remove is the strong tool. |
| 19 | minor | Accessibility | Heart 44 pt, toggle trait, spoken "Not sent yet"; cards are one element with actions; filter pills have the selected trait; AX5 screenshot later. |
| 20 | minor | Order | Within a day: milestones, bests, joins, check-ins with photo, others, by item key. No check-in time (D9). |
| 21 | minor | Test gaps | Added for this scope: reactions bomb, union of two records, cap, counter merge with skewed clock, late check-in + dot, undo on a milestone day, non-final together period, reader +14 h, hide person hides likes. Comment tests come with comments. |
| 22 | minor | Sizing | Likes-only cut first; comments later. |
| 23 | minor | UNVERIFIED gaps | Added below. |

**New UNVERIFIED (v2):** U-F12 whether `passed` counts as a check-in item (treated as yes, like `done`); U-F13 which bidi and
zero-width characters `Limits.clean` strips (unit-tested); U-F14 rotation frequency in real groups; U-F15 `ifServerRecordUnchanged`
on public saves (comments); U-F16 unit of `n` for weekly goals (periods; shown as weeks); U-F17 the 2-day finality grace matches
when the owner judges a period; U-F18 Mail-less devices reach the share-sheet report; U-F19 who answers the support mailbox in 24 h.
