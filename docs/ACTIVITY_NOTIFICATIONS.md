# Activity list and likes/comments notifications

No new record types, fields or indexes. Everything is built on this phone from what it already syncs.

## Where the data comes from

- Likes: `SharedStreak.reactions[user][itemKey]` (one `FeedLike` per person and post, `on` false = taken back).
- Comments: `PublicStreakSync.commentCache[streak][user][commentID]`, plus my own in `pub.myComments`.
- Posts: the Feed items (`FeedBuilder`), each with the key both sides derive from the same facts.

`ActivityBuilder.events` turns that into `ActivityEvent`s, newest first, at most 100:

| Event | When |
|---|---|
| like | someone else's live like on a post of mine |
| comment | someone else's live comment on a post of mine |
| alsoComment | someone else's live comment on another person's post where I also commented |

Never: my own actions, hidden people, people no longer approved, deleted comments, taken-back likes, text the word filter blocks.

## Unread

`activitySeenAt` (local, `UserDefaults`) is set when the Activity screen opens. Unread = events newer than it. The bell on the Feed header shows the count.

## Local notifications (`ActivityNotifier.plan`)

Runs after every sync and after every Feed refresh (a silent push calls the Feed refresh).

- The first run records what is already there and posts nothing.
- An event is announced once (`notified` ids, kept only while the event still exists).
- One notification per post per 2 minutes. Events that arrive inside that window wait for the next sync and go out as one line ("Zed and 1 other liked your check-in", "Kai and 2 others ...").
- `threadIdentifier` is one per post, so iOS groups them. The tap opens that post's comments in the Feed.
- Three Settings switches, all default on: "New posts from others", "Likes", "Comments on my posts and threads I joined". The old single "Likes and comments" value moved into Likes + Comments once. A switch that is off (or the app in front) marks its events as announced, so turning it on later does not replay old ones. Turning New posts off leaves comments alone.
- New posts (build 134): a check-in by another approved person, today or yesterday, never mine, never hidden people, never a note the word filter blocks. One thread per streak; a burst becomes "Mia and 2 others checked in"; one person with a note shows "Mia checked in: “note”". These events are for notifications only and are not listed in Activity. The first run of the build that has them marks the existing posts as announced.
- Needs notification permission (asked with the join alerts). Without it nothing is posted.

## Limits

Silent pushes are best effort: iOS may delay or drop them (battery, Low Power Mode, a force-quit app). So a notification can be late, and it can be missing. The Activity list is built from the data, not from the pushes: it is the reliable one. The Settings text says so.
