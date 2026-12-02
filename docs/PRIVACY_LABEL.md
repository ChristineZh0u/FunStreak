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
