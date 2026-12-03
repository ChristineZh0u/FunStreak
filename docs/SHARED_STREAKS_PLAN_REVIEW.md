# Review: SHARED_STREAKS_PLAN.md

Read against `Schedule.swift`, `GroupStreakRules.swift` and `SHARING_PLAN.md` (D10/D11, 20-member cap). Not built or run. Items marked [code] were checked in source; the rest are plan-level reasoning.

## Blockers

1. **Blocker, §3.1 vs M5 (compile order).** The new rules use `GroupStreakRules.Key`, `GroupStreakRules.index` and `ResultMerge`. M5 deletes `GroupStreakRules`. [code: all three live in that file.]
   Fix: add an M0 step. Move `Key`, `index`, `ResultMerge` and the 36 h / 3-day constants into a neutral file (`ResultIndex.swift`). Port the `GroupStreakRulesTests` cases for finality and inactivity to the new rules before deleting the old file.

2. **Blocker, §5.2 / §3.1 `extendLedger` (write-once vs late data).** The ledger is write-once, but a period result can change after it is written. A late streak save or break, a late result from a slow phone, or an undone check-in can all do it. The plan says the owner's `periodRecord` wins on conflict (§6). That means the local ledger is overridable, not write-once.
   Fix: state two layers. The local ledger is a cache. The owner's `periodRecord` is the authority and replaces a local entry. Add a rule that a save or break may only be applied to a period that is not yet final, or must be applied before final. Add tests for a late save and for owner override.

3. **Blocker, §3 `SharedStreakMember` and Q7.** The model has one `joinDay` and one `leftDay`. Q7 (rejoin as a new membership) cannot be stored: a rejoin overwrites the history of the first stay and changes how old periods judge the person.
   Fix: either give a rejoiner a fresh `memberID` and keep the old row as `left`, or store `stints: [(joinDay, leftDay?)]`. The fresh row is simpler and keeps `activeFrom` as is. The card must then show one person once (match by `userID`).

4. **Blocker, §3 `joinDay` source (cloud determinism).** Nothing says who writes `joinDay`. If it is the acceptance day on the joiner's phone, it can differ by time zone. If it is the owner's roster write, an offline owner makes it later and shifts `activeFrom` after the fact. Either way two phones can judge the same period differently.
   Fix: `joinDay` is the joiner's `hello` day, written once into the roster, and never changed. If the owner writes it, it is copied from the `hello`. Add a test with an owner who syncs two days late.

## Major

5. **Major, §5.2 rule 4 (success must not finalize early).** The text lets a period be final "when every counted member is settled". A weekly period could be final on Tuesday when all hit 3/3. An undo after that would be ignored. [code: `memberDay` only settles a successful day once `now >= end`; the period version needs the same guard.]
   Fix: a period is final only at its end plus 36 h, or when every counted member has `settled` results for all days of the period. For day-periods copy `memberDay` exactly. Test: undo after 3/3 inside the period leaves the period open.

6. **Major, §4 goal versions (boundary gaps).** `effectiveFrom` "next period start" is only safe for the old schedule. Changing week to month, or the first weekday, can start a new period in the middle of an old one. Also `effectiveFrom = period start of startDay` (§3) contradicts "creator active from first period with `start >= startDay`" (§5.1).
   Fix: v1 lets the owner edit name, emoji and target only. Schedule and first weekday are frozen after creation. Creator and joiners follow one rule: active from the next period start after the join day (creator: the first period start on or after `startDay`). The start-date row shows the resolved date ("Starts Mon 8 Dec").

7. **Major, §5.1 inactivity on multi-day periods.** `isInactive` is defined for one day: no heartbeat in the 3 days before it. For a week or month the plan never says which day is tested. A person who is quiet for 3 days can be excused for a whole week and never break it. U38 sees the symptom only.
   Fix: for week/month/year, a member is `inactive` only if the inactivity test holds on the period's LAST day and they had no check-in in the period. Add that to the period start rule: inactivity never applies to a period that began while they were active and they already met it. Test: ghost for 3 days mid-week still counts.

8. **Major, §5.2 rule 2/4 (one person can carry the streak).** With 3 people where 2 are excused, the one counted person succeeds alone and Together goes up. With 2 people and one on a break, same. That fits "every active member", but then "Together" grows with nobody together.
   Fix (recommend): `succeeded` needs at least 2 counted members, else `paused`. Put the count in `SharedStreakRules` as `minCounted = 2` so it is one constant. Needs the user's yes because it changes D-S5.

9. **Major, §4 saves vs personal rule.** [code: `ScheduleStreak.periodMet` returns true when any day in the period is saved.] So a personal save makes the personal period a success. The plan makes a shared save only `excused`. That is defensible, but a person who saves a week keeps their personal streak and silently drops out of the shared check that week. Also a save is applied later, after the period (missed-day sheet).
   Fix: say it in §4.4 as a decision, show "Excused" on the card, and test it. Also decide that partial excuse (target minus excused days, floor 1) uses the same helper as `periodMet` instead of new code.

10. **Major, §3.4 / Q3 (exact schedule match).** [code: `.everyNDays` carries a `start` anchor, and `.weekdays` a set.] A friend's existing every-3-days habit with another anchor never matches, so they must make a new habit. Meanwhile D-S2's default is "New habit", which breaks the user's own example: Christine's 37-day streak is on her existing habit; a new habit would show 1, not 38.
    Fix: default to linking the existing habit when exactly one is compatible. Define `isCompatible` as the same kind, same target, same weekday set, and ignore the every-N anchor only if n matches (shared periods use the goal's anchor). State what happens to a link when the habit is archived or deleted (member becomes `inactive`, with a card hint), and whether one habit may serve two shared streaks (allow; say it).

11. **Major, §3.4 / §4 first weekday mismatch.** The shared week uses the owner's first weekday. The member's own habit card uses their locale's. The Today habit card can show 2/3 for this week while the shared line says 1/3.
    Fix: the shared line always uses the goal's week and is labelled by dates in the detail ("Mon 1 - Sun 7"). Add a UI test and a unit test with Sun-first vs Mon-first on the same data.

12. **Major, §5.1 unlimited periods in the ledger / `waiting`.** A daily goal writes a record every day, including `waiting` and `paused` ones, for each shared streak, for years. One CloudKit record each in the hub zone.
    Fix: store only runs: `(startPeriod, endPeriod, outcome)` merged, or write a record only on a change of outcome. Cap history shown. Add a size test (365 x 3 years).

13. **Major, §6 old builds.** Old TestFlight builds read `group` records and will show a shared streak as a broken old group (no schedule). Unknown kinds are skipped, but the `group` kind is not unknown.
    Fix: add `schemaVersion` to `GroupInfo`/hub. Old builds then ignore hubs with `schemaVersion >= 2`. Two representations of the goal exist (`GroupInfo.goal` and `sharedGoal` records): keep only `sharedGoal`. Also `flameDay` "reused" and new kind `periodRecord` contradict: use `periodRecord` only.

14. **Major, §6.1 migration (Q4).** (a) Deleting an owner's hub deletes the group for others. The owner should hand off or tell members first; at minimum the sheet must show member count. (b) The backup sits in Application Support and goes when the app is deleted. (c) `leaveCloud` can fail halfway with no network.
    Fix: write the backup, re-read and decode it, and offer Share/Save to Files before the Yes button enables. Run leave/delete as a resumable step with a "pending" flag; never mark migrated until it succeeds. Prefer owner hand-off over delete when members exist. If there are no real users yet (TestFlight on Development CloudKit), say so and skip the cloud step.
    Q4 answer: agree with one Yes, plus the above.

15. **Major, §10 M-sizes.** M1 is the whole domain. M2 is theme, create flow, view model, detail, completion. M6 touches about ten screens at once.
    Fix: M1a period math and `activeFrom` (+ T-37, T-MIDJOIN). M1b evaluate/status/ledger (+ T-EXCUSE, T-LEAVE, T-FINAL). M1c rules seam, T-PERSONAL. M2a `Theme` + one pilot screen. M2b create flow + local card. M2c detail + completion. M6 one PR per screen group (Forms, Settings, Calendar/Emoji). Each step must build and pass tests alone.

## Minor

16. **Minor, §3 `SharedStreakState` gaps.** No `ended` (owner End is in §5.4), no `unsupported` (§3.5), no "I left" view. `broken(lost:)` is shown "for the period after" with no end condition.
    Fix: add `ended` and `unsupported` cases; `broken` clears when the next period gets its first result or the period closes.

17. **Minor, §5.4 leaving.** The leaver is skipped for the whole period of `leftDay`. If others had already finished the period, nothing changes. If a leave drops belonging below 2, a period that was `open` becomes `waiting` and the number is kept: fine, but the D11 two-sync rule means the leave itself shows up late on other phones.
    Fix: add a test where phone A judges the period before it learns of the leave; the owner record resolves it.

18. **Minor, §4 time zones.** `timeZoneID` is stored once at join. Travel changes it and moves the 36 h cutoff. DST is safe (dates only), but "36 h after end in the latest zone" needs the zone current at the time, not the join zone.
    Fix: take the zone from the latest heartbeat; clamp finality to at most +14 h zone spread. Tests: Auckland vs Los Angeles members, and a zone change mid-period.

19. **Minor, §4 rows.** Period math for year/month goals: a joiner in February waits until next January for a yearly goal. Month 28-cap target is fine.
    Fix (scope): v1 supports daily, weekdays, every-N, weekly. Month/year stay in the model but are hidden in the create flow. Cuts about a third of the period tests and U-items.

20. **Minor, §3.1 progress clamp.** The card sum "5/6 workouts" adds `done`. Bonus check-ins would show 4/3.
    Fix: `done = min(count, target)` for display; keep raw count for nothing.

21. **Minor, §7.5 completion banner.** Only the local check-in fires it. If a friend completes the period last, nothing is said. The `myBefore` field is unused for that case. The banner shows at a provisional success that a later sync can reverse.
    Fix: fire only on the local check-in that flips `open -> succeeded`; on a remote completion show a quiet card update ("3/3 Together"). Make a late reversal remove the banner state without a second banner.

22. **Minor, §6 `Limits`/Q6.** The old cap is 20 (`SHARING_PLAN` line 154, 736). A new cap of 8 must apply only to new invites, or existing rosters over 8 break.
    Fix: cap applies on `invite`; existing members stay. Q6 answer: 8 is fine for v1.

23. **Minor, §9.2 audit method.** The audit counts color tokens in source, not what is on screen. The single identifier `campfire.screen` UI test only proves a modifier was applied.
    Fix: add a screenshot pass per screen (light, dark, large text) as the M6 gate. Add the screens the audit omits: Join sheet, create sheet, banner, local notifications text, `AtRiskPolicy` reminders for shared periods, and the app icon/launch screen. Decide whether shared streaks get reminders; the plan is silent.

24. **Minor, §14 assumptions.** "Another agent's yes/no component" and "Groups/History tabs gone" are outside this plan's control.
    Fix: list them as preconditions of M2 and M4, and name a fallback (plain `confirmationDialog`).

## Answers to your Q1-Q7

| Q | Your answer | Verdict |
|---|---|---|
| Q1 | break + miss = break | Agree. Add item 8 (min 2 counted, else paused). |
| Q2 | join on day 1 = next period | Agree. Apply the same rule to the creator (item 6), so the user's 37-day example holds. |
| Q3 | exact schedule match | Agree for create/join, but see item 10 (every-N anchor, default must be the existing habit). Later edits of the habit must not change shared counting. |
| Q4 | backup + one Yes | Agree with item 14 changes. |
| Q5 | no sleep in v1 | Agree. Enforce in `isCompatible` and say why in the picker. |
| Q6 | cap 8 | Agree; new invites only (item 22). |
| Q7 | rejoin as new membership | Agree, but the model must support it (item 3). |

## Must-have check

| Must-have | Plan status |
|---|---|
| Personal streaks/bests never change | Met by design (read-only closures, T-PERSONAL). Strengthen: T-PERSONAL must also run for save/break applied via shared paths. |
| Shared starts at 0, 37-day example | Met if item 10 default and item 6 start rule are fixed. |
| Mid-period joiner from next full period, in the domain | Met (`activeFrom`). Needs item 4. |
| Rule extensible | Met (`isMet` seam). |
| Order, no ranking | Met. Join order is by roster, not progress. |
| Completion moment | Met; see item 21. |
| Leaving keeps history | Met; see items 3, 17. |
| Breaks and saves separate | Met structurally; see item 9. |
| Pure domain | Met; item 1 must be done first. |
| One UI look | Plan is credible, but M6 is too big and the audit is source-only (items 15, 23). |
