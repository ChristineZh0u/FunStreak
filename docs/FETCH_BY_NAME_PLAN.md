# Fetch by derived record name (fewer requests) and a 60-day photo list

Status: plan v2, after an independent read-only review; implemented in the build after 127 (`PublicStreakSync+ByName.swift`). Scope: `PublicStreakSync` readers and writers. **No Production schema change:** same record type `SSBox`, same fields (`tag`, `box`, `photoData`), same queries still work. Only record NAMES and what a phone reads first change.

## 1. Problem

One sync of one streak with N people costs about `3N` requests today: 1 hub query, N-1 member queries, N likes queries, N-1 comment queries, each one a `CKQuery` by tag and creator. A record fetched by NAME (`records(for:)`) is one request for many records, needs no query index, and is not eventually consistent.

## 2. Names

Derived from the streak key `K` (generation g) and the user id `u`:

| Kind | Name | Written by |
|---|---|---|
| member | `m-` + tag(K, "fs-member-name-v1" , u) | new builds |
| likes | `r-` + tag(K, "fs-react-name-v1", u) | new builds |
| comments | `c-` + tag(K, "fs-cmt-name-v1", u) | new builds |

`tag(...)` is the existing HKDF helper (32 hex chars). Photos already use `p-...`. Only someone who holds `K` can compute a name. A member could write another member's derived name first (a squat). Two defences, both already needed anyway: (a) a record only counts when its `creator` equals the roster user it was derived for; (b) a writer that gets `permissionDenied` on its derived name falls back to the old random name (the `-1` idea used for photos).

## 3. Compatibility (builds 121 to 127 are on phones)

Old readers find records by `tag == K.tag AND creator == u` and ignore the name, so a record under a derived name is read by them exactly like a random-name one. Old writers keep writing random names under the same tags.

| Writer | Reader | What happens |
|---|---|---|
| new | old | works: old reader queries by tag and creator, takes the newest record. |
| old | new | the derived name is missing, so the new reader falls back to the tag query for THAT member and kind. Works, costs what it cost before. |
| new | new | one fetch by name for everyone, no queries. |
| same person, one old and one new phone | any | the writer already merges likes and comments from every record of that creator (query on save), writes the derived name and deletes the others (`queueDeletes`). Members: the newest by `modifiedAt` wins in the old reader; the new reader sees the derived record. The old phone keeps overwriting its random record; the new reader prefers whichever of (derived, newest queried) has the newer `modifiedAt` only when the derived record is older than the last known old-name write. See 3.1. |

3.1 Stale-derived guard (changed after review: the roster hub has no heartbeats, so the first draft could not work). A derived record older than 36 hours is double-checked by a tag query, at most once per 6 hours per person and kind, and the newest valid record wins. A person with NO derived likes or comments record (never wrote one, or an older build) is asked by tag at most every 10 minutes. A missing derived MEMBER record is always asked by tag (an older build or a person who has not moved yet). A failed batch fetch uses the old per-person queries for that sync, never "missing".

3.2 No data is deleted by this change except what the writers already delete (their own extra likes and comments records after a merge). Member records of a person with random names are left alone until that person's phone becomes a new build; then the old random record is queued for deletion after the derived one is saved (same pattern as likes).

3.3 Removing the old path. Only after a `config-v1` record says `minBuild >= N` (the first build with derived names plus one release cycle) AND the Console shows no writes under old names for 30 days. Until then the fallback stays. Removal is a later change.

## 4. Fewer requests

`importOthers`, `readReactions`, `readComments` first call ONE `store.fetch(recordNames: names)` with up to `3 x (N-1) + 2` names (CloudKit allows 400 per call). Missing names go to the per-member tag query (fallback). Estimate for N = 4, reader side only (what the review corrected): today `3N + 1 = 13` (hub, N-1 members, N likes, N-1 comments, my own comments); new/new: hub query + 1 fetch + my own comments query = 3, plus on an owner the hub-check query. Mixed: plus one query per old-name member (and per old-name likes/comments author at most every 10 minutes). Measured in `FetchByNameTests`: members, likes and comments of everyone cost 1 fetch and 0 queries.

## 5. Skip unchanged (dropped after review)

A digest cache would save only CPU: a fetch still downloads the box, and the decoded result depends on `today` and `now()` (settled days, heartbeats), so a cached result could freeze. Not built. The transfer saving comes from section 6. A `rev` counter is not needed either, because the box content is the revision.

## 6. 60-day photo list

`MemberPayload.photos` lists the writer's newest refs (today up to 400, about 13 months). Readers load at most 60 days (`photoReadDays`). New: the member record lists only refs from the last 62 days (60 plus 2 for time zones), at most `photoReadMax = 62`. Older refs stay in the writer's local `myPhotos` and on the server; each photo name is deterministic (`photoName(user, day)`), so any later "Memories" screen can fetch it by name without a list. Old readers lose nothing: they already ignore refs older than 60 days. The record shrinks from about 32 KB to about 5 KB at one photo a day.

Deleting an old photo still works: deletion uses the local `myPhotos` and the deterministic name.

## 6b. Changes from the review (applied)

1. Same person on an old and a new phone: new builds always write the derived name for likes and comments (the old "lowest name wins" rule would keep a random name and delete the derived one). The writer merges every record of its creator first, so no like or comment is lost; the extra records are queued for deletion.
2. A queued delete can no longer remove a record written again under the same name: every save takes its name out of the delete queue.
3. The member record moves to the derived name once, in `publishMine`: save the derived record, queue the old name, set `myRecordName`. A key change (new generation) moves it again by the same rule, so the old generation's record is deleted.
4. A stranger holding my derived name: my write gets `permissionDenied`, I keep a random name (memory only, per streak and kind). A reader that finds a record with the wrong creator or tag stops using that name for that person and kind and uses the query.
5. Names put the user id and generation in the HKDF info (`fs-member-name-v1|<user>|g<gen>`).
6. The by-name read runs the same checks as the query path (creator is the roster user, signing key matches the roster).
7. Request estimate corrected, see section 4.

## 7. Failure and rollback

| Failure | Behaviour |
|---|---|
| fetch call fails | the same as a failed query now: keep the cache, report once, retry next sync. |
| derived name missing | fallback query for that member and kind. |
| derived record from a stranger (creator mismatch) | ignored, fallback query. |
| `permissionDenied` on a derived name when writing | write under a random name as before; remember it (`memberRecordName`, as today). |
| bug found after release | a build that never reads by name still works with every record, because every record also has the tag. No remote switch for the new reader (see above); a build that makes `prefetchByName` return nil restores the old reads. |

## 8. Tests (fake store)

1. new writer, old reader: old reader sees the data (query path).
2. old writer, new reader: fallback query finds it.
3. mixed streak of 4 (2 old, 2 new): everyone sees everyone.
4. derived name squatted by a stranger: ignored, fallback works, the real owner's writer falls back to a random name.
5. same person, old and new phone: likes and comments merge, no loss.
6. request count: new/new sync makes at most 2 store calls per streak; before it made 3N.
7. unchanged digest is skipped (no second decrypt).
8. photo list capped to 62 days; older photo still fetchable by name; old reader unaffected.
9. (not built) a remote `fetch=0` switch.
