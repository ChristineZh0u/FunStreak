# App Store privacy label: early check (plan Q9)

Checked during M2 against Apple's public page [App privacy details](https://developer.apple.com/app-store/app-privacy-details/).
I could not open App Store Connect itself; the user must confirm the answers there.

Apple's definition: data is "collected" when it is sent off the device so that **we** (or partners) can access it longer
than needed to serve the request.

| Data | Where it goes | Can we read it? | Label answer (draft) |
|---|---|---|---|
| Habits, check-ins, sleep pass/fail | user's own iCloud (CloudKit private database) | no | not collected |
| Group data (names, linked habits, pass/fail) | sharer's iCloud, shared with approved members | no | not collected |
| Screen Time usage | never leaves the iPhone (we only learn "limit reached") | no | not collected |
| Crash reports, analytics | none in the app | n/a | none |

Draft answer: **Data Not Collected**.

Re-check this if any of these are added: analytics or crash SDKs, a CloudKit public-database record, a support form that
sends data to us, or proof photos. Children's data (D5) needs the legal review before App Store release.


## Update after the code review (v2.2)

What a group member's phone sends about a check-in was narrowed (decision D9): the **day** of a result, its pass/fail
status, and the result's **time zone** (needed for the final-day and sleep rules). The exact minute of a check-in or a
bedtime tap is no longer sent (`updatedAt` is coarsened to the start of the local day). Names are typed by the person,
never taken from the device name. This is still "Data Not Collected": all of it lives in the sharer's own iCloud and we
cannot read it. Re-confirm in App Store Connect before release.


## Update for Plan B (public database, P7)

Shared streaks now live in the CloudKit **public** database. Everything a phone writes there is sealed on the phone with
keys only the streak's members hold (ChaChaPoly; keys in iCloud Keychain). What the server and we can see: random tags,
random record names, the creator's opaque iCloud ID, sizes and times. We cannot read names, habits, check-ins or breaks.

| Data | Where it goes | Can we read it? | Label answer (draft) |
|---|---|---|---|
| Shared-streak names, check-ins, breaks, display names | CloudKit public database, end-to-end encrypted | no | not collected |
| Opaque iCloud user ID of the writer (set by CloudKit) | public database record metadata | yes, but not linkable to a person by us | not collected (Apple's system field, used only to run the feature) |

Draft answer stays **Data Not Collected**, because Apple's definition counts data we can access, and the content is
end-to-end encrypted. UNVERIFIED: whether App Review treats the opaque creator ID as "User ID". If they ask, answer
"User ID, App Functionality, not linked to identity for tracking". Re-check if proof photos (P9) ship.


Note (2026-12-08): other people's photos are shown clearly by default; an optional Settings switch blurs them. Report and Hide are in the ··· menu on every post and comment. Neither changes the label.

## Update for P9 (photo proof, user decision P9-D2)

Photos people add to a shared-streak check-in are end-to-end sealed like the rest (we cannot see them), but the user
chose to declare them:

| App Store Connect question | Answer |
|---|---|
| Data type | User Content > **Photos or Videos** |
| Purpose | App Functionality |
| Linked to the user | No |
| Used for tracking | No |

`PrivacyInfo.xcprivacy` declares the same (`NSPrivacyCollectedDataTypePhotosorVideos`, not linked, no tracking, App
Functionality). The privacy policy page must say: photos are optional, seen only by the streak's members, sealed on the
phone, kept until the person deletes it (takes the check-in back, leaves, the group ends, or "Delete all my shared data"),
and a reported photo may be sent to the developer only if the reporter attaches it.
**Update (photos no longer expire):** the App Store Connect answers above do not change: the label has no retention field,
and the data type, purpose, "not linked" and "no tracking" answers stay the same. What changes is the **policy text**
and the in-app text: the "deleted after 30 days" wording is gone from the app (photo rules, Add-photo hint, streak detail),
and the policy page must not say it. State plainly that photos stay until the person deletes them or the group ends, that
the developer cannot read them, and that people who stop using the app leave their sealed records on the server until the
developer removes them. The live `privacy-policy.html` has no photo or retention wording at all yet: add it before the
build with photos is submitted (outside this repo, in `funstreak-store/`).
Age rating: answer "Yes" to user-generated content when the P9 build is submitted.
**Update (build 157, selfie and dual-camera photos):** no label change. A selfie or a front+back photo is still
User Content > Photos or Videos, App Functionality, not linked, no tracking. The app has no face detection and keeps
no face data; the camera is used only when the person taps to add a photo to a check-in.

The "Hide photos from this person" list (opaque creator IDs) is kept in the person's own iCloud key-value storage so
it follows their Apple ID; we cannot read it. Not collected.


## Update (build 92): "Send debug report"

Settings > Send debug report shows the exact text first and sends it only when the person taps Send by email (or copies / shares it).
Content: app version and build, iOS version, device model, locale and time zone, iCloud status, CloudKit environment, and per shared
streak a salted short hash, role, state, key version, check results, plus the last 20 scrubbed sync errors. No habit names, notes,
photos, member names, keys, iCloud IDs or record names. It goes to the developer's own mailbox as customer support, only on request.

Label: Apple counts data sent off the device that we can access. A user-initiated support e-mail with this text is **Diagnostics >
Other Diagnostic Data**, **not linked to the user**, **not used for tracking**, purpose **App Functionality**. So the label should
change from "Data Not Collected" to declaring Other Diagnostic Data (App Functionality, not linked). UNVERIFIED: some reviewers treat
a user-initiated, user-reviewed e-mail as not "collected" (Apple's definition excludes data the person sends on their own request
that is not stored by the app). The safe choice is to declare it. The user must confirm in App Store Connect.


## Release 0.1: the label to enter (everything in one release; re-checked for build 149, 2026-12-15)

Version 0.1 ships group streaks (public database, sealed), photos, notes, the Feed (likes, comments), Save to Photos (your own
photos only), join notifications, nudges, avatars, sleep habits (also in groups), the Screen Time limit habit (personal only),
fire notifications, Send feedback and Send debug report.
**Enter these in App Store Connect > App Privacy** (all: not linked to the user, not used for tracking):

| Data type | Purpose | Why |
|---|---|---|
| User Content > **Photos or Videos** | App Functionality | photos on a check-in (sealed; we cannot read them) |
| User Content > **Other User Content** | App Functionality | notes and comments (sealed; we cannot read them) |
| User Content > **Customer Support** | App Functionality | Settings > Send feedback: an email the person writes and sends; only what they type, plus app version, iOS version, phone model and language if they turn that switch on |
| Diagnostics > **Other Diagnostic Data** | App Functionality | Send debug report (Settings, or from a failed join): text the person reads, then sends by email, copies or shares |

`PrivacyInfo.xcprivacy` (app) declares the same four types. The extension's `FunStreakMonitor/PrivacyInfo.xcprivacy` declares no
collected data and UserDefaults reason 1C8F.1 (App Group).

### New in builds 141 to 149: what goes into the group record

All of it sits inside the sealed box (ChaChaPoly, keys only the members hold). The server and we see only random tags, record
names, the creator's opaque iCloud ID, sizes and times, as before. No new record type or field.

| New data | Where (sealed payload) | Who can read it | Label |
|---|---|---|---|
| Avatar id (a number 1 to 30 for a built-in animal picture) | `MemberPayload.avatar` | people in that group | not collected |
| Own target per period and when it changed | `MemberPayload.target` | people in that group | not collected |
| Current and best streak number, milestone marks | `MemberPayload.feed` | people in that group | not collected |
| Nudge: the friend's opaque user ID and the day | `ReactionsPayload.nudges` | people in that group | not collected |
| Sleep habit result in a group: the day and "counted / not counted" (`passed` / `failed`) | `MemberPayload.results` | people in that group | not collected |

- **There is no separate "violation" flag in the group record.** A group sees only whether a member's day counted, the same as for
  any habit. Why the fire went out (phone used after bedtime, over the limit, no bedtime tap) is kept on the phone only
  (`FireViolations` in the App Group) and shown only to that person.
- **Screen Time usage stays on the device.** Apple's DeviceActivity extension (`FunStreakMonitor`) tells the app only "limit reached"
  or "used after bedtime" for a habit. Apple's picker gives opaque tokens, so no app names, site names or minutes are ever known
  to the app, and none leave the phone (not to iCloud, not to the group, not to us). The extension never uses the network.
- **The Screen Time limit habit cannot be in a group**, so its result is never shared at all.
- Fire, bedtime and limit notifications are local notifications made on the phone. Nudge and activity notifications are made on
  the receiving phone from records it already opened. Nothing extra is sent.
- The debug report now also lists the push-subscription status per kind ("joinRequest: ok" or an error code). No content, names or IDs.

### Do the App Privacy answers change for build 149?

**No.** The four types above stay the same. Avatars, targets, streak numbers, nudges and group sleep results are sealed group data
we cannot read, so Apple's definition of "collected" does not apply (same reasoning as the rest of the group data since Plan B).
Screen Time data never leaves the phone. Only the privacy policy page text needs new sentences (avatar, nudge, Screen Time,
debug report push lines); see `funstreak-store/SUBMIT_STEPS.md` step 2.
UNVERIFIED, as before: whether App Review treats the opaque creator ID as "User ID". If asked, answer "User ID, App Functionality,
not linked, no tracking".

- **Does not change the label:** likes (not text), Save to Photos for your own photos only (add-only permission), join notifications
  (fixed text; Apple holds the device token), photo retention, the hidden-people list (own iCloud key-value storage), personal posts
  (stay on the device).
- Age rating: answer **Yes** to user-generated content. Keep the app out of the Kids category.

### Build 157: dual camera (Share a Moment)

A dual post is still ONE photo (the selfie is drawn into the corner on the phone), stripped of metadata, sealed, seen only by
the group. No face detection, no Vision, no depth data, no microphone. **We believe the label does not change**: it is still
User Content > Photos or Videos (not linked, App Functionality). Christine confirms in App Store Connect when submitting.
