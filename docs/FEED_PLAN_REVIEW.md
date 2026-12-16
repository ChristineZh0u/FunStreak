# Review of FEED_PLAN.md (Feed tab: activity, likes, comments)

Read-only review. No code edited, nothing built. Repo checked at `5dc213e` (grep only). Apple guidelines read live today: https://developer.apple.com/app-store/review/guidelines/

**Result: 2 blockers, 9 major, 12 minor (23 findings).** The design is sound at its core: derived items, one sealed record per person, no schema change. The gaps are in record discovery, size caps, and "final" rules for derived items.

Checked in code (HEAD 5dc213e): `Box.decompress` still has no output cap (`StreakCrypto.swift:111`). `smallKeys = ["tag","box"]` (`PublicStore.swift:200`), so every tag query downloads `box`. Saves use `savePolicy: .allKeys` (`PublicStore.swift:239,254`), so there is no conflict check today. `resultsPublished = 60` (`PublicStreakSync.swift:31`). `hiddenPhotoCreators` exists; I did not find an unhide screen.

---

## Blockers

**1. Zlib bomb: comments must not ship before F0 is done. (blocker, plan already says so)**
- Open at HEAD, as the plan says. Code review finding 1.
- Fix: F0 is a hard gate. Put the uncompressed length in the header and refuse it over a cap. Reactions cap: 64 KB uncompressed. Add a bomb test for the reactions open path itself, not only member and hub.
- Also add: a reader skips a bad reactions record and keeps going. One bad record must never fail the whole Feed refresh.

**2. Finding reactions by a tag query with no creator lets one member hide everyone else's records. (blocker for comments, major for likes)**
- The plan queries `tag == reactTag`, no creator, at most 2 pages, then keeps roster creators. Any approved member can create unlimited records under that tag. The same member can fill the 2 pages (about 200 records) with junk and push real records out. Order is unspecified. This is the same bug as code review finding 4, now for members.
- Also: records sort by nothing you control, so "9 records fit in 2 pages" is false once one member floods.
- Fix (pick one):
  - (a) Query per roster member: `tag == reactTag AND creator == X`. That is N queries, not 1, and needs the `___createdBy` index (U-F3). The cost claim in 3.1 then changes to 1 + N light queries.
  - (b) Keep one tag query but also list each person's reactions record name inside their member box (sealed). Then fetch by name. This costs a member re-publish on first react and on rotation. The plan rejected it for that reason.
  - Recommendation: (a). It reuses the creator query the code already uses for invites.
- Reader rule either way: per creator, take only the records that open, are under the size cap, and match the roster. Ignore the rest.

---

## Major

**3. Two phones on one Apple ID will create two records, not one. (major)**
- The plan says the record name is a random UUID "kept in the phone's data file". A second phone has no such file entry. Section 2.3 says "both write the same record". They cannot, until one of them finds the other's record.
- Fix: before the first create on any phone, query `tag + creator == me`. Reuse the lowest `recordName`. Readers must also union all records of one creator (merge as a LWW map), so a race that makes two records loses nothing. Writers delete the extra one after merging.
- Do not use a name derived from the key and userID. Another member could pre-create that name and block the victim (a squat). Random names avoid it.

**4. Likes have no cap, so the 32 KB limit can be broken by honest use. (major)**
- Comments are capped (40). Likes are a map with no limit. A 9-person streak with 30 days gives about 270 items. 270 likes x about 80 bytes (itemKey, at, itemDay, JSON) is about 22 KB. Add 40 comments x 200 zh characters (about 24 KB UTF-8 plus about 150 bytes of fields each) and the payload is over 32 KB. zlib helps, but the cap is on the sealed size, and the plan says the writer cannot post more.
- Fix: define a byte budget. Cap likes at 150 live entries. Drop oldest first. Define what the UI does when the cap is hit (keep sending, drop the oldest, show nothing). Add a test at the cap. State the cap as sealed bytes after the 4 KB bucket.
- The comment limit in 2.2 says "200 characters, no newlines". Check the byte worst case: 200 x 4 bytes (emoji) = 800 bytes each. 40 x 800 = 32 KB before anything else. Cap by UTF-8 bytes too (600 bytes).

**5. Personal milestone marks can be wrong after undo, late check-ins, or a reinstall. (major)**
- `FeedMarks` are written by the owner phone. The plan does not say the marks are recomputed from full history on every publish. If marks are appended once, an undo of the day that made day 30 leaves a "30 days" item that is false. A late check-in (backfill of day 12 that joins two runs) can create a milestone with a past day. The mark's `day` is the day the milestone was reached, so the item lands behind the "seen" line and the tab dot never fires.
- A reinstall loses local history. The writer then cannot recompute, and `cur` / `best` can drop. The reader must not turn a lower `best` into "no longer a best".
- Fix: say it in the plan: marks are a pure function of the writer's full local history, recomputed on each publish, and only the last 30 days are kept. On a reinstall with partial history, write no new marks until history is back (or from iCloud). Test: undo the milestone day, late check-in joining two runs, delete and restore.
- Item IDs: include the run start day in the ID for `milestone`/`best`. Otherwise a person who breaks and reaches 7 again gets key (kind, user, day, n=7) with a different day, which is fine, but two runs that reach 7 on the same day after an undo+redo need the same ID. Day is in the key, so they do. OK, but write that test.

**6. Together milestones come from the hub ledger: no finality rule. (major)**
- Items come from `periods` folded with `SharedStreakRules.fold`. The plan does not say when a period is final. Members can check in late. If a period is counted "done" and a late result changes it, a "30 days together" item appears, then disappears. Likes and comments on it become orphans.
- Fix: derive together items only from periods older than a grace window (state it, for example 2 days, or the same window the owner uses to close a period). Document what happens to likes on an item that disappears: keep them in cache for 30 days, never count them.
- Weekly or times-per-period habits (U-F8): the numbers 7/30/100 mean 7 weeks. State the unit in the item text and in `n`. A "7 weeks" milestone and a "7 days" milestone must not share an ID. Add `unit` to the ID hash.

**7. Item IDs: day and time-zone cases are not closed. (major)**
- The plan uses the writer's `LocalDay` and that is right. Open cases:
  - A check-in in Sydney on "today" is dated tomorrow for a reader in Los Angeles. The Feed must clamp or label future days. The plan clamps only marks (+1). Apply the same rule to check-in items and photos.
  - The 30-day window uses the reader's today. The same item can be in the window for one person and out for another. That is fine for display, but then likes and expiry (`itemDay` older than 30 days dropped) differ by up to 1 day between phones. Use one rule: expiry compares `itemDay` to the reader's today minus 31, and never deletes server data from a reader.
  - Late check-in: a result for 3 days ago appears as a new item far down the list. The "new items" dot compares item day to `feedSeenAt`, so it never fires. Use "first seen on this phone" time for the dot, not item day.
  - Undo then redo makes the same ID, which is good. Undo and never redo: likes on the item are kept but hidden. Say so.
  - Edits: a check-in with a changed status (done to passed) keeps the ID because status is not in the hash. Good. A change of `day` (move a check-in) is a new item and the old likes are lost. Accept and say so.
- Test the plan already has (two phones, two zones) is good. Add: reader zone ahead of writer by 14 hours, and DST day.

**8. Last-writer-wins uses device clocks. (major)**
- Merge is "newer `at` wins". A phone whose clock is hours behind loses to its own older entries, so a like or unlike silently reverts. Readers clamp the future only. The plan says a wrong clock "only reorders that person's own entries", but it also decides on-or-off.
- Fix: use a per-entry counter (`v`, increment from the max seen) and use `at` only for display. Tombstone wins on equal `v`. This needs no clock.
- Also: tombstones are dropped at 35 days, entries expire at 30. A phone offline for more than 35 days can bring an old "on" like back. Harmless because the item is expired, but test it.
- `.allKeys` save with no `ifServerRecordUnchanged` means a second device's save overwrites. The plan's shortcut (read, merge, save) leaves a window of a few hundred ms. Accept for v1 for likes. For comments it can lose a new comment. Use `ifServerRecordUnchanged` for comments (U-F10), it is a small change. Retry once on conflict.

**9. Likes and comments by a removed or left member: wording and rotation edge cases. (major)**
- Hiding removed members' reactions at once is right.
- Problem: a member who leaves on purpose (not removed) also loses all their comments for everyone. Replies from others then point at nothing. Say in the UI text.
- The 7-day cache after rotation holds other people's plain text on disk. If the author deleted a comment before the rotation, the reader still shows it for up to 7 days. Fix: when a rotation happens, show cached comments only if the author is still on the roster, and mark them "may be out of date". Or shorten to 2 days.
- A member who is offline for more than 7 days after a rotation loses all visible comments for everyone until they open the app. The plan accepts this. I agree for v1, but write it in the device test list (row 7 already tests removal; add "offline author").
- Rotation frequency: if every leave or remove rotates the key, comments flicker for everyone. Check how often rotation runs (code review). Unverified.

**10. Abuse: comment flood and forged records. (major, mostly covered)**
- Forged reactions record under someone else's name: the reader reads the creator from the server record and checks the signing key against the roster. A member cannot write another member's record. This holds, because only the creator can change a record. State the check in the code map: reader maps `creator -> roster member`; the payload never names its own author. Add the test ("record by A with B's signingKey is ignored"). The plan has it.
- A member can still put likes on any itemKey in their own record, and can comment on an item that exists but was never theirs. That is allowed by design.
- Comment flood: per person 40 live, 5 per item, 20 per day, 5 s apart. Readers enforce "newest" using the writer's own `at`. A malicious writer can choose which 40 to keep. Fine. A real gap: the daily and 5 s limits are client-only and cannot be checked by readers. The only hard limits are 40 live and the 32 KB cap. State that.
- Text hazards not mentioned: bidi override characters, zero-width characters, very long words with no spaces, many emoji, and a name look-alike inside a comment ("Owner: ..."). `Limits.clean` strips control characters; check it also strips U+202A to U+202E, U+2066 to U+2069, and U+200B. (UNVERIFIED which it strips.)
- A comment can name a person. The Feed shows names from the roster, not from the comment. Good.

**11. UGC: guideline 1.2 for a private invite-only app. (major, mostly complete)**
Checked against the live guidelines today.
- **1.2** applies to apps where users "create, generate, upload, share, or otherwise contribute content". It does not carve out private or invite-only groups. Photos already trigger it. Comments make it clearer. Plan section 4 matches the four parts of 1.2: filter, report with timely response, block, published contact.
- **1.1.1** (discriminatory or mean-spirited content, bullying) is the likely cause of a rejection for text. A word list in en and zh alone is weak. The plan admits this. Keep the "tap to view" display rule.
- **1.5** (developer information): the support URL and contact must work. Plan covers it.
- **2.3.1(a)** (describe new features in the review notes). Plan U-F11 covers it. Add the demo account steps and say that comments exist only inside a group the reviewer joins.
- Gaps to close:
  - Block must prevent the abusive user from reaching you, not only hide. Hide-person is local. The strong block is Remove (owner). A non-owner member who hides someone still shares the group with them. Say in the notes: the owner can remove a member, and members can leave.
  - The report goes by Mail. If the reviewer's device has no Mail, the share sheet fallback must work. Test it on a device with no mail account.
  - "Timely response": state 24 h in the app and the review notes. The plan does. Who watches the inbox? Put the owner of the mailbox in the plan.
  - Anyone can still reach an abusive member's comment in the Console only by record name. U-F6.
- Verdict: likely enough for a 9-person private group, but the reviewer decides (U-F5). Keep the fallback to ship without comments.

**12. Privacy label and policy. (minor to major)**
- User Content / Other User Content for comments is right. Photos are declared already.
- Check **5.1.1** (data collection and storage) and **5.1.2**: the policy text must say comments exist and who sees them. The plan does.
- The privacy label says "not linked to the user". The creator ID is stable and exists on the record. U-F... the plan notes this. Decide once with photos, same answer.
- The Feed adds "which items you liked" (behaviour data) inside a sealed box. That is not readable by the developer. No change to the label.
- Add the `PrivacyInfo.xcprivacy` change in F5 (plan has it). Verify it with an archive, not by reading.

---

## Minor

**13. "Adds 1 cheap query per streak" is not the whole cost.** Opening the Feed runs the full `reconcile` (1 hub + N member queries, plus photos), and the plan says the Feed refreshes on appear after 60 s. So a user with 5 streaks of 8 people makes about 55 requests per refresh, not 5. The plan says so in 3.2 but section 0 says otherwise. Fix the summary. Consider one hub query per streak and fetching members only when the hub epoch or a metadata check changed (that needs metadata queries too).

**14. Change detection without zone change tokens.** The public DB has no custom zones and no change tokens, so "what changed" can only come from a query plus `modificationDate` compare. The plan does that. Two cautions: (a) the query index can lag, so a missing record means "not seen yet", never deleted (plan says so); (b) do not filter on `modificationDate` in the query unless the system index is queryable in Production (U-F3 style check). Compare client-side.

**15. `desiredKeys: ["tag"]` returning creator and modification date (U-F1).** System fields are normally returned whatever `desiredKeys` is, but this is unverified. Keep it as a probe. Today the code always asks for `["tag","box"]`, so the `metaOnly` flag is a real change in `PublicStore.query` and in both stores (fake and CloudKit).

**16. Download numbers.** The "50 MB a day" allowance is from memory (plan marks it UNVERIFIED). With finding 2 fixed the metadata query is small. Without it, the junk-flood case downloads 200 x `box` per refresh. Another reason to fix finding 2 first.

**17. The hide switch covers photos, comments and likes (decided).** Two things to check. (a) The storage key stays `hiddenPhotoCreators`. Rename the UI only, keep the key, or old KVS data is lost. Nothing is shipped yet, so a rename is also safe; choose one and write it. (b) No unhide screen exists at HEAD (code review finding 19). It is a release need, not a nice-to-have: a mistaken hide would be permanent. Put it in F0, not F5.
- Hiding a person's likes changes counts on each phone. Show counts after hiding, or the counts differ between members. Fine, say it.

**18. Owner hide-one-comment.** The text says the author keeps seeing the comment as normal "until they open it", then says there is no shadow-banning. These conflict. Pick: the author sees "Hidden by the owner" at once. The author can re-post under a new comment ID and bypass the hide, so the real tool is Remove. Write that. Also each hide is a hub write with epoch + 1, which makes every phone re-read the hub. Fine.

**19. Accessibility.** Plan is good. Add: the heart toggle needs a 44 pt hit area; a pending state ("Not sent yet") must be spoken; counts announce changes after a refresh (`accessibilityNotification`) without stealing focus; the filter pills must be a picker-like group with the selected trait; the comment composer must keep the Send button reachable at AX5 with the keyboard open. Dynamic Type tests at AX5 for zh and en should be UI test screenshots, not only manual.

**20. Item order.** Order within a day is by kind, then photo, then `itemKey`. The `itemKey` is a hash, so people appear in random but stable order. That is fine. Check-in time is not sent (D9), so "who checked in first" cannot show. State that this is intended.

**21. Test plan gaps.** Add: reactions bomb; 64 KB uncompressed cap; two records for one creator (union); likes cap with the byte budget; `v` counter merge with a skewed clock; late check-in item and the dot; undo on a milestone day; together period not final; reader zone +14 h; a reinstall with partial history; report with no Mail account; bidi and zero-width text; hide switch hides likes and counts; unhide round trip; Dynamic Type AX5 zh screenshot. Keep the rule: build once per commit, run only touched suites.

**22. Milestone sizing.** 10 to 11 days is tight and F3 (2.0) is too low. F3 holds the discovery change, the `v` merge, caps, `metaOnly`, rotation migration, the cache and about 12 test groups. Plan 3.0 days for F3 and 2.0 for F5 (it holds the filter, report, owner hide, hide-person widening, unhide and manifest). F0 also grows (unhide, the cap, delete queue). Realistic total: 14 to 15 days for the full plan, 8 to 9 for likes only. The two review passes after F3 and F5 are worth the time.

**23. UNVERIFIED list gaps.** Add to section 10: (a) what status `passed` means and whether it is a check-in item; (b) whether `Limits.clean` strips bidi and zero-width characters; (c) rotation frequency; (d) whether a public-DB save with `ifServerRecordUnchanged` returns a usable server record on conflict; (e) the unit of `n` for weekly goals; (f) the grace window for a final period; (g) that Mail-less devices reach the share-sheet fallback; (h) who answers the support mailbox within 24 h. Items already in the plan stay: U-F1 to U-F11.

---

## Honest view: likes-only in 1.0, both in 1.0, or Feed in 1.1

| Option | Extra work | New review risk | Verdict |
|---|---|---|---|
| Feed in 1.1, none in 1.0 | 0 for 1.0 | none | **Best for the goal "Fun Streak approved".** |
| 1.0 with Feed and likes only | about 8 to 9 days | low (no text; photos already trigger 1.2) | Okay only if 1.0 is not close to done. |
| 1.0 with Feed, likes and comments | about 14 to 15 days | medium: new text UGC under 1.2 and 1.1.1 | Not advised. |

Reasoning:
- Your key results are "2 phones, 12 of 12 device steps" and "approved by Apple". Fun Streak has not passed either. The Feed adds new sync code (reactions records, hub field, member box field) that must be re-tested on 2 phones, and it depends on code review finding 1, 4, 7, 19 being fixed first.
- A rejection over comments costs a review round (days). A rejection over likes is unlikely.
- Derived items alone (no likes, no comments) are cheap and carry no 1.2 risk beyond photos. If you want something in 1.0, ship **F0 + F1 + F2 only** (read-only Feed, about 4 days, and F0 is needed anyway for photos). Then add likes (F3 likes part, F4) in 1.1 and comments in 1.1 or 1.2 after the first approval.
- My recommendation: 1.0 without the Feed (after F0, which fixes real crash and file-path bugs regardless). Feed with likes in 1.1. Comments after Apple has approved the app once, so a comment rejection cannot hold up the first release.
- The design already allows this order: `comments` is optional in the payload. The `feed` marks can ship early at no risk, but then 1.0 would carry untested-in-the-wild writing code; do not add them to 1.0 without the Feed UI to use them.

## Summary of fixes to put in the plan, in order

1. F0 first: zlib cap, delete queue, unhide screen, photo name validation (findings 1, 17).
2. Replace the creator-less tag query with a per-member creator query (finding 2) and a union rule (finding 3).
3. Add a likes cap and a byte budget (finding 4).
4. Replace `at`-based LWW with a counter; use `ifServerRecordUnchanged` for comments (finding 8).
5. State marks are recomputed from history; add the finality grace window and `unit` in IDs (findings 5, 6, 7).
6. Fix the cost summary (13) and the owner-hide wording (18).
7. Re-size milestones (22) and decide the release order (above).
