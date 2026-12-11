# Screen Time daily limit habit (plan A)

Status: reviewed (read-only reviewer), applied and built. Depends on plan B (`DAY_START_PLAN.md`). Review changes are in section 9.

## 1. What the user asked, and what iOS can do

Asked: pick the apps to **leave out**; everything else counts together; over 15 min in a day = the day fails;
15 min or less = done. Limit is a habit setting, default 15.

What Apple's frameworks really allow (Apple docs, Apple forums, and a 2026 field report on real devices):

| Need | Possible? | How |
|---|---|---|
| Know total minutes | **No.** The app never gets usage numbers. `DeviceActivityReport` only draws a view; it cannot hand data back. | — |
| "Over N minutes" for a set | **Yes.** One `DeviceActivityEvent` with app, category and web tokens fires once their **combined** use reaches the threshold. | the Monitor extension |
| "All apps except X" | **No direct API.** Events take tokens to count, not tokens to skip. (`ManagedSettings` has `.all(except:)` only for shields.) | see 2 |
| Counting usage from before the monitor started | iOS 17.4+: `includesPastActivity: true`. iOS 17.0–17.3: no. | see 4 |
| Reliability | Known iOS 26 bug: "phantom" threshold events with no use. | guard in 5 |

So "exclude apps" can only be **close**, not exact.

## 2. Design: count what is left after un-ticking

- The picker is `FamilyActivityPicker(headerText:footerText:selection:)` with a selection made with `includeEntireCategory: true`.
- The person ticks **All Apps & Categories**, then opens a category and **un-ticks** the apps that should not count.
  For a fully ticked category Apple gives the category token (new apps in it count too). For a partly ticked one it
  gives the remaining apps' tokens.
- Honest limits (shown in a footnote): an app installed later in a partly un-ticked category is not counted until the person
  adds it; websites count when used in Safari (Safari is an app); time in the Fun Streak app itself counts if left ticked.
- Fallback if the picker returns nothing (Simulator, or nothing ticked): the habit cannot be saved as a Screen Time habit; the
  editor says so.

Picker words:

| | EN | zh-Hans |
|---|---|---|
| header | Tick "All Apps & Categories", then open a category and untick the apps that should not count. | 先勾选“所有 App 和类别”，再打开类别，取消勾选不想计入的 App。 |
| footer | Fun Streak never learns which apps you picked or how long you used them. | 趣味打卡不会知道你选了哪些 App，也不会知道你用了多久。 |

Editor (habit kind "Screen Time limit" / “屏幕时间上限”): a switch "Screen Time limit", a picker "Daily limit" with
5, 10, 15 (default), 20, 30, 45, 60 min, "Choose apps that don't count" (opens the same explain-then-ask page as sleep),
and "Chosen: N". A Screen Time habit is daily, has no check-in button, and cannot be a shared streak (personal only;
like sleep habits).

## 3. One day, start to end

- Schedule: `intervalStart 04:00`, `intervalEnd 03:59:59`, `repeats: true` (spans midnight, like the sleep schedule). Same
  boundary as `DayClock` (plan B).
- One activity per habit: `limit.<habit uuid>`. One event `over`, threshold = limit **plus 1 second** (so exactly 15:00 passes).
- Extension (`FunStreakMonitor`), only for `limit.` activities:
  - `intervalDidStart`: write "monitored <day>" for the habit (`DayClock.day(now)`).
  - `eventDidReachThreshold`: write "over <day> at <time>".
  - Nothing on `intervalDidEnd` (a `stopMonitoring` also calls it; it must not mean anything).
- App Group store `ScreenLimitStore` (`group.com.christinezhou.funstreak`), keys per habit, newest 60 days kept.
- The app arms (or re-arms) on Save, on launch if a habit is not armed, and after access comes back.

## 4. The day verdict (pure function, unit tested)

`ScreenLimitVerdict.verdict(day, now, limitMinutes, trackingFrom, monitored: Set<LocalDay>, overAt: [LocalDay: Date],
accessOffDays: Set<LocalDay>, dayStart, dayEnd)`:

1. `day < trackingFrom` → **notTracked** (no result, no streak effect; Today says "Starts tomorrow").
2. a valid `over` for the day → **failed** (at once, even mid-day). Valid = `overAt >= dayStart(day) + limit`
   (usage cannot outrun the clock; this drops phantom events).
3. `now < dayEnd(day)` → **pending** ("Under 15 min so far").
4. day in `accessOffDays`, or not in `monitored` → **paused** (never a silent pass or fail).
5. else → **passed**.

`trackingFrom`: the day the habit was saved when iOS >= 17.4 (armed with `includesPastActivity: true`, so the whole day
counts); else the next day.

## 5. Edge cases

| Case | Behaviour |
|---|---|
| Before the first full day | iOS 17.4+: today counts from 04:00. Older: "Starts tomorrow", no result today. |
| 04:00 rollover | Same boundary as the app's day. The repeating schedule starts the next interval; `intervalDidStart` marks it. |
| Excluded list changed mid-day | Re-arm with `includesPastActivity: true`. A day already **failed** stays failed (no undo by editing). Otherwise the new set counts from 04:00. |
| Limit changed mid-day | Same as above; the new limit applies to today. |
| Access revoked | The app sees `authorizationStatus != .approved` on launch / foreground: today (and any unsettled day) is added to `accessOffDays`; the card shows "Paused: needs Screen Time access" with Open Settings. Never passes, never fails. |
| Access back | Re-arm. Today is still paused (we cannot know the earlier use). Tracking resumes tomorrow. |
| Phantom event (iOS 26 bug) | Dropped by the clock guard in 4.2. |
| No `intervalDidStart` seen (monitor did not run) | Paused, not passed. |
| Phone off all day | No start marker → paused. |
| Time zone change | Day keys from `DayClock` in the current zone; the schedule follows the device clock. |

## 6. Streak, saves, breaks

- Each settled day writes a `DayResult` for me: `.passed` or `.failed` (`settled = true`), like sleep nights.
- **failed** = a miss: it breaks the streak. Like a sleep night the phone failed, a streak save cannot cover it
  (accountability; `canUseSaveForDay` returns false). A planned break (exception) still excuses the day.
- **paused** = skipped: neither counts nor breaks (added to the habit's `skipped` days).
- The missed-day prompt never asks for a Screen Time habit (the phone knows).

## 7. Tests

Verdict table (each row a test): before tracking, over valid, over phantom (too early), pending, monitored pass,
not monitored → paused, access off → paused, failed stays failed after an edit, limit + 1 s threshold, rollover at 04:00
(a fire at 03:59 is the day before), skipped days in the streak.

## 8. Not in this change

Shared Screen Time streaks; a "time used" number (impossible); shields/blocking.

## 9. Review: what changed

- No new `ResultStatus`. Settled days are `.passed` / `.failed` results (like sleep); paused days live in
  `AppData.screenLimitPaused` and are added to the habit's skipped days. The first tracked day is `AppData.screenLimitFrom`.
  Limit habits are personal, so nothing new is ever published to other phones.
- `settleScreenLimits` runs inside `refresh()` and writes the days itself (there is no tap). It backfills at most 60 days.
- `stopMonitoring` stops both `sleep.<id>` and `limit.<id>`; on each foreground the app stops activities of deleted habits.
- `isPhoneJudged` (sleep or limit) is used for success days, streak saves and the missed-day prompt (skipped for limit).
- iOS 17.0-17.3: a first arm starts tomorrow; a re-arm mid-day marks today paused (earlier use cannot be counted).
- The extension names the day from `intervalDidStart` (`currentDay`), so a late threshold callback after 04:00 still fails
  the right day. It always uses the 4 AM rule; the app's limit "today" uses it too (`limitToday`).
- A fail today shows at once: the streak shows 0 and the card says "Over your limit today".
- A planned break on a failed day writes no fail (the break skips the day).
- The App Group store returns nothing when the group cannot be opened, so days become paused, never passed.
- **Wording follows what iOS can do:** the picker asks what COUNTS ("Tick what counts. To leave an app out, open its
  category and untick it."). This covers "exclude these apps" when the person ticks All Apps & Categories first.

Device checks still needed (cannot be tested in the Simulator): the picker returns category tokens for a fully ticked
category and app tokens for a partly ticked one; the limit + 1 s threshold; a very large selection; the iOS 26 phantom
event at night with no use; revoke and re-grant during a day.

Known limit: if `intervalDidStart` was recorded but the extension was killed before a threshold, a day can pass that
should have failed. iOS gives no other proof. A missing start record is paused, never passed.
