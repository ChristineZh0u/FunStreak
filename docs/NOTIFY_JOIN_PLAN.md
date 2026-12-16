# Plan: join notifications and a required name (version 0.1)

Status: plan, docs only. Written on `feed-1.1` at `518c8c5`. Master is not touched. Reads: `PublicStreakSync.swift` (requestJoin, answer,
readRequests, checkAnswer), `PublicStore.swift` (subscribe), `AppDelegate.swift`, `StreakCrypto.swift`, master's `601908d` (re-subscribe pattern).
Marks: **(CODE)** = read in the repo. **(UNVERIFIED)** = from memory, must be proven on two real phones.

## 0. Production schema: no change

No new record type, field or index. Everything uses `SSBox` (`tag`, `box`), the queryable `tag` that the existing subscriptions already use.
The only new things are new tag values and new subscription IDs, which are data. **If a build step shows that a new index or field is needed, I stop and tell you before building.**
Nothing to do in CloudKit Console.

## 1. What exists today (CODE)

| Fact | Where |
|---|---|
| A join request is a record under `joinTag`, the same tag as the owner's invite record | `requestJoin`: `store.save(recordName:, tag: joinTag, ...)` |
| The owner subscribes to `joinTag` with a **silent** push (`shouldSendContentAvailable`, no alert), ID `ss-...`, re-sent on each check | `PublicStore.subscribe`, `reconcile` (master `601908d`) |
| The joiner subscribes to `joinTag` too (silent) | `requestJoin`, last line |
| "No" **is** recorded: `answer(yes: false)` adds the joiner's signing key to `pub.declined`, and the invite record carries it. The joiner reads it in `checkAnswer` | `answer`, `writeInvite`, `checkAnswer` |
| The joiner finds out only by opening the app (button, 30 s poll) | master `5895685` |
| The name sent is `displayName()`, which is the saved name or the translated "Me" | `AppModel.displayName`; `hasChosenName` exists but nothing blocks on it |
| Both entitlement files say `aps-environment = development` | `FunStreak.entitlements`, `FunStreak-TestFlight.entitlements` |

## 2. Push 1: the owner hears about a request

### 2.1 Why requests need their own tag

A visible alert cannot say who asked (names are sealed), so the text is fixed. If the alert subscribed to `joinTag`, it would also fire when the **owner's own invite record** is
written or updated (every Yes or No rewrites it). So requests move to their own tag.

- New: `InviteSecret.requestTag = tag(raw, "fs-req-tag-v1")`. A join request is saved under it. Its signed envelope and its sealed-to-owner purpose bind to `requestTag`
  (today `joinTag`). The owner reads requests from `requestTag` (`readRequests`).
- The invite record stays under `joinTag` (the joiner finds it from the link).
- 0.1 is the first release, so there is no old data to read. Requests made by earlier TestFlight builds are not seen: the two test phones redo them. **(Tell the user.)**
- The existing flood limits (names only, 3 pages, 8 candidates) apply unchanged to `requestTag`.

### 2.2 The subscription

- `CKQuerySubscription`, record type `SSBox`, predicate `tag == requestTag`, options **`firesOnRecordCreation` only** (an update or delete must not alert).
- `NotificationInfo`: `alertLocalizationKey = "Someone wants to join your shared streak. Open Fun Streak to answer."`, `soundName = "default"`,
  `shouldSendContentAvailable = true` (the app also syncs if it is allowed to run), **no `desiredKeys`, no `alertBody`**: nothing from the record goes in the push.
- ID: `sj-` + the same short hash as today's IDs (a new prefix, so it never collides with the silent `ss-` subscription). One ID per request tag: saving it again replaces it.
- **Replaces** the owner's silent `ss-` subscription on `joinTag` (that one only fired for requests; the owner writes the invite itself). The joiner keeps the silent `ss-` subscription on `joinTag`: it fires when the owner writes the invite.
- **`AppDelegate.didReceiveRemoteNotification` must accept `sj-`, `sy-`, `sn-`** as well as `ss-` (it returns `.noData` for any other prefix today, review #2).
- `collapseIDKey = "request"` on the notification info so a flood collapses in Notification Center. **(UNVERIFIED that CloudKit query subscriptions honour it; the flood note in section 6 does not depend on it.)**
- Created when the streak is shared (`share`), and **re-sent on every owner check** with the master `601908d` pattern ("already there" is fine; a real failure is shown in the existing request-check line).
  Moved to the new tag on link reset (`Rotation.swift` resets the join key) and removed in `cleanUpMine`, `end`, "Delete all my shared data".
- Text and language: the system picks the key's translation from the app bundle by the **device language**, not by the in-app language setting. The English sentence is the key
  (as everywhere in `Localizable.xcstrings`), with a `zh-Hans` value. A test checks that every push key exists with Chinese.
- Tap: the notification's subscription ID maps back to the streak (the app knows each owner streak's request tag, so it recomputes the IDs) and opens that group screen
  through the existing `openSharedID`. A new `UNUserNotificationCenterDelegate` on `AppDelegate` also shows the banner while the app is open (`willPresent`).

## 3. Push 2: the joiner hears the answer

### 3.1 Why a per-request answer tag

The invite record is one record for everybody waiting. An alert on it would tell person B "accepted" when the owner answered person A. The text also differs for yes and no, and a
subscription has one fixed text. So each answer gets its own tag, known only to the owner and that one joiner.

- **Review blocker fixed:** the joiner's signing key is public (it is the signer on the request record), so a tag made from the link secret plus that key could be computed by anyone with the link,
  who could then fire fake alerts. The tag is therefore made from a **shared secret only the two can compute**: ECDH between the owner's agreement private key and the request's `agreementKey`
  (the joiner has its own agreement private key and the owner's agreement public key from the link; the same machinery as `SealedToKey`).
  `answerTag(yes) = tag(sharedSecret, "fs-ans-yes-v1")`, and `"fs-ans-no-v1"` for no.
- The owner, **after** writing the invite (so the wrap or the decline is already readable), saves one tiny `SSBox` under the matching tag. Its `box` is a fixed small envelope (`k: "ans"`, empty body):
  the record is only a signal and carries nothing, so there is nothing to seal or to trust. Record name: a hash of the tag, so a repeat answer replaces it.
- **The push never grants or denies anything.** The joiner learns yes or no **only from the invite** (as today). The answer record is never read as an answer (review: dropped the "second way to learn a No").
  Even a forged alert can only make the app check the invite.
- The joiner, in `requestJoin`, subscribes to **both** answer tags (creation only) **before** the request is saved (so a very fast answer is not missed), with `alertLocalizationKey`:
  - yes: "Your request to join was accepted."
  - no: "Your request to join was declined."
  Only one of them ever fires. IDs `sy-` and `sn-` plus the hash. They are re-sent in every `checkAnswer` while the request waits (a failed subscribe is no longer swallowed), and removed when the state becomes joined or declined, and on `giveUp`.
- The owner keeps the list of answer record names (at most 50, newest) so they are deleted at `cleanUpMine`, `end` and the 30-day clean-up. "Delete all my shared data" already deletes every record the owner made (`queryMine`).
- If the answer record fails to save (rate limit), the invite already carries the answer and the joiner finds it by polling: no push, no loss. The failure shows in the existing request-check line.
- Re-creating a record with the same name counts as a creation and alerts again: acceptable (the owner changed the answer).
- Subscription count per user is not documented **(UNVERIFIED)**: a joiner holds 2 per waiting request plus 1 silent; they are removed at the end of the wait.

### 3.2 "No" was not silent in data

It is recorded today (`declined` in the invite). What was silent was the **push**. No new record kind is needed beyond the small `ans` box above.

## 4. A name is required

- Rule: after `Limits.clean` and trimming, **1 to 30 characters**. Not allowed: the default "Me" / "我" (in either language), "Someone" / "某人", or only spaces and punctuation.
  One pure function `NameRule.check(_:)` returns the cleaned name or a reason; it is unit tested.
- When: before **Send request** in the join sheet, and before **creating a shared streak** (the share step). If `hasChosenName` is false or the saved name fails the rule, the
  screen shows a name field with a plain label ("What should your friends call you?") and Send / Share stays disabled until the name is valid. The name is saved to the same
  `displayName` setting that Settings > "Your name in groups" edits, so it is asked once.
- **Every place a name is sent** gets the same rule (review #5): the join request, the owner's roster entry in `share()`, the invite's `ownerName` (rewritten on every Yes or No), the member record link name in `publishMine`
  (re-sent on every changed publish), and the roster. One closure `sendName()` returns the saved valid name, else **the last name that was sent**, else "Someone"; it never returns "Me".
  Inside `answer()` and `publishMine` it must not throw (no UI there); only `requestJoin` and `share` throw `nameRequired`.
- **Receiving side** (review #6): `NameRule.display(_:)` shows "Someone" for an empty name or one that matches a placeholder. It is applied in `readRequests`, in `answer` (the roster name),
  to roster and hub names and to `ownerName`. The placeholder check is case-insensitive and compares **every localization** ("Me", "me", "我", "Someone", "某人"), because the default is translated by the in-app language.
- Settings (`SettingsView` shows `model.displayName` as the field placeholder, which is "Me"): use a neutral placeholder ("Your name") instead. Clearing the field does not erase what is already shared; the next send asks again.

## 5. Asking for notification permission

- Two moments, each with a **plain pre-prompt sheet** before the system prompt (the system prompt can be shown only once):
  1. Owner: right after the first shared streak is created. "Get a notification when someone asks to join? You will hear it on this phone." [Turn on] [Not now]
  2. Joiner: right after Send request succeeds. "Get a notification when the owner answers?" [Turn on] [Not now]
- Turn on calls `UNUserNotificationCenter.requestAuthorization([.alert, .sound])`. The app already registers for remote notifications (silent pushes).
- "Not now" is remembered (`notifyPromptShown`), and the question is asked at most once per person per moment. If the status is denied, the group screen shows one quiet line
  "Notifications are off. Turn them on in Settings to hear about requests." with an Open Settings button. No badge (`shouldBadge` stays off).
- Strings in `Localizable.xcstrings`, EN + zh-Hans, in plain words.

## 6. No duplicate pushes

- Deterministic subscription IDs: re-sending replaces; nothing piles up. Request tag and answer tags are disjoint from `joinTag`, the tag of the silent subscriptions. So one event never fires an alert **and** a second alert.
- Creation only: an edit of a request record (a joiner re-saving) does not alert. A joiner who asks again after No makes a **new** request (new signing key, new record): one new alert, correct.
- The owner's several phones each get one alert (expected). **Flood:** anyone with the link can create requests, and each creation is one alert. Mitigations: `collapseIDKey` (if it works), the owner can reset the link
  (exists: the old request tag is then dead), the request listing already caps work. Said plainly in the review notes.
- Whether the **writer's own device** gets the push for its own record is **UNVERIFIED**. Only the owner's phones subscribe to `requestTag`, and a joiner never subscribes to it, so a normal test does not hit this. Test one account on two phones anyway.
- No local notification is made for the same events, so there is no second copy from the app.

## 7. TestFlight and production

- Background mode `remote-notification` is set (checked in `FunStreak-Info.plist`, review #11), so `content-available` handling runs.
- `FunStreak.entitlements` pins `icloud-container-environment = Development`; the TestFlight file does not. Check the **archive's** entitlements for both values (the TestFlight target is the one shipped).
  TestFlight and the App Store use the Production container and production APNs; subscriptions made in Development do not carry over, so the two phones create theirs again on first open.
- `aps-environment` in the files is `development`; an archive signed for distribution uses the profile's value, which is `production` **(UNVERIFIED for this app: check once)**. Step in `TESTFLIGHT.md`:
  `codesign -d --entitlements :- <the .app in the archive> | grep aps` must show `production`. A development value would mean no pushes in TestFlight.
- CloudKit sends the pushes through Apple's APNs: no certificate or key on our side. The Push Notifications capability must be on the App ID **(UNVERIFIED; it is already needed for the silent pushes)**.
- A simulator receives no CloudKit pushes: this is tested on two real phones (a step is added to `DEVICE_TEST.md`).
- Silent pushes alone are throttled and are not delivered after a force-quit. The visible alerts here are not content-available-only, so they are delivered.

## 8. Privacy label and App Review

- **App Privacy label: no change.** The push text is fixed and carries nothing from the record. Apple holds the device token; the app never sees it. No new data type, nothing linked, no tracking.
- **Privacy policy draft:** add one sentence: "If you allow notifications, Apple's iCloud sends you a short alert when someone asks to join your streak or answers your request. The alert contains no names." (EN + zh-Hans, into the local drafts only.)
- **App Review notes:** say that notifications are optional, asked with a pre-prompt, contain no personal content, and that testing needs two devices (a reviewer on one device can still see the screens: the request
  appears after a second iCloud account sends it). Say that a name is required before joining or sharing, because other people see it.

## 9. Code map

| Change | Where |
|---|---|
| `requestTag`, answer tags, new envelope kind `ans` | `StreakCrypto.swift`, `PublicStreakModel.swift` |
| `PublicStore.subscribe(tag:alert:)` (key, sound, creation only), ID prefixes | `PublicStore.swift` (CloudKit and the in-memory fake) |
| Requests under `requestTag`; owner subscribes; answer record; joiner subscribes and unsubscribes | `PublicStreakSync.swift`, `+Rotation.swift`, `+Leaving.swift` |
| **Every `joinTag` use for requests** (review #4): `requestJoin` (purpose string `join|...`, `SignedEnvelope.sign`, `store.save`, final subscribe); `readRequests` (`names(tag:)`, `env.isValid(tag:)`, `SealedToKey.open` purpose); subscribe, re-subscribe and unsubscribe in `share()`, `readRequests`, `cleanUpMine`, `end`, `leave`, `deleteAllMyData`, `checkReplaced`, Rotation link reset. **Store `requestTag` in `PublicShare`** (`decodeIfPresent`, like `joinTag`: a reset changes it and the keys may be gone at clean-up). The invite lookup in `checkAnswer` stays on `joinTag`. | `PublicStreakSync*.swift`, `PublicStreakModel.swift` |
| Tests to update: `PublicDBCodeReviewTests` (the flood tests flood `joinTag`: flood `requestTag`), `StreakCryptoTests` (distinctness of `requestTag`), `UITestSeed` (seed `requestTag`), the Rotation test (link reset) | `FunStreakTests`, `UITestSeed.swift` |
| Notification delegate, tap opens the group. **Set the `UNUserNotificationCenterDelegate` in `didFinishLaunching`**, or a tap on a cold launch is lost; buffer the tapped streak until the UI is ready (the pattern of `ShareLinkInbox`); `openSharedID` is read in `TodayView`. A tap does not go through `ShareSceneDelegate`. Also `willPresent` for the banner while the app is open. | `AppDelegate.swift`, `AppModel` (`openSharedID`) |
| Pre-prompt sheet and the denied line | new `Notify/NotifyPrompt.swift`, `SharedStreakDetailView.swift` |
| `NameRule`, name field, `nameRequired` | `AppModel+Sharing.swift`, the join sheet, the share step |
| Owner "Someone" fallback | `readRequests`, request row view |
| Strings EN + zh-Hans | `Localizable.xcstrings` |

## 10. Tests

- Unit (fake public DB; the fake records alert subscriptions and can "fire" them): share creates the `sj-` subscription on `requestTag` (creation only, key, sound, no desired keys);
  a request lands under `requestTag` and the owner reads it; a request under the old `joinTag` is ignored; Yes writes the yes answer record **after** the invite; No writes the no record and the invite `declined`;
  the joiner has both subscriptions and removes them on joined, declined and give-up; link reset moves the subscription; a forged answer record (wrong creator, wrong key) is ignored; a failed answer save leaves the invite
  answer readable; re-subscribe on each check does not duplicate; every push key is in the catalog with Chinese; push payload to streak mapping; `NameRule` cases ("Me", "我", 31 characters, spaces, emoji, zh names);
  a request with an empty or default name shows "Someone" on the owner side.
- UI: the join sheet blocks Send with no name and enables it after a valid name; the pre-prompt appears once and "Not now" is remembered.
- Device (two phones): owner alert on a request, tap opens the group; joiner alert on Yes and on No; no second alert; works with the app closed; works in a TestFlight build.

## 11. Order of work (after master is final)

1. Merge master into `feed-1.1`; both sides' tests must pass.
2. Version `0.1` (`MARKETING_VERSION`, both app targets, docs).
3. Implement sections 2 to 5 in small commits; affected tests per commit.
4. Full unit suite and UI tests once; fast-forward master (local only).
