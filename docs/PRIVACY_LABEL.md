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


## Release 0.1: the label to enter (everything in one release)

Version 0.1 ships Shared Streaks, photos, the Feed (likes, comments), Save to Photos (your own photos only), join notifications and the debug report.
**Enter these in App Store Connect > App Privacy** (all: not linked to the user, not used for tracking):

| Data type | Purpose | Why |
|---|---|---|
| User Content > **Photos or Videos** | App Functionality | photos on a check-in (sealed; we cannot read them) |
| User Content > **Other User Content** | App Functionality | comments (sealed; we cannot read them) |
| Diagnostics > **Other Diagnostic Data** | App Functionality | Settings > Send debug report (text the person reads and sends) |
| User Content > **Customer Support** | App Functionality | Settings > Send feedback: an e-mail the person writes and sends; only what they type, plus app version, iOS version, phone model and language if they turn that switch on. No habit names, member names, ids or photos. Not linked, not tracking. Same caution as the debug report: declare it (the user confirms in App Store Connect). |

- **Screen Time (Family Controls) does not change the label.** The sleep check uses Apple's DeviceActivity on the phone.
  The app and its extension only learn "phone used past the limit" and "night ended" for a habit; Apple's picker gives
  opaque tokens, so the app never sees which apps, sites or how long. Nothing is sent anywhere (not to iCloud, not to us).
  Not collected. The extension's `PrivacyInfo.xcprivacy` declares no collected data and UserDefaults reason 1C8F.1 (App Group).
- **Does not change the label:** likes (not text), Save to Photos for your own photos only (the photo goes to the person's own library; add-only permission), join notifications (the alert text is fixed and carries nothing from the record; Apple holds the device token, the app never sees it), photo retention.
- `PrivacyInfo.xcprivacy` now declares the same three types (`NSPrivacyCollectedDataTypePhotosorVideos`, `NSPrivacyCollectedDataTypeOtherUserContent`, `NSPrivacyCollectedDataTypeOtherDiagnosticData`), not linked, no tracking, App Functionality.
- Age rating: answer **Yes** to user-generated content. Keep the app out of the Kids category.
- Policy page: the drafts in `funstreak-store/privacy-policy.draft.html` and `site/privacy.draft.html` cover photos, comments, retention, report and hide; add the debug report and notification sentences (also in those drafts).
