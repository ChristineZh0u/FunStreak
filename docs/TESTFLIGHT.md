# TestFlight for Fun Streak: steps for someone who has never used it

Goal: install Fun Streak on 2 iPhones (2 Apple IDs) without a cable, then test Shared Streaks (`docs/DEVICE_TEST.md`).
Everything marked **YOU DO THIS** needs you. I prepared the app and did none of these steps.
Rough time: 1 to 2 hours of your hands, plus waiting (build processing 10 to 30 minutes; invites are quick).

## What the TestFlight build is

- Scheme **FunStreak-TestFlight** (target `FunStreak-TestFlight`). Same bundle id `com.christinezhou.funstreak`, version **0.1**.
- The build number is the git commit count, set at build time. **Commit before every new upload**, or the upload is refused as a duplicate.
- **Screen Time is included (build 135 and later).** Family Controls (Distribution) is on for both App IDs
  (`com.christinezhou.funstreak` and `com.christinezhou.funstreak.monitor`). The app embeds the `FunStreakMonitor`
  extension, both have `com.apple.developer.family-controls` and the App Group `group.com.christinezhou.funstreak`.
  Sleep habits and the phone check are back. Screen Time is optional: access is asked only when someone turns on a
  sleep habit and taps "Allow Screen Time access"; with no or a later revoke, the habit still works (bedtime tap only).
- **On:** iCloud (CloudKit) and push. The scheme builds **Release** for Run and Archive, so the Developer section
  (CloudKit spike) is **not** in this build; it is only in the Debug `FunStreak` scheme.
- Export compliance answer is built in (`ITSAppUsesNonExemptEncryption = NO`), so App Store Connect should not ask.
- The build always talks to CloudKit **Production** (see step 9). The normal `FunStreak` scheme (Debug) is unchanged.

## Step 0. Which Apple ID owns the team (YOU DO THIS, 5 minutes)

Xcode lists team `8GJMM3BB96` as **"Jie Li"**, type Individual. You are Christine Zhou.
There is also a free "Christine Zhou (Personal Team)" `LCHJ78Z78R`. **A free Personal Team cannot use TestFlight.**

1. Find out whose Apple ID is the Account Holder of `8GJMM3BB96`: open [developer.apple.com/account](https://developer.apple.com/account) with your Apple ID and look at the team name.
2. If it is your own Apple ID, go on. If it belongs to Jie Li, Jie Li has to do steps 1, 8 and 9 (or add you as a user with the **Admin** role in App Store Connect > Users and Access).
   I could not check whether an Individual team can add Admin users. Ask Jie Li to confirm.
3. Whoever archives and uploads must be signed in to Xcode (Settings > Accounts) with the Apple ID that owns or administers the team.

## Step 1. Create the app record (YOU DO THIS, 10 minutes)

1. Open [App Store Connect](https://appstoreconnect.apple.com) > **Apps** > **+** > **New App**.
2. Platform **iOS**. Name `Fun Streak` (if taken, use `Fun Streak Family`; the name can change later). Language English (U.S.).
3. Bundle ID: pick `com.christinezhou.funstreak` from the list. If it is not in the list, first register it at
   developer.apple.com > Certificates, IDs & Profiles > Identifiers > **+** > App IDs > App, with the capabilities **iCloud (CloudKit)**, **Push Notifications**, **App Groups** and **Family Controls**.
4. SKU: any text, for example `funstreak01`. Save.
5. You do not need to fill in the App Store page, screenshots or privacy answers for TestFlight testing with internal testers.

## Step 2. Archive in Xcode (YOU DO THIS, 15 minutes)

1. Open `FunStreak.xcodeproj` in Xcode.
2. Top bar: scheme **FunStreak-TestFlight**, destination **Any iOS Device (arm64)**.
3. Check Signing & Capabilities for the `FunStreak-TestFlight` target: Team `8GJMM3BB96`, **Automatically manage signing** on.
   Xcode may offer to create the iCloud container `iCloud.com.christinezhou.funstreak`. Say yes.
4. **Product > Archive**. Wait for the Organizer window.
5. Signing & Capabilities for the **FunStreakMonitor** target too: same Team, automatic signing. Both targets list
   Family Controls, App Groups (`group.com.christinezhou.funstreak`); the app also iCloud and Push.
   The first archive after the portal change may say "Provisioning profile doesn't include the Family Controls entitlement":
   Xcode > Settings > Accounts > your team > **Download Manual Profiles**, then archive again.

Build check (2026-12-04, commit eaebe9a, unsigned Release archive of **FunStreak-TestFlight**, version 1.0, build 88):
archive succeeded. The app links no FamilyControls / DeviceActivity / ManagedSettings and has no Monitor extension. Entitlements
file: CloudKit container, key-value storage, `aps-environment` = development (the App Store / TestFlight export swaps it
to production from the distribution profile; check Organizer > Validate shows no push warning). Info.plist has
`NSCameraUsageDescription` (en + zh-Hans in `zh-Hans.lproj/InfoPlist.strings`); no photo-library key is needed
(PhotosPicker). `PrivacyInfo.xcprivacy` declares Photos or Videos (not linked, no tracking).

## Step 3. Upload (YOU DO THIS, 10 minutes)

1. In Organizer select the archive > **Distribute App** > **App Store Connect** > **Upload** > leave defaults ("Automatically manage signing") > **Upload**.
2. If it complains about a missing icon, a missing privacy manifest or entitlements, copy the message to me. The icon and manifest are included.

## Step 4. Wait for processing (YOU DO THIS, 10 to 30 minutes)

App Store Connect > your app > **TestFlight**. The build shows "Processing", then appears with a version `0.1 (<build number>)`.
You also get an email. If it says "Missing Compliance", answer step 5.

## Step 5. Export compliance (YOU DO THIS, 1 minute, only if asked)

The app uses only Apple's own encryption (HTTPS, iCloud). If asked:
- "Does your app use encryption?": **Yes** (standard HTTPS).
- "Does it qualify for an exemption?": **Yes**, it only uses encryption built into Apple's operating system.
- Do not claim any proprietary or non-standard encryption.

## Step 6. Add the 2 testers (YOU DO THIS, 15 minutes)

**Internal testers (use this one):** no review, up to 100 people, but each must be a user in your App Store Connect team
([Add internal testers](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/)).

1. App Store Connect > **Users and Access** > **+** > enter the first name, last name and the email of **Apple ID 1** (the one on phone 1).
   Role: **Developer** (or App Manager). Tick access to the app. Send. Do the same for **Apple ID 2**.
2. Each person opens the invitation email and accepts it (sign in with that Apple ID).
3. App Store Connect > your app > **TestFlight** > **Internal Testing** > **+** next to "Internal Testing" > create a group `Spike` and turn on automatic distribution.
4. Add the 2 users to the group and add the build to the group.

**External testers (only if you must):** the first build goes through Beta App Review (about a day or more), and you must fill in
test information and a contact ([Invite external testers](https://developer.apple.com/help/app-store-connect/test-a-beta-version/invite-external-testers/)).
Not needed for 2 phones.

## Step 7. Install on each phone (YOU DO THIS, 5 minutes per phone)

1. On each iPhone install the free **TestFlight** app from the App Store and sign in with that phone's Apple ID.
2. Open the invitation email on the phone (or the TestFlight app shows the app) > **Accept** > **Install**.
3. Make sure iCloud is on for both Apple IDs (Settings > your name > iCloud).

## Release 0.1 order (do these in this order)

Version **0.1** is the first release and includes everything: Shared Streaks, photos, the Feed with likes and comments, Save to Photos (your own photos only), and join notifications.

1. **Deploy the schema** to Production (step 9 below). Without it, every Invite fails on TestFlight.
2. **Archive** FunStreak-TestFlight in Xcode (step 2): version **0.1**, build = git commit count.
3. **Upload** (step 3), wait for processing (step 4), export compliance if asked (step 5).
4. **Test on 2 iPhones**: `docs/DEVICE_TEST.md`, all 12 main steps plus the photo steps P1-P5.

The Feed is in 0.1. Check the archive's entitlements once: `codesign -d --entitlements :- <the .app inside the archive> | grep -A1 aps`
must say `production` (join notifications need it), and `icloud-container-environment` must not say Development in the shipped app.

## Step 8. Check the schema in Development (YOU DO THIS, 10 minutes)

Why: a TestFlight build always uses CloudKit **Production**. Production cannot create record types or indexes on the
fly, so everything must exist in **Development** first and then be **deployed** (step 9). Shared streaks use the CloudKit
**public** database; everything in it is sealed on the phone.

CloudKit Console > container `iCloud.com.christinezhou.funstreak` > **Development** > Schema. It must show exactly this
(all done in Development as of 2026-12-04):

| Record type | Field | Type | Index |
|---|---|---|---|
| `SSBox` | `tag` | String | QUERYABLE |
| `SSBox` | `box` | Bytes (one value, not a list) | none |
| `SSBox` | `photoData` | Bytes (one value, not a list) | none |
| `SSBox` | `createdUserRecordName` (system, shown as `___createdBy`) | Reference | QUERYABLE |
| `cloudkit.share` | system fields | system | none (already in Development; no build uses it any more) |
| `FSRecord` | `kind` String, `payload` Bytes (List) | | none (already in Production; old people-groups only) |

- Field types are permanent in Production: check that `box` and `photoData` are **Bytes**, not "Bytes (List)", and not Asset.
- Security roles: leave the defaults (anyone signed in may create; only the creator may change or delete their own record).
- Optional: Debug build on the simulator > Settings > Developer > Public DB probe > Run: every line PASS (done 2026-12-04).

**Key-value storage (hide list).** The app uses iCloud key-value storage (`com.apple.developer.ubiquity-kvstore-identifier`).
Automatic signing adds it when you archive. If Xcode shows a signing error about it: target **FunStreak-TestFlight** >
Signing & Capabilities > iCloud > tick **Key-value storage**, then archive again.

## Step 9. Deploy the schema to Production (YOU DO THIS, 5 minutes)

1. CloudKit Console > container > **Deploy Schema Changes...**. The list must be exactly:
   - new record type `SSBox` with fields `tag` (String), `box` (Bytes), `photoData` (Bytes);
   - index `tag` QUERYABLE and index `createdUserRecordName` (`___createdBy`) QUERYABLE on `SSBox`;
   - `cloudkit.share` (it exists in Development; deploying it is harmless).
   Anything else on the list: stop and ask before deploying. Then **Deploy**. You need Admin rights on the team
   ([Deploying a schema](https://developer.apple.com/documentation/cloudkit/deploying-an-icloud-container-s-schema)).
2. **This cannot be undone.** Production schema is add-only: a deployed type, field or index can never be removed or renamed.
3. Check: Console > **Production** > Schema > Record Types shows `SSBox` with the three fields and two indexes.

## Step 10. Test Shared Streaks (YOU DO THIS, 45 minutes)

Go to `docs/DEVICE_TEST.md` and follow it on both phones: invite link, paste, ask to join, Yes/No, both check in, the
Together count, remove (new key), reset invite link, leave, end, photos, and the old-streak clean-up. It lists the U-items
each step ticks off. If an invite fails with "iCloud setup is not finished", step 9 has not finished yet: wait a few minutes.

## Things to know

- Builds expire after 90 days. A new build needs a higher build number, so commit first, then archive again.
- Screen Time works only on a real iPhone (the Simulator never grants it). The extension runs at night and writes only
  "limit reached" and "night ended" for a habit into the App Group; nothing leaves the phone.
- Shared-streak data lives in the CloudKit public database, sealed on the phone, so a full personal iCloud does not
  block it. Settings > Delete all my shared data removes everything this person wrote.

- 0.1 (122): same code as 121, re-uploaded with App Store Connect distribution so it can go to external TestFlight testers.

- 0.1 (135): Screen Time back in the TestFlight build. Signed archive check (2026-12-10): `xcodebuild archive
  -allowProvisioningUpdates` of FunStreak-TestFlight succeeded with automatic signing; the app holds
  `FunStreakMonitor.appex` (bundle id `com.christinezhou.funstreak.monitor`, same version and build), both signed with
  `com.apple.developer.family-controls` and the App Group; the extension has its own `PrivacyInfo.xcprivacy`.
