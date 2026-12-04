# TestFlight for Fun Streak: steps for someone who has never used it

Goal: install Fun Streak on 2 iPhones (2 Apple IDs) without a cable, then test Shared Streaks (`docs/DEVICE_TEST.md`).
Everything marked **YOU DO THIS** needs you. I prepared the app and did none of these steps.
Rough time: 1 to 2 hours of your hands, plus waiting (build processing 10 to 30 minutes; invites are quick).

## What the TestFlight build is

- Scheme **FunStreak-TestFlight** (target `FunStreak-TestFlight`). Same bundle id `com.christinezhou.funstreak`, version **0.1.0**.
- The build number is the git commit count, set at build time. **Commit before every new upload**, or the upload is refused as a duplicate.
- **Left out:** Family Controls and the Screen Time monitor extension (Apple has not approved them for distribution).
  Sleep habits show "not available in this build" in English and Chinese.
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
   developer.apple.com > Certificates, IDs & Profiles > Identifiers > **+** > App IDs > App, with the capabilities **iCloud (CloudKit)** and **Push Notifications**. Do **not** tick Family Controls.
4. SKU: any text, for example `funstreak01`. Save.
5. You do not need to fill in the App Store page, screenshots or privacy answers for TestFlight testing with internal testers.

## Step 2. Archive in Xcode (YOU DO THIS, 15 minutes)

1. Open `FunStreak.xcodeproj` in Xcode.
2. Top bar: scheme **FunStreak-TestFlight**, destination **Any iOS Device (arm64)**.
3. Check Signing & Capabilities for the `FunStreak-TestFlight` target: Team `8GJMM3BB96`, **Automatically manage signing** on.
   Xcode may offer to create the iCloud container `iCloud.com.christinezhou.funstreak`. Say yes.
4. **Product > Archive**. Wait for the Organizer window.
5. Do **not** archive or run the normal `FunStreak` scheme on a device with this team. It asks for Family Controls and can mark your App ID so that App Store Connect later complains.

## Step 3. Upload (YOU DO THIS, 10 minutes)

1. In Organizer select the archive > **Distribute App** > **App Store Connect** > **Upload** > leave defaults ("Automatically manage signing") > **Upload**.
2. If it complains about a missing icon, a missing privacy manifest or entitlements, copy the message to me. The icon and manifest are included.

## Step 4. Wait for processing (YOU DO THIS, 10 to 30 minutes)

App Store Connect > your app > **TestFlight**. The build shows "Processing", then appears with a version `0.1.0 (<build number>)`.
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

## Step 8. Create the schema in Development (YOU DO THIS, 20 minutes)

Why: a TestFlight build always uses CloudKit **Production**. Production cannot create record types on the fly.
So every type must exist in **Development** first, then be **deployed** (step 9).
Build 65 proved this: Invite failed with "Cannot create new type cloudkit.share in production schema".

The app needs two types:

| Record type | Field | Type | Index | How it gets into Development |
|---|---|---|---|---|
| `FSRecord` | `kind` | String | none | by hand (done 2026-12-03) |
| `FSRecord` | `payload` | Bytes (List) | none | by hand (done 2026-12-03) |
| `cloudkit.share` | (its own system fields, incl. title) | system | none | **only by saving one share** (8b) |

- `payload` is **Bytes (List)** because that is how it was deployed to Production, and a Production field can never
  change type. The app writes a one-element list (from build 64 on) and also reads plain Bytes.
- No index: the app never runs a query. It reads whole zones with CKSyncEngine and fetches by record ID.
- Zones (`ss-hub-`, `ss-m-`, `ss-inbox-`) and subscriptions are made at run time. Production allows that.
- `cloudkit.share` cannot be added in the Console by hand. It appears in Development the first time any share is saved there.
- Not needed: `SpikeResult` and `SpikeJoinRequest` (the spike is not in the TestFlight build).

**8a. `FSRecord`** (already done): CloudKit Console > container `iCloud.com.christinezhou.funstreak` > **Development** >
Schema > Record Types shows `FSRecord` with `kind` (String) and `payload` (Bytes (List)).

**8b. `cloudkit.share`: save one share in Development.**
1. In Xcode choose scheme **FunStreak** (the normal one, Debug) and an iPhone **simulator**. A Debug build always uses
   Development (`FunStreak.entitlements` sets `icloud-container-environment` = Development).
2. In the simulator, open the Settings app and sign in to iCloud with your Apple ID. Wait until iCloud shows as on.
3. Run the app. Today > Shared Streaks > **+**, make any streak (for example "Test", every day), Save.
4. Open it and tap **Invite people**. Apple's sharing sheet opens (you can close it; nothing needs to be sent).
   If an alert shows instead, tap **Copy details** and send it to me.
5. Check: Console > **Development** > Schema > Record Types now lists `cloudkit.share`.
6. Optional clean-up: delete the test streak in the app (Yes). Data in Development never reaches Production.
   If Invite says "Your iCloud storage is full", that Apple ID has no room for the share: free a little space
   (Settings > your name > iCloud) or sign the simulator in with another Apple ID, then try again.

**8c. Fallback only, if 8b cannot be done: import a schema file.** UNVERIFIED: the `cloudkit.share` fields in the file
were written by hand and not checked against Apple.
1. **First make a backup:** CloudKit Console > container > **Development** > Schema > **Export Schema**. Keep the file.
2. **Import replaces the whole Development schema** (every type, field, index and role in Development).
3. Console > **Development** > Schema > **Import Schema** > choose
   `/Users/zhouchrs/workplace/iphoneApp/funstreak-store/schema-with-share.ckdb`
   (`FSRecord` with `kind` String and `payload` Bytes (List), `Users`, and `cloudkit.share`).
4. Check Record Types: `FSRecord` still shows `kind` (String) and `payload` (Bytes (List)), and `cloudkit.share` is listed.
   If the import fails or anything looks wrong, import your backup from step 1 and tell me.

## Step 9. Deploy the schema to Production (YOU DO THIS, 5 minutes)

1. CloudKit Console > container > **Deploy Schema Changes...**. The list should show `cloudkit.share` (and nothing you
   did not expect) > **Deploy**. You need Admin rights on the team
   ([Deploying a schema](https://developer.apple.com/documentation/cloudkit/deploying-an-icloud-container-s-schema)).
2. **This cannot be undone.** Production schema is add-only: a deployed type or field can never be removed or renamed.
   If the list shows a type or field you do not recognise, stop and ask before deploying.
3. No new TestFlight build is needed for this: build 65 or later picks it up at once. Try Invite again on the phone.

## Step 10. Test Shared Streaks (YOU DO THIS, 45 minutes)

Skip the old CloudKit spike; it is not in this build. Go straight to `docs/DEVICE_TEST.md` and follow it on both phones:
create, invite, accept, join with the link, both check in, the Together count, leave, rejoin, end, and the old-groups move.
It lists the U-items each step ticks off. If an invite fails with an error about a missing type, step 9 has not finished yet:
wait a few minutes and try again.

## Things to know

- Builds expire after 90 days. A new build needs a higher build number, so commit first, then archive again.
- This build has no Screen Time check and no sleep habits. That is on purpose until Apple approves Family Controls (Distribution).
- Request that approval now; it can take weeks.
- Shared-streak data lives in the testers' own iCloud. Settings > Delete all my shared data removes it.
