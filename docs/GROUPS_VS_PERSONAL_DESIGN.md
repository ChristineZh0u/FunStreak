# Groups vs personal streaks: design options

Status: **Revision 3 (2026-12-11): final rules at the end of this file.** Revision 2 (R1-R11) is kept for its reasoning; where it differs, Revision 3 wins. Design only, no code. All ten decisions answered (D9: strict majority). Base `1a1bb43` (build 140). **No code until Christine picks.**

## 1. Today's navigation

| Place | What it shows |
|---|---|
| Tab **Today** | Hero (biggest streak), one card per habit. A habit in a shared streak shows its group line on the same card ("👥 5 · Together: 3 days · 4 of 5 done today"). Tapping that card opens the **shared streak page**, not the habit. |
| Habit page (from a personal card) | Big check-in, streak, best, **Invite friends** (turns this habit into a shared streak), breaks, menu Edit / Plan a break / Delete. |
| Shared streak page | Together number, "Your streak", members, check-in, photo/note, **Edit my habit** (build 140), owner rename, leave/end. |
| Tab **Feed** | Everyone's check-ins, notes, likes, comments; filter pills per group. |
| Tab **Settings** | Language, notification switches, name, **Shared streaks** list, hidden people, feedback, debug report. |
| Needs-you banner on Today | Opens the same shared streaks list (also an entry point). An already-shared habit page shows "Shared with N" and "Invite more". |

Data: a shared streak is a goal plus members; my membership links to **one of my habits** (`member.habitID`). Results are
per habit per day. So "my habit" and "our streak" are the same check-in seen two ways.

## 2. The confusion

1. One card carries two streaks: "9 day streak" (mine) and "Together: 3 days" (ours).
2. The same tap means two things: a personal card opens the habit, a shared card opens the group.
3. "Invite friends" on a personal habit silently turns it into a group, so a private habit becomes visible to others.
4. Groups have no home of their own: the list is in Settings, the activity is in Feed.

## 3. What other streak apps do (research, Casper)

| App | How |
|---|---|
| Duolingo | Streak screen has a **Personal \| Friends** switch; each friend streak is its own item (max 5 people). |
| Habitify | Group habits live in separate **Circles** (joined by invite link), apart from the personal list. |
| Habitica | The **Party** is separate from personal tasks. |
| Streaks | Personal only. |

None of them nests personal habits inside a group. All keep "mine" and "ours" in different places.

## 4. Options

Common rule for options 1, 3 and 4: **Personal = my own habits that are not in any group**. A habit linked to a group shows
only under Groups. **No schema or sync change**: the link (`member.habitID`) stays; screens filter by it. There ARE behaviour
changes in the create and join paths (see 10.1).

### Option 1: Today = personal only, new **Groups** tab (4 tabs)
- Today: personal habits only (hero from personal habits).
- Groups tab: one card per group -> group page (together number, members, check-in, Edit my habit, group feed).
- Feed tab stays (all groups), or folds into Groups (each group page has its own feed); see 6.
- Settings > Shared streaks moves into the Groups tab.
- Screens touched: RootView tabs, TodayView/TodayViewModel (filter), new GroupsView (list), SharedStreakDetailView (add its
  feed), HabitDetailView (remove Invite friends), Settings (remove list). Effort: **2 builds**.

### Option 2: one Group page that also holds your own habits (Christine's idea A)
- Each group page lists the group's habit plus "your habits" inside it.
- Personal habits not in any group would need a pretend "Just me" group.
- Breaks the rule every app above follows; a habit in two groups has no single home. Effort: **3+ builds**, high risk.
  **Not recommended.**

### Option 3: Today with a **Personal | Groups** switch (Casper's preferred, close to Duolingo)
- Today keeps one tab. A segmented switch at the top: **Personal** (own habits, never shared) and **Groups** (one card per
  group -> group page with members, feed, own sleep time edit).
- **New group streak** button in Groups replaces "Invite friends" on a personal habit. It makes a new habit for the group
  (name, emoji, schedule; for a sleep goal the person sets their own bedtime) and opens the invite.
- Joining a group by link creates or links a habit that lives under Groups.
- Hero: the switch also switches the hero (my best personal streak, or the best Together number).
- Screens touched: TodayView (switch + two lists), TodayViewModel (split), group card (new, small), HabitDetailView (remove
  Invite friends), a "New group streak" sheet (reuses the editor + invite flow), Settings list stays as a backup.
  Effort: **2 builds**.

### Option 4 (Christine's idea B): personal on Home, groups in the Feed tab
- Today = personal only; Feed tab is renamed **Groups** and starts with group cards above the feed.
- Cheapest (1-2 builds), but the feed and the group list compete for one screen.

## 5. Comparison

| | 1 Groups tab | 2 Nested | 3 Switch on Today | 4 Groups in Feed |
|---|---|---|---|---|
| Clear "mine vs ours" | yes | no | yes | yes |
| Taps to a group | 1 | 1 | 2 (switch, card) | 1 |
| Tabs | 4 | 3 | 3 | 3 |
| Builds (after review) | 3 | 4+ | 3 | 2 |
| Risk to 0.1 | medium | high | medium | low-medium |
| Schema / sync change | none | none | none | none |
| Matches other apps | Habitify / Habitica | none | Duolingo | partly |

## 6. Recommendation

**Option 3: Personal | Groups switch on Today** (Casper's layout), with two choices from Option 1 folded in:
- the group page gets its own feed (members, check-ins, likes, comments for that group); the Feed tab stays for "all groups"
  until we see if anyone still uses it;
- **New group streak** in Groups replaces "Invite friends" on a personal habit, so a private habit never becomes public by
  surprise.

Timing: about 3 builds with medium risk (section 10), so do it **right after the current TestFlight round**, not squeezed
into the 0.1 submit, unless Christine wants it in 0.1.

Why: it fixes all four confusions with the fewest new places (no 4th tab), keeps the launch screen the same for
personal-only users, follows Duolingo's proven pattern, and touches screens we already test. **Second choice: Option 1**
(separate Groups tab) if Christine wants groups one tap away.

## 7. Migration (no data change)

- Existing habits linked to a group move from the Personal list to the Groups list. Their history and personal streak number
  are kept and shown on the group page ("Your streak").
- A person whose only habit is shared sees an empty Personal list with "Add a habit" and a hint "Your group habits are under
  Groups". The switch starts on Groups when they have no personal habit.
- Old builds keep working: nothing about records, keys or day keys changes.
- "Invite friends" from an existing personal habit: removed for new invites. An already-shared habit stays shared.

## 8. Already built that fits this

Build 140 adds **Edit my habit** on the shared streak page and shows the days locked with the reason. Both carry over to
the group page in Options 1 and 3 unchanged, so that work is not thrown away.

## 9. Open questions for Christine

1. Option 3 (switch on Today) or Option 1 (Groups tab)?
2. Keep the all-groups Feed tab, or only a feed inside each group page?
3. Should a habit be allowed in more than one group (today: one group per habit)?

## 10. Review: what the first draft missed (applied)

1. **Create and join paths change.** "New group streak" needs a new "make a habit, then share it" step; if sharing fails, the
   new habit must be removed (no orphan in Personal). The join sheet today offers "A new habit" or an existing personal
   habit: keep both, and say "This habit moves to Groups" when an existing one is picked.
2. **Items with no habit** (habit deleted, not linked yet, join request waiting): the needs-you banner shows on both switch
   positions and opens Groups.
3. **Hero and counts per mode:** Personal = best personal streak, counts and the all-done fire from personal habits only.
   Groups = best Together number (new hero case), counts from groups. Effort raised.
4. **Global things stay global:** streak saves row, the missed-day sheet ("did you forget?"), History and breaks cover all
   habits. The missed-day sheet names the group when it is about a group habit. Breaks for a group habit are planned from
   the group page (Edit my habit area).
5. **Keep "Invite more"** on a group page. Only the "Invite friends" that turns a PERSONAL habit into a group goes away;
   the empty state says "Start a group streak" instead.
6. **Routing:** join links, accepted invites, join-request pushes and activity notifications must open Groups (Option 3:
   set the switch; Option 1: the new tab index, and the saved tab index guard moves Settings from 2 to 3).
7. **UI tests:** about 10 UI tests and seeds (`shared`, `needs`, tab indices, hero text) need updates. Counted in the builds.
8. **Migration sheet** for old people-groups: copy that mentions Today is checked; nothing changes on sync.
9. **Per-group feed is new work.** First build keeps the Feed tab with its group pills; the group page links to its filtered
   Feed. A real feed inside the group page comes later.
10. **Option 1 isolates better** (Today logic barely changes except the filter; tab index shift instead). Option 3 keeps 3
    tabs and one launch screen. Both are about 3 builds; the recommendation stays Option 3 because it is the smallest change
    for personal-only users and matches Duolingo, with Option 1 as the fallback.

## 11. Mockups

Sketches as SVG (open in Safari; not app screenshots; no code was changed): `/Users/zhouchrs/workplace/iphoneApp/shots-design/`
- `opt3-personal.svg`, `opt3-groups.svg` (Option 3: switch on Today)
- `opt1-today.svg`, `opt1-groups-tab.svg` (Option 1: Groups tab)

## 12. Decision

- **Option 3: Personal | Groups switch on Today**, with the review fixes in section 10. Start after the build-140 phone round.
- Plus a **Nudge** button on the group page (section 13).

## 13. Nudge (remind a friend who has not checked in today)

What the person sees:
- On the group page, a member row that is not done today (and not on a break, and still in the group) has a small **Nudge**
  button. After a tap it reads "Nudged" until tomorrow.
- The friend gets "Mia nudged you: Read Together" (zh: “Mia 提醒你：Read Together”). Tapping it opens that group.

Rules (same as our notification design):
- At most **one nudge per sender per friend per day**; never to myself, a hidden person, someone done today, on a break or
  who left. Nothing while the friend's app is in front (the group page shows it instead).
- New Settings switch **"Nudges from friends"** (default on), next to the three notification switches.
- How it travels: no new record type and **no CloudKit schema change**. The nudge goes inside my existing sealed likes record
  (`ReactionsPayload` gets an optional `nudges: [userID: day]`), so the existing likes subscription wakes the friend's phone
  and their phone makes a local notification from what it already opened. Old builds ignore the extra field (Codable skips
  unknown keys), so they simply get no nudge.
- Privacy: like the like and comment alerts, the text is made on the friend's phone from sealed data; the developer and
  Apple see no names. Privacy page: one more line under Notifications (draft only, Christine publishes):
  "A friend in your shared streak can send you a reminder. It shows their name and the streak name, is made on your phone,
  and can be switched off in Settings."
- Not in Activity (like new-post alerts), so the bell count does not grow.
- Effort: about 1 build inside the Option 3 work. Tests: the daily limit, the skip rules, the switch, old-payload decoding.

## 14. The 3 open questions, with my defaults

1. **Option 3 or Option 1?** Decided: Option 3.
2. **Keep the all-groups Feed tab?** Default: **keep it** for the first build (it already has group filter pills). The group
   page links to its own filtered Feed. Decide later from use.
3. **A habit in more than one group?** Default: **no, one group per habit** (as today). "New group streak" makes a new
   habit for each group, so a person can still be in several groups. Keeps streak math, saves and finality simple.

## 15. Implementation plan (build 141)

- `TodayViewModel` gets a `Mode` (personal, groups). Personal = habits with no group link; Groups = habits linked to a
  group. Cards, counts, the hero and the all-done fire use the mode's habits. (First build: the Groups hero is my best
  group-habit streak; a Together-number hero is a later step.) The needs-you banner shows in both modes.
- `TodayView`: a segmented Personal | Groups picker under the sheet title (`@AppStorage("todayMode")`). Default Groups when
  I have no personal habit but a group. Groups shows a **New group streak** button (opens the new-habit editor with
  "share" pre-set, which already creates the habit and its group on Save) and a paste-invite button.
  Opening a group from a link or push sets the mode to Groups.
- Habit page: "Invite friends" for a personal habit goes; "Shared with N / Invite more" stays for a group habit.
  The Today long-press "Invite friends" goes. Empty state says "Start a group streak in Groups".
- Nudge: `ReactionsPayload.nudges: [userID: LocalDay]?` (optional, old builds ignore it). My nudges live in
  `PublicShare.myNudges` (optional in the file). Received nudges are kept in memory (`nudgeCache`, like comments).
  `ActivityEvent.Kind.nudge` goes through `ActivityNotifier.plan` with a new `NotifySwitches.nudges` switch ("Nudges from
  friends", default on). Group page: a Nudge button on each other member's row who is active, not met today, not hidden,
  and not already nudged by me today.
- Tests: mode split + default mode, nudge rules (who can be nudged, once a day), payload decoding without nudges, notifier
  with the nudge switch. UI: demo seed screenshots of both modes; existing Today/Feed/HabitEditor UI suites.

---

# Revision 2 (Christine's model, 2026-12-11). This part replaces sections 4-7 and 12-15 where they disagree.

Status: **design only, not built.** Option 3 (Personal | Groups on Today) and the nudge stay. What changed is the group
rule: one shared habit, a target for each person, a streak for each person, and one group streak by majority.

## R1. Mental model and words

| Word (EN / zh) | Meaning |
|---|---|
| **Personal habit** / 个人习惯 | A habit I do alone. Never shown to anyone. Lives under Personal. |
| **Shared habit** / 共享习惯 | One habit done by a group of people, e.g. "Sleep Early". Lives under Groups. Each shared habit has exactly one group. |
| **Group** / 小组 | The people in one shared habit. No Pair/Family/Circle kinds. |
| **My target** / 我的目标 | What counts as success for me in this shared habit (bedtime 11:00 PM, 3 times a week, ...). Mine only. |
| **My streak** / 我的连续 | My own run in this shared habit. Only my misses break it. |
| **Group streak** / 小组连续 | The group's run: a period counts when at least half of the active people met their own target. |

In the app the words stay "Shared streak" / 共享打卡 for the group's thing (UI word in build 140) and "Group streak" /
小组连续 for its number. "Owner" / 创建者 stays.

Example: "Sleep Early" with me (11:00 PM), my girlfriend (11:00 PM), mom (10:30 PM), dad (10:30 PM). Same habit and
days. Each phone checks its own bedtime. Group of 4 needs 2 a night.

## R2. Flows

**Create** (Today > Groups > New shared habit): a NEW habit is made (name, emoji, schedule; for sleep my bedtime) and
its group with me as owner, then "Invite people" opens. A personal habit is never turned into a shared one
(build 141 code already removes "Invite friends" from personal habits).

**Join** (invite link > Ask to join > owner says Yes): the joiner makes their own habit for it (default) or links an
existing personal habit that has the same schedule; the sheet says "This habit moves to Groups". The joiner sets their
own target in the join sheet (sleep: bedtime and wake; count goals: times per period). Existing invite, request, answer
and migration flows are kept.

**Participate:** I check in on my own habit as today. My result counts for my streak and, through the group rule, for
the group streak. I can change my target any time from "Edit my habit" (build 140).

One person can be in many shared habits.

## R3. Navigation and screens

- **Today > Personal:** only personal habits; hero = best personal streak; counts, all-done fire and at-risk from
  personal habits.
- **Today > Groups:** one card per shared habit: emoji and name, **Group streak N** (labelled), people count, today's
  group progress ("2 of 4 done, needs 2"). My own check-in button stays on the card. Tap opens the shared habit page.
  Hero = best group streak (labelled "group streak"). "New shared habit" button at the end.
- **Shared habit page**, two blocks, always labelled:
  - **MY PROGRESS** (first, larger): my streak, my best, my target ("Bedtime 11:00 PM" / "3 times a week"), today's
    check-in button and status, Edit my habit.
  - **GROUP PROGRESS:** group streak and best, "3 of 4 done today, needs 2", member list (name, own target, done / not
    yet / on a break / joining, their streak), Nudge for anyone not done, Invite more (owner), group feed link, past
    periods.
- Never two bare numbers: every number says "my streak" or "group streak".
- Feed tab, likes, comments, notifications, Settings switches, privacy: unchanged (section 13 nudge kept).

## R4. Streak rules

**My streak (individual).** Computed only from MY results on MY habit with MY target, exactly as a personal habit is
today (`current(habit:)`, saves, breaks, missed-day prompt). Nobody else's result can change it. Others see my number
through the `FeedMarks` (cur/best) I already publish.

**Group streak.** Per period of the shared schedule (day, week, ...):
1. **Active people** = members who belong to the period (today's `activeFrom`: daily-type goals from the first day on or
   after the join day; week/month goals from the period that contains the join day) minus people on a break for the whole
   period, people who left during it, and quiet people. The set is **settled at finality**, like today: a break approved
   late, a late heartbeat or a late sync can still change it until the period is final; after that nothing changes.
2. **Needed** = ceil(active / 2): 2->1, 3->2, 4->2, 5->3, 6->3.
3. **Met** = active people who met their OWN target for that period.
4. Met >= needed: the period **succeeds** and the group streak +1. Met < needed at the deadline: the period **breaks**
   and the group streak goes to 0. Individual streaks are untouched either way. Before finality a "met" is provisional
   (an undo can still flip it); success is final at the end of the period, a break at the deadline (as today).
5. Fewer than 2 people belong: **waiting** (nobody joined yet). At least 2 belong but fewer than 2 are active (breaks,
   quiet): **paused** (neither counts nor breaks). Both as today.
6. The group streak is counted from the owner's period ledger (write-once), never from the lowest individual streak.

Behaviour in detail:
- **First successful period:** the first period with >= 2 active people that meets the threshold makes the group streak 1.
- **At risk:** while the period is open and met < needed, the card says "Needs N more today" (or "this week"); from 18:00
  (and until 04:00) it turns orange like a personal habit at risk.
- **Missed threshold:** at the deadline the period breaks; the card shows "Group streak lost" for that day; best stays.
- **Deadline / finality:** unchanged: midnight end of the period + 36 h in each member's zone (late taps count), spread
  capped at 14 h. The owner's ledger is the authority.
- **Breaks:** a member on a break for the whole period is not active (lowers the denominator). A break for part of a
  week lowers that member's own target for the week (today's rule), and they stay active.
- **Joining:** today's `activeFrom` (daily-type: from the join day; a week/month goal: the current week/month counts, with
  the full target). Never changes a final period.
- **Leaving:** today's rule: a member who leaves during a period is out of that period and later ones (no penalty). (D4.)
- **Two people:** needs 1, so one person can carry a 2-person group. (D9.)
- **One active participant left:** paused (section 5); the group streak is kept, not broken, until someone joins.
- **Quiet members** (no sign of life for 3 days): today they stop counting. Kept: a quiet member is not active for the
  period (see decision D5).

**Target changes.** A change takes effect from the **next period start** (tomorrow for a daily habit, next week for a
weekly one). The current and past periods keep the old target. Each person changes only their own.

## R5. Edge cases

| Case | Result |
|---|---|
| 4 people, 3 done | group continues; the 4th person's streak breaks (only theirs) |
| 4 people, 1 done | group breaks; the done person's streak continues |
| Someone on a full-day break | not active that day: 3 active, needs 2 |
| Someone joins on Wednesday (weekly goal) | active this week with the full target (today's rule) |
| 4 people, 2 quiet for 3 days | 2 active, needs 1 |
| 2 people, 1 done every day | group continues (needs 1) |
| Owner leaves | hand-off to the oldest member (today's rule); group streak continues |
| Sleep night fails later (Screen Time) | that member's result flips to missed before finality; after finality nothing changes |
| A member's phone never syncs | missing = not met until the 36 h grace ends, then final; if the group still has the majority it continues |
| Target raised mid-week | applies from next week |
| Old-build member, new owner | the streak is read-only on their phone ("Update the app", the existing `unsupported` path); they cannot check in from the group page, but check-ins on their habit are still published and count |
| New member, old owner | the old owner's ledger stays "everyone must"; only the owner's phone can switch the rule |
| Hand-off to an old-build successor | blocked: the successor must be on the new build, or the old build keeps `ruleRaw` as written |

## R6. Data model and migration

Reused as-is (no CloudKit schema change):
- `SharedStreak` + `SharedStreakGoal` (name, emoji, schedule, startDay, firstWeekday) = the shared habit metadata.
- `SharedStreakMember.habitID` = my habit config for it; `DayResult` per member per day = per-participant results.
- Owner ledger (`ownerLedger`, write-once runs), finality, breaks, saves, FeedMarks (cur/best).

New, all inside existing sealed payloads (optional fields, old builds ignore them):
- **Rule by period:** `ruleChanges: [{from, rule}]` in the goal (hub `SharedGoalPayload` and `SharedStreakGoal`); `isMet`
  takes the rule in force at the period start. The goal-level `rule` string is written as `"majority"` once a change
  exists, so an old build's `goal()` marks the streak `unsupported` ("Update the app") instead of judging it the old way.
  `PublicStreakSync.apply` must copy `rule`, `ruleRaw` and `ruleChanges` to members (today it copies only name, emoji,
  target changes, end).
- **Per-member target:** `MemberPayload.target: [TargetChange]?` (from + target), published by each member for their own
  habit. Readers accept a change only if `from` is after the last final period of the owner ledger, and clamp it to
  `Schedule.maxTimes`. The owner's `goal.targetChanges` becomes the suggestion and the fallback. Daily and sleep habits
  have target 1 per day (a sleep night counts when the member's own night settles as passed).
- `SharedStreakMember` gets the parsed target list (local only) so `progress`, `state` and the UI read it per member.
- `StreakLinkPayload` unchanged.

Migration:
- **Build 140 testers, in plain words:** today one person's miss breaks the shared streak. After the update, an
  existing group keeps "everyone must do it" until its owner turns on "Half is enough" (an owner action, D1); from the
  next period the group continues when at least half did it. For a 2-person group that means "either one". The current
  group streak number and past periods carry over unchanged.
  - Owner and members still on build 140: nothing changes.
  - Owner updated, switch turned on: majority from the next period.
  - A member still on build 140 after the switch: that streak becomes read-only with "Update the app".
- No data is moved or re-bucketed. Personal streak numbers of linked habits keep their history.

## R7. What conflicts with the current code

| Current behaviour | Conflict | Kind |
|---|---|---|
| `SharedStreakRules.isMet(.allActive)`: every counted member must meet the target | group needs only half | business logic |
| Group target from the owner (`goal.targetChanges`) applies to everyone | each member has their own target | business logic + data (member payload) |
| Today card shows my streak AND "Together: N" with no label hierarchy | must say my streak vs group streak, mine prominent | UI |
| Shared page: "Your streak" + "Together" mixed; member rows show done/target only | two blocks MY / GROUP; member rows show own target and streak | UI |
| `isCompatible` requires the same schedule; the owner's target counts for all | schedule stays shared (fine); target is per member | business logic |
| Ledger fold counts a period "met" only when all counted met | majority | business logic |
| `needsSection` / needs-you banner wording ("Nobody has joined X yet") | still fine | reusable |
| Finality midnight + 36 h, 14 h spread, write-once owner ledger | kept as-is | reusable |
| Quiet-member exclusion, minCounted = 2 | kept (D5) | reusable |
| Notifications: "Read done for everyone today" banner (SharedCompletionBanner) | must mean "the group made it today" (majority) | UI text |

## R8. Implementation plan (after approval)

Reusable as-is: invites, join requests, answers, migration, Feed, likes, comments, photos, finality, ledger storage,
breaks, saves, FeedMarks, Edit my habit (build 140), build-141 Personal | Groups split and nudge code (uncommitted, see
R9), `DayClock`.

UI changes:
- Groups card: group streak (labelled), "N of M done, needs K", my check-in.
- Shared page: MY PROGRESS / GROUP PROGRESS blocks; member rows with target and streak; Nudge (exists).
- Join sheet: "My target" step; "New shared habit" wording.
- Groups hero = best group streak (new hero case).

Business logic:
- `SharedStreakRules`: `.majority` in `isMet` (`met >= ceil(active/2)`) using the rule in force at the period start;
  per-member targets in `progress()` (fallback: the goal target).
- Hub: `ruleChanges` in `SharedGoalPayload`, copied by `apply`; `goal()` keeps marking an unknown rule `unsupported`.
- Owner-only "Half is enough" switch for an existing group (new groups start on majority); owner hand-off refuses an
  old-build successor.
- Target change takes effect at the next period start (stamp `from` = next period start).

Data / sync:
- `MemberPayload.target` (optional), `SharedStreakRule.majority`. No record types, no indexes, no CloudKit schema change.

Tests: majority table (2-6 people), freeze on join/leave mid-period, full-period break lowers the denominator,
one-active pause, target change next period, mixed old/new rule, old payload without `target`, individual streak never
moved by others, UI: Groups card labels and the two blocks on the demo seed.

Effort: about 3 builds (logic + data 1, UI 1, tests and polish 1).

## R9. Where the code stands

- Committed on master: up to `1a1bb43` (build 140): Edit my habit, locked Repeat row with the reason, demo seed.
- **Uncommitted in the worktree (build-141 work, not reviewed, left as is):** Personal | Groups switch on Today
  (`TodayView`, `TodayViewModel`), "New group streak" (editor `startShared`), "Invite friends" removed from personal
  habits, nudge (`ReactionsPayload.nudges`, `PublicShare.myNudges`, group-page button, notifier, Settings switch,
  notification routing), demo seed nudges, `GroupsSplitTests` (118 unit tests passed in the touched suites),
  `TodaySwitchUITests`. Two UI tests still fail (`SharedEditUITests` and `TodayUITests.testPlanEditAndCancelABreak`
  look for shared habits under Personal). This work fits Revision 2 (the split, create flow and nudge stay); only the
  group rule and the two-level page are new.

## R10. Decisions for Christine (my default in bold)

1. D1. Existing groups (build 140): **the owner turns on "Half is enough" (not automatic)**; it applies from the next
   period. New groups start on majority. Old-build members see "Update the app" for that streak.
2. D2. Target change takes effect **at the next period start** (not today).
3. D3. One active participant left: **paused** (keeps the group streak, does not count or break).
4. D4. Someone leaves mid-period: **out of that period, no penalty** (today's rule).
5. D5. Quiet members (no sign of life for 3 days): **not active** for the period (so a phone that stopped syncing does
   not drag the group down).
6. D6. A partial break inside a week: **lowers that member's own weekly target**, they stay active.
7. D7. Can a member's target be easier than the group's suggestion (e.g. 2x instead of 3x a week)? **Yes, each sets their
   own; the page shows each target.**
8. D8. Group card hero on Groups: **best group streak**, labelled.
9. D9. A 2-person group needs 1 (one person can carry it): **accept** (it follows ceil(n/2); the page shows who did it).
   *Superseded by Revision 3: strict majority, a pair needs both.*
10. D10. A weekly joiner mid-week counts this week with the full target: **keep today's rule** (simple, and they can set an
    easier own target).

## R11. Review applied (read-only reviewer, Revision 2)

Rule switch per period needs `ruleChanges` and `apply` must copy the rule; the old-build safe path is `unsupported`;
per-member targets need a reader-side guard against changing final periods; "frozen" means settled at finality (as
today); leaving keeps today's rule; weekly joiners count this week; 2-person groups need 1; provisional success can flip
until final; mixed-version cases (old owner, old successor) written down; build-140 tester impact spelled out.

---

# Revision 3 (Christine's answers, 2026-12-11). Final rules. Where R1-R11 differ, this part wins.

Status: **design only, no code.** All ten decisions are answered (D9 confirmed: strict majority).

## R4 (final). Streak rules

**My streak** is unchanged from R4: only my own results on my own habit, with my own target.

**The group rule** is one rule case, `majority`, that bundles everything below. Periods before the switch keep the old
`allActive` rule, so history never changes.

1. **Participant set, frozen at the period start.** A member is in period P when:
   - their join day (their own local day) is on or before P's first day (D10: a member who joins during a period counts from
     the next whole period: tomorrow for a daily habit, next week for a weekly one). Someone who left and rejoined is a new
     membership and counts from the next whole period after the rejoin;
   - they had not left before P started (D4: someone who leaves during P stays in P);
   - they have no approved break covering ALL of P (D5/D6).
   Quiet members are never left out (D5): not checking in is a miss.
   Joins and leaves are frozen at the period start. Breaks are the one exception (N2): an approved full-period break can
   still shrink the set until the period is final. Inputs every phone already has: join day, left day, exceptions with their
   state and approval, results, owner ledger. Nothing new is stored.
2. **Needed** = `minimumRequired(n)`, one named function (D9, confirmed): **strict majority, floor(n/2) + 1**.

   | People in the period | 1 | 2 | 3 | 4 | 5 | 6 |
   |---|---|---|---|---|---|---|
   | Needed (floor(n/2)+1) | paused | 2 | 2 | 3 | 3 | 4 |

   Christine's "Sleep Early" (4 people, 3 did it) passes: needed 3.

3. **Met** = members of the set who met THEIR OWN target for P (see target changes below).
4. Met >= needed: the period **succeeds** (group streak +1). Met < needed at the deadline: the period **breaks** (group
   streak 0). Individual streaks are never touched.
5. **Fewer than 2 in the set** (one active member, or nobody): **paused** (D3), neither counts nor breaks.
6. **Finality** unchanged: midnight end of the period + 36 h in each member's zone, 14 h spread cap, the owner's
   write-once ledger is the authority. A success before the end is provisional (an undo can still flip it).
7. Display (D8): **Group streak: current** first, **best** second; my streak stays the biggest number on the page.

**A leaver in the period they leave** (D4): they stay in that period's set. Their results until they left count; if they
had not met their full target by then, it is a miss for that period (weekly goals too: no pro-rating). An owner's removal
works the same way. Their results stay readable for that period (already published), so the owner's ledger can finish it.
From the next period they are gone.

**Breaks** (D6): an approved break covering the whole period takes the member out of that period's set. A break for part
of a week lowers that member's own target for the week by the excused days (at least 1), and they stay in the set.
A full-period break approved after the period started still counts if it is approved before the period is final
(decision N2).

**Target changes apply immediately** (D2, D7): each member sets and changes only their own target.
- A change never reaches a period that has ENDED (final or still in its 36 h grace). Each change carries `from` = the
  member's local day of the change; it applies to the period containing that day and later ones. A change that syncs late
  gives the same result on every phone, because it is placed by its own day, not by when it arrived.
- The open period uses the new target **only if the member has not met the old one yet** (N5). Once met, a change applies
  from the next period: a raise cannot un-meet a period and a lower cannot rescue one after the fact.
  Example: "3 a week" lowered to "2 a week" on Thursday with 1 done: this week needs 2.
- **Same-day rule:** a change made today applies to today when today's result is not settled yet. If today is already
  settled (a sleep night that already settled, a count goal whose period is final), the change applies from the next day.
- **Sleep:** a bedtime or wake change applies to tonight only if it is made before tonight's bedtime window starts and
  before "Going to bed" is tapped; otherwise from tomorrow night (stops "move the bedtime after the fact"). (Decision N1.)

**Joining in the middle** (D10): the joiner's group participation starts with the next full period, which changes today's
same-day join rule for groups. In the partial period their own habit works normally: a check-in counts for **their own
streak** (a new habit starts at 1, a linked habit continues), but not for the group.

## R5 (final). Edge cases

| Case (strict majority) | Result |
|---|---|
| 4 people, 3 done | needs 3: group continues; the 4th person's own streak breaks |
| 4 people, 2 done | needs 3: group breaks; the 2 who did it keep their streaks |
| 2 people, 1 done | needs 2: group breaks (same as today for pairs) |
| 3 people (daily), 1 on a full-period break, 2 done | set of 2, needs 2: group continues |
| Weekly goal, 1 day off on a break | that member's target for the week drops by 1 (at least 1); still in the set |
| Owner removes someone mid-period | same as leaving: counts in that period, gone from the next |
| Leaves and rejoins | new membership: counts from the next whole period |
| Two members in zones far apart | each day is that member's local day; finality uses each member's zone (14 h spread cap) |
| 3 people, 1 quiet for a week | still in the set: a miss every day |
| Joins Wednesday, weekly goal | counts from next week; their check-ins this week count for their own streak only |
| Joins today, daily goal | counts from tomorrow |
| Leaves today, had not checked in | today is a miss for them in the group; gone from tomorrow |
| Only 1 left in the set | paused; group streak kept |
| Owner leaves | hand-off to the oldest member (must be on the new build) |
| Target lowered mid-week | this week judged on the new target; last week unchanged |
| Bedtime changed after "Going to bed" | applies from tomorrow night |
| A phone never syncs | missing = not met until the 36 h grace ends, then final |
| Old-build member after the switch | streak is read-only "Update the app" on their phone; their published check-ins still count, judged on the goal target (they publish no own target) |

## R6 (final). Data model and migration

All new fields are optional inside existing sealed payloads; **no CloudKit schema change**.
- `SharedGoalPayload` / `SharedStreakGoal`: `ruleChanges: [{from: LocalDay, rule: String}]`; the goal-level `rule` string
  becomes `"majority"` once switched, so an old build's `goal()` marks the streak `unsupported` (read-only, "Update the
  app"). `PublicStreakSync.apply` copies `rule`, `ruleRaw`, `ruleChanges` to members.
- `MemberPayload.target: [{from: LocalDay, target: Int}]?` per member (immediate changes: `from` = the day of the change).
  Readers drop entries that would touch a final period and clamp to `Schedule.maxTimes`. Fallback: the goal target.
- Sleep settings stay on the member's phone (never published); their night's settled result is what counts.
- No snapshot of the participant set is stored: it follows from join day, left day and breaks (R4.1).

**Auto-migration (D1):** when the owner's phone runs the new build, it adds `{from: next period start, rule: majority}`
to every group it owns (the next period start in the owner's zone; never a started or final period; readers ignore an
entry that is) and republishes the hub. The goal-level `rule` string stays `"allActive"` until `from` arrives, so build-140
members keep working normally until then; from that day the owner's phone writes `"majority"` and their copy becomes
read-only ("Update the app"). An owner who opens the app days later switches later; an owner who never updates keeps the
old rule (N4); members cannot switch it.

## R7 (final, additions). Conflicts with the current code

| Current | New | Kind |
|---|---|---|
| `isMet(.allActive)`: every counted member must meet | `minimumRequired(n)` of the period's set | business logic |
| Quiet members excluded (`isQuiet`) | never excluded under `majority` | business logic |
| Leaver is out of the period they leave (`state()` `.left` when `leftDay <= p.end`) | stays in that period | business logic |
| Daily-goal joiner counts from the join day; weekly from the current week (`activeFrom`) | next full period | business logic |
| One group-wide target (`goal.targetChanges`) | per-member target, immediate | business logic + member payload |
| Owner target edits effective from a period start | member edits immediate, final periods frozen | business logic |
| Ledger fold | same, with the rule in force per period | business logic |
| Finality, spread cap, owner ledger, hand-off | unchanged (hand-off checks the successor's build) | reusable |

## R8 (final). Plan and tests

Reusable as-is: invites, requests, answers, Feed, likes, comments, photos, finality, ledger, breaks, saves, FeedMarks,
Edit my habit (build 140), build-141 Personal | Groups split, "New group streak" and nudge (uncommitted).

Business logic (`SharedStreakRules`, `SharedStreakPeriods`): `minimumRequired(n)`; rule per period from `ruleChanges`;
the `majority` participant set (next-full-period join, leaver stays, no quiet exclusion, full-period break out);
per-member targets with the final-period guard; sleep same-day rule.
Data: `ruleChanges`, `MemberPayload.target`, `apply` copying, auto-migration on the owner's phone, hand-off guard.
UI: Groups card (group streak current/best, "3 of 4 done, needs 3"), shared page MY / GROUP blocks, member rows with
target and status, "My target" in the join sheet and Edit my habit, "Counts from tomorrow / next week" note for a new
joiner.

Tests:
- `minimumRequired` for n = 1-6 (paused, 2, 2, 3, 3, 4); Sleep Early 3 of 4 passes, 2 of 4 breaks.
- Set frozen at period start: joiner mid-period not counted; leaver counted with a miss; full-period break out; partial
  break lowers the target; quiet member counted as a miss.
- Rule per period: a period before the switch judged `allActive`, after it `majority`; old payload without `ruleChanges`.
- Target: change mid-week applies to this week; a change never alters a final period; same-day rules (count goal, sleep
  before and after "Going to bed").
- One-member and zero-member sets paused; 2-person strict majority needs both.
- Mixed builds: old member sees `unsupported`; old owner keeps `allActive`; hand-off to an old build refused.
- Individual streak never changed by another member's result.
- UI on the demo seed: Groups card labels, MY / GROUP blocks, current-then-best order.

More tests (review of Revision 3):
- Raise after met and lower after met (both from the next period); lower before met applies now; a change dated in an ended
  but not final period is ignored; a late-synced change gives the same result on every phone.
- A full-period break approved after the start shrinks the set and can flip a provisional result; the "at least 1" floor
  for a break-lowered target; `Schedule.maxTimes` clamp.
- Weekly leaver judged on the full target; owner removal; leave and rejoin.
- Migration: owner offline for days, owner of two groups with different periods, `from` in the past ignored, goal-level
  `rule` stays `allActive` until `from`.
- Members in far-apart zones: same verdict on every phone, with and without the owner ledger.

Effort: about 3 builds.

## What changes for build 140 testers

| Situation | What they see |
|---|---|
| Owner and members still on build 140 | nothing changes |
| Owner updates | from the next period the group uses the new rule; the current group streak number and past periods stay |
| Member still on build 140 after that | that streak is read-only with "Update the app"; check-ins on their own habit still count |
| Pairs (2 people) | both must still do it (same as today) |
| Groups with a friend who stopped opening the app | that friend now counts as a miss (today they were left out after 3 quiet days): such groups break more often until the owner removes them |
| Someone who joins | counts from the next day or week, not the same day |

## R10 (final). Decisions

| # | Answer (Christine) |
|---|---|
| D1 | Existing groups auto-migrate to `majority` from the next period once the owner's phone updates |
| D2 | Own target changes apply immediately; final history never changes (same-day rule above) |
| D3 | One active member: paused |
| D4 | Set frozen at period start; a leaver counts in the period they leave |
| D5 | Quiet members are never excluded; only leaving or an approved full-period break removes someone |
| D6 | Partial break lowers the member's target for that period; full-period break removes them from it |
| D7 | Each member chooses their own target |
| D8 | Group streak: current first, best second |
| D9 | Strict majority: `minimumRequired(n) = floor(n/2) + 1` (2->2, 3->2, 4->3, 5->3, 6->4) |
| D10 | A mid-period joiner counts from the next full period |

New decisions (my default in bold):
- **N1.** Sleep bedtime change on the same day: **applies to tonight only before the bedtime window starts and before
  "Going to bed"; otherwise from tomorrow.**
- **N2.** A full-period break approved after the period started: **still removes the member if approved before the period
  is final** (sick on the day).
- **N3.** A quiet friend now counts as a miss: **show a gentle line to the owner after 3 quiet days: "Kai has not checked
  in for 3 days. Nudge or remove?"** (reuses Nudge and Remove, no new scope).
- **N4.** An owner who never updates from build 140: **the group stays on the old rule**; members cannot switch it.
- **N5.** A target change in a period the member already met: **applies from the next period** (so nobody can un-meet or
  rescue a period after the fact; before meeting, the change applies at once as D2 says).
- **N6.** A leaver on a weekly goal: **judged on the full weekly target** (no pro-rating), so leaving before meeting it is a
  miss for that week, as D4 says.

## R12. Review of Revision 3 (applied)

Raise/lower after met (N5), changes never reach ended periods and are placed by their own day, breaks are the only thing
that can shrink a started period's set (N2), weekly leavers judged on the full target (N6), owner removal = leaving,
rejoin = new membership, migration keeps the old goal-level rule until `from` so build-140 members lock only on that day,
precise join-day wording, edge-table fixes, more tests.
