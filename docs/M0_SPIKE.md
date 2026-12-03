# M0 CloudKit spike: steps for two iPhones

This checks the CloudKit sharing ideas in `SHARING_PLAN.md` before sync is built. It needs the Debug `FunStreak` scheme (the spike is not in the TestFlight build). It runs in the CloudKit
**Development** environment only. It creates two small test zones in phone A's iCloud and deletes them at the end.
It does not touch Production. When you are done, send me the log.

After the spike, test the real Shared Streaks screens with `docs/DEVICE_TEST.md` (same two phones).

## You need

- Two iPhones (iOS 17 or later), each signed in to a **different Apple ID**, with iCloud on.
- For step 21: a third Apple ID (phone C, or phone B signed in to another Apple ID afterwards) that is NOT invited.
- Phone B's Apple ID email address or phone number (for the private invite in step 5).
- The Mac with Xcode, signed in with the Individual team **8GJMM3BB96** (Xcode > Settings > Accounts).
- About 30 minutes.

## One-time setup in Xcode

1. Open `FunStreak.xcodeproj`.
2. For the targets **FunStreak** and **FunStreakMonitor**: Signing & Capabilities > Team = 8GJMM3BB96, "Automatically manage signing" on.
3. On the **FunStreak** target, check that these capabilities are there (they come from `FunStreak.entitlements`):
   iCloud with **CloudKit** and container `iCloud.com.christinezhou.funstreak`, Push Notifications, Background Modes > Remote notifications,
   App Groups, Family Controls. If Xcode shows a red error for the container, click the refresh button under Containers or
   "Try Again" so Xcode registers the container. This creates the container in your developer account (Development only).
4. Pick the **Debug** configuration (the default for Run). The spike screen only exists in Debug builds.

## Run

Call one phone **A** (owner) and the other **B** (member). Install on both: connect each phone, choose it as the run
destination, press Run. On each phone open **Settings tab > Developer > CloudKit spike (M0)**.
Send text between phones with AirDrop or Messages ("Send ..." buttons), then use the matching "Paste" button.

| Step | Phone | Tap | Expected |
|---|---|---|---|
| 1 | A and B | **1 Check iCloud account** | PASS with an ID |
| 1b | B | **Send my ID** → send to A. On A: **Paste other phone's ID** | A shows B's ID |
| 1c | A | **Send my ID** → send to B. On B: **Paste other phone's ID** | |
| 2 | A | **2 Create member zone + private read-only share** | PASS with a URL |
| 2b | A | **Send member share URL** → send to B. On B: **Paste URL** | |
| 3 | B | **3 Accept pasted URL** | PASS, permission 2 (read-only) |
| 4 | B | **4 Read A's result** | PASS, and PASS for "4b encrypted field" (or FAIL: encryption doesn't work in shared zones) |
| 5 | A | Type B's Apple ID email or phone in **Invite**, tap **5 Invite B privately** → **Send hub URL** → on B: **Paste URL** → **3 Accept pasted URL** | PASS twice ("found and added read-only; publicPermission none") |
| 6 | B | **6 Try to edit A's result (must fail)** | PASS "refused" |
| 7 | A | **7 List hub participants** | INFO "public 0" (none) and B with role 3 (privateUser) and status 2 (accepted) |
| 9 | B | **9 Subscribe to shared database**. Allow notifications if asked. Leave the app open | PASS, then INFO "registered" |
| 10 | A | **10 Change result** (tap 2-3 times, 20 s apart) | on **B**: PASS "10b push received" within about a minute |
| 11 | A | **11 Remove B from member share** | PASS |
| 12 | B | wait 1 minute, then **12 Read after removal (must fail)** | PASS "refused" (FAIL means stale read still works; note it and try again after 5 minutes) |
| 13 | A | **13 Delete both zones** | PASS |
| 14 | B | wait 1 minute, then **14 Check spike zones are gone** | PASS |
| 15 | B | **15 Leave the hub share** | PASS or FAIL "unknown item" (fine if 14 already passed) |
| 21 | C | Before step 13. On a third Apple ID (not invited): **1 Check iCloud account**, **Paste URL** (the hub URL from step 5, forwarded), **21 Open the forwarded hub link (must fail)**. Then on A: **7 List hub participants** | PASS "refused"; step 7 still lists only B |

## Send me

On **both** phones: **Send log** → send the text to me (paste it in the chat). Say which phone was A.
If a step stays on a spinner for more than a minute, close and reopen the app; the log is kept.

## What each step proves (plan section)

| Step | Question | Plan |
|---|---|---|
| 2-3 | A private share can be accepted after the owner adds the person by user record ID, from a URL | §3.4 steps 6-9, review 3-4 |
| 4b | Encrypted fields are readable in a shared zone | §4, review 5 |
| 6 | Read-only is enforced by the server | §0 |
| 5 | An owner can find a person by Apple ID email or phone and add them read-only to a private share (U31) | §19 |
| 7 | An invited person shows as a private participant with "accepted" after they accept (U32, U33) | §19 |
| 21 | A forwarded private link does not let anyone else in | §19 |
| 9-10 | Pushes arrive for the shared database | §8.2, review 6 |
| 11-12 | A removed person loses read access, and how fast | §4, review 6, 17 |
| 13-14 | Zone deletion reaches the member | §6, review 6 |
| 15 | A member can leave a share | review 6 |

## Clean up

Step 13 deletes the test zones. To clear everything in Development: CloudKit Console > CloudKit Database > the container >
Reset Environment (Development). Never deploy to Production for this spike.

## Added steps after the code review (one phone each unless noted)

Do these after the numbered table above. They check the behaviours the sharing code now depends on.

| Step | Phone | Tap / do | Expected |
|---|---|---|---|
| 16 | B | **Peek before accept** (U25). This is exercised by the normal join flow in step 3: the app reads a share's owner before accepting. Confirm step 3 still works, and note any error mentioning "metadata" | step 3 PASS is the evidence |
| 17 | B | **Cold launch invite.** Needs a real group, not the spike screen. Fully quit Fun Streak on B (swipe it away). On A, make a real group, tap **Invite people**, pick Messages and B. On B, tap the invitation in Messages while the app is closed | iOS asks to join, then Fun Streak opens straight onto the Groups tab and the group appears (not a blank home screen) |
| 18 | A | **13 Delete both zones**, then on B wait a minute and **14 Check spike zones are gone** | PASS on both: the deletion reached B |
| 19 | A | In the real app's **Invite people** sheet: check that "anyone with the link" is NOT offered, and that B shows "can view" (U34). Remove B there, then on B wait a minute and open the group | B's group says the owner removed them; on A, B shows "removed" |
| 20 | A | After step 13, open the CloudKit Console (Development) and confirm no `hub-`, `inbox-` or `m-` zones remain for the container | none left |

If step 17 opens a blank screen instead of the group, note it: the cold-launch delivery (U26) is wrong and
`ShareSceneDelegate.scene(_:willConnectTo:)` needs the fix.
