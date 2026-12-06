# Plan: Feed comments (and what they cost to store)

Branch `feed-1.1` only. Written against `612edb3` (likes are built: `docs/FEED_PLAN.md` F0 to F4).
Marks: **(CODE)** = read in the repo today. **(UNVERIFIED)** = from memory or forum posts, must be proven.

## 0. Schema and Production deploy list

**No new record type. No new field. No new index. The Production deploy list does not change.**
Comments use `SSBox` with the same two fields `tag` and `box`, like likes and photos.
The only new thing is a new tag value (`commentTag`), which is data, not schema.

## 1. Design in short

| Part | Decision |
|---|---|
| Record | One **comments record** per person per streak. Type `SSBox`. Tag `commentTag`. Envelope kind `cmt`. |
| Why not inside the likes record | Old phones rewrite their own likes record and delete "extra" records of mine under `reactTag` (**CODE**: `saveReactions` queues every other record of mine under that tag for delete). A comments record under the same tag would be deleted by an old phone. A different tag is never touched by old phones. |
| Old phones | Never query `commentTag`. They see no comments, and nothing breaks. "Delete all my shared data" finds the record by creator (**CODE**: `queryMine`), so it is still removed. |
| Crypto | Sealed with the streak key like likes: `Box.seal`, AAD tag, record name, kind, generation. 4 KB bucket. **128 KB** sealed cap, readers refuse more. |
| Who writes | Only the creator can write a record. A comment is always its author's own. |
| Payload | `CommentsPayload { streakID, signingKey, comments: [CommentID: FeedComment] }` |
| Comment | `FeedComment { item: String, text: String?, at: Date, itemDay: LocalDay, deleted: Bool }`. `CommentID` is a UUID string made by the writer. A comment is never edited. |
| Merge (two phones, one Apple ID) | Per `CommentID`: a tombstone (`deleted`) wins; otherwise the two copies are equal. So a union with tombstones is conflict free. |
| Item must exist | A reader shows a comment only on an item it can derive (`FeedBuilder` key). A comment on an unknown item is kept but not shown; the per-person caps below bound it. A member cannot spam a comment on an item that does not exist. |
| Text | Up to **200 characters** (Swift `Character`), trimmed, no newline, `Limits.clean`. Empty is refused. |
| Limits (writer and reader) | 5 live comments per person per item. **150 live per person per streak** (at 200 Chinese characters that is about 90 KB sealed, under the 128 KB cap; typical comments are far shorter). 20 sent per person per day. 5 seconds between sends. A send past a limit is refused with "You have reached the comment limit for this streak." Readers keep the newest of an over-limit set. shortcut: one record per person; if anyone reaches 150, split into one record per month. |
| Delete my own | Tombstone: `deleted = true`, `text = nil`. Gone for everyone on their next read. |
| Expiry | **None** (product decision: nothing expires). A comment stays until its author deletes it, the author leaves or is removed, the group ends, or the author uses "Delete all my shared data". Tombstones stay too (about 100 bytes each). The Feed shows items of the last 30 days, so a comment on an older item is stored but not shown. (Likes still drop entries for items older than 30 days, because those items are not shown; that is not user content.) |
| Key rotation | Same as likes (**CODE**: `reactGen`): after a rotation each member's phone moves its own comments record to the new tag and the new key (nothing is lost, the writer holds all its own comments), and queues the old one for delete. Readers keep the last decoded copy of someone's comments for 2 days (`reactCacheKeep`) if their new record is not there yet. |
| Removed or left person | Their comments disappear on every phone at once (not approved in the roster), like their likes (**CODE**: `likers` filters on approved). |
| Hidden person | `hiddenPhotoCreators` (the single hide switch, synced by iCloud key-value) now hides their comments too. UI name stays "Hidden people". |
| Owner removes a comment | Optional `HubPayload.hiddenComments: [HiddenComment]?` inside the sealed, signed hub (`HiddenComment { id, author, day }`, at most 100, oldest dropped first). Old phones ignore it. Readers hide it for everyone and show "Hidden by the owner". The owner's other tool stays Remove person. |
| Report | Reuses the photo report flow (mail or share sheet). Body has the streak's comment tag, the comments record name, the comment ID, an author hash, the item day, the reason, the app build, and the text only if the reporter leaves the switch on. **Never a key.** |
| Flood | Per creator query like likes (one query per roster member), max 2 pages; a creator's record is capped at 32 KB. A non-member can never write under a member's creator ID. |
| Filter | A small on-device word list (English, Chinese). A match refuses the send ("This can't be posted") and hides a matching comment behind "Hidden comment. Tap to view" with Report. Honest limit: a word list is weak. Groups are invite only, up to 9 people. |
| Rules screen | One screen before the first comment (reuse `PhotoRulesSheet` text style): "Be kind. No harmful, hateful or sexual content. You can be reported, hidden or removed." Stored once in `AppData.photoRulesAccepted` (same flag: one acceptance covers photos and comments). |

## 2. Sync cost

| Step | Requests |
|---|---|
| Feed refresh, per shared streak, N other members | likes: 1 + N queries (exists). Comments: **+1 + N queries** under `commentTag`, same shape. |
| My send | 1 query of my own record (merge), 1 save, debounced 2 s. |
| Today tab | No change. Comments are read only on a Feed refresh (first open, pull, back after 60 s). |

So a refresh of a streak with 8 other members is about 18 small queries (9 likes + 9 comments). Pull to refresh is already limited to one per 20 seconds.
A query returns the member's own record (one per creator per tag), a few KB. (**shortcut**: no metadata-only query; upgrade if Console shows heavy transfer.)

## 3. UI

- Card: after the heart, a comment button with the count (`bubble.left`), 44 pt, VoiceOver "Comments, 3".
- Tap opens the **item sheet**: the item at the top, then comments (oldest first), then the composer pinned at the bottom.
- Composer: text field, counter "142/200", Send. Disabled when empty, over 200, rate limited, offline-signed-out (then "Sign in to iCloud in Settings to comment").
- Row: name, text, relative time, a small clock "Not sent yet" while pending. Menu (and VoiceOver actions): Delete (mine), Report, Hide person, Hide for everyone (owner).
- Campfire look (`Theme`, `CampfireCard`), dark mode through `Theme` colours, Dynamic Type up to AX5 (rows stack, no fixed width), en and zh-Hans strings.
- States: no comments ("No comments yet. Say something kind."), offline (cached list stays), ended streak or removed (read only), hidden person (their comments are not shown).
- No notifications in this version (same decision as likes).

## 4. Milestones (one small commit each; tests per policy)

| # | What | Tests |
|---|---|---|
| C1 | `commentTag`, `CommentsPayload`, merge, prune, caps, seal/open, send/delete/save, read, cache, rotation move, leave cleanup. `InMemoryPublicStore` only. | merge of two phones; tombstone wins; caps (200 chars zh and en, 5 per item, 40, 20 per day); forged signing key, wrong creator and wrong streak ignored; unknown item waits then expires; rotation; removed person hidden; old phone's likes save leaves the comments record alone; 32 KB cap |
| C2 | App model: `comments(item)`, `sendComment`, `deleteComment`, rate limit, filter, hidden people, refresh wiring. | model tests, rate limit with a fake clock, filter en/zh samples |
| C3 | Item sheet, composer, rows, card count, strings en + zh-Hans, VoiceOver. | UI test: open sheet, send, shows "Not sent yet", delete; limit 200 |
| C4 | Report comment, Hide person for comments, rules screen. | report body has no key and text only when switched on; hide hides comments |
| C5 | Owner hides a comment (hub field). Read how `writeHub` works first; if it is bigger than a day, ship without it and say so. | hub from a non-owner ignored; hide and unhide |
| C6 | Privacy docs (`PRIVACY_LABEL.md`: User Content, Other User Content), privacy manifest, this plan's status. | manifest check test if one exists |

End of batch: full unit suite once, then the Feed/Settings/Today UI tests once.

## 5. Storage (public database quota) - redone for "nothing expires"

**Who pays.** Public database data counts against the **app's** CloudKit quota (the developer's container), not the user's iCloud. Private database data counts against the user's iCloud (Apple forum answer, [thread 665612](https://developer.apple.com/forums/thread/665612)). Shared Streak photos and boxes are public database data.

**What Apple publishes today.** Nothing current. I looked for the live numbers and found no Apple page that lists them. An Apple engineer said in October 2025 that the limits grow with the user base and are not formally documented, and advised filing a feedback report ([thread 803173](https://developer.apple.com/forums/thread/803173)). The best sources I could reach are old:

| Figure | Value | Source and age |
|---|---|---|
| Free public asset storage, base | 10 GB | Apple's iCloud page as quoted in [thread 35633](https://developer.apple.com/forums/thread/35633) (2016) |
| Free public database storage, base | 100 MB | same |
| Free transfer, base | 2 GB a month | same |
| Requests | 40 per second | same |
| Growth with users | "numbers grow with the user base"; database storage +2.5 MB per user ([thread 18652](https://developer.apple.com/forums/thread/18652), 2015); transfer +50 MB per user ([thread 3615](https://developer.apple.com/forums/thread/3615), 2015) | forum posts |
| Asset storage per user | about +250 MB per active user | WWDC 2015 session 704, as already noted in `PUBLIC_DB_PLAN.md` 14.6. **(UNVERIFIED today: I could not open the slides.)** |
| What counts as an active user | container use in the last 16 months; the allowance is an average over all active users; going over can be charged to the developer ([thread 660009](https://developer.apple.com/forums/thread/660009)) | forum post |

**Read the real numbers once:** CloudKit Console > the container > Usage (and the Quota page). That is the only live source. I cannot open it from here.

**Growth per year without expiry.** One photo is about 200 KB of asset plus about 10 KB of thumbnail in the box = **210 KB** (**CODE**: `PhotoPrep.maxBytes` 200 000). One person with one shared streak who adds a photo **every** day: 365 x 210 KB = **77 MB a year**. Photos are optional, so I also show one photo every third day.

| Active users | Stored after 1 year, photo every day | Stored after 1 year, photo every 3rd day |
|---|---|---|
| 100 | 7.7 GB | 2.6 GB |
| 1 000 | 77 GB | 26 GB |
| 10 000 | 767 GB | 256 GB |

**When does the free limit run out?** It depends on one number I could not verify, the per-user growth of asset storage.

| If the free allowance is | Runs out | 
|---|---|
| 10 GB, **no** growth per user | about **130 users** after 1 year (photo every day), about 390 users (every 3rd day). It is a user count problem. |
| 10 GB + 250 MB per active user (the 2015 figure) | **not by user count.** Each user brings 250 MB and uses 77 MB a year, so the allowance runs out after about **3.3 years** at a photo every day (100 users: 4.5 years; 1 000: 3.4; 10 000: 3.3), or about 10 years at a photo every 3rd day. |
| A person in 3 shared streaks, photo in each, every day | 230 MB a year: gone in about **1.1 years** against 250 MB per user |

Two more things push the number down. People who stop using the app stay in storage for good (their records are not deleted), but they stop counting as active after 16 months, so the allowance shrinks while their photos stay. And the limit is for all photo traffic together, not per streak.
Overage cost: not published. Apple says it can be charged to the developer; I did not find a price and will not guess one.

**Transfer.** Per user per month, one photo a day: upload 6.3 MB; others' thumbnails 8 x 30 x 10 KB = 2.4 MB; full photos on tap (10 percent): 4.8 MB. About 13 MB, under the 50 MB per user of 2015. It does not grow with age: a phone loads only each person's newest 60 days (`photoReadDays`), so old photos cost storage, not transfer.

**Cheap ways to slow the growth (no schema change).**

| Way | State |
|---|---|
| At most one photo per person per streak per day (a second replaces the first and the old record is deleted) | **already in the app** |
| Delete the photo record when its check-in is taken back | **done in this branch** (`removePhoto`, called from `toggleToday` on an undo) |
| Delete my photos and my likes record at once when the **owner ends the group** (members already do it when they read the end hub) | **done in this branch** (`end()`) |
| Delete my records when I leave, am removed, or use "Delete all my shared data" | already in the app |
| Photo target 150 KB instead of 200 KB (change `PhotoPrep.maxBytes`): about 25 percent less | **not done**, a one-line change; say if you want it |
| Thumbnail 120 px instead of 160 px: about 4 KB less per photo | not done, small gain |
| A developer purge of photos from people who are gone (deleted the app, never came back) | **cannot be done by age any more**, because photos do not expire. It would need a rule such as "a person's records not touched for 3 years", which is your decision |
| Show a one-time hint "photos are kept until you delete them" and a "Delete my photos in this streak" button | not done; a later screen |

**Who deletes a record that is no longer needed?** Only the person who created it (public database rule). The app does it in these cases: check-in taken back, replaced the same day, leave, removal, group ended, "Delete all my shared data". It cannot happen when the person never opens the app again or deletes the app: those records stay on the server. With the 30-day expiry that was a short tail; without expiry it is permanent. A manual or scripted purge in CloudKit Console is the only fix, and it needs a rule you choose first.

**What members and the owner can and cannot delete.** The owner cannot delete another person's photo. The owner can end the group (every member's phone then deletes its own records) or remove a person (their key stops working for new content; their old records stay until they delete them).

**Production deploy list.** Not changed by any of this. No new field, type or index.

## 6. Decisions for the user

1. Read CloudKit Console > Usage once and tell me the real free numbers (I cannot open it). They decide how long free storage lasts.
2. Photo target 150 KB (about 25 percent less storage): yes or no.
3. A purge rule for photos of people who are gone (by `modifiedAt`, for example 3 years): yes or no. Until then those records stay forever.
No Production schema change in anything here.
