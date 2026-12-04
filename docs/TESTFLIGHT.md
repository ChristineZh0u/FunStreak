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

Build check (2026-12-04, commit 111739d, unsigned Release archive of **FunStreak-TestFlight**, build 84): archive
succeeded. The app links no FamilyControls / DeviceActivity / ManagedSettings and has no Monitor extension. Entitlements
file: CloudKit container, key-value storage, `aps-environment` = development (the App Store / TestFlight export swaps it
to production from the distribution profile; check Organizer > Validate shows no push warning). Info.plist has
`NSCameraUsageDescription` (en + zh-Hans in `zh-Hans.lproj/InfoPlist.strings`); no photo-library key is needed
(PhotosPicker). `PrivacyInfo.xcprivacy` declares Photos or Videos (not linked, no tracking).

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

Why: a TestFlight build always uses CloudKit **Production**. Production cannot create record types or indexes on the
fly. So every type must exist in **Development** first, then be **deployed** (step 9).

Shared streaks now use the CloudKit **public** database (Plan B, `docs/PUBLIC_DB_PLAN.md`). The data in it is sealed on
the phone; the server sees only random-looking tags and encrypted bytes. The old CKShare path is gone (P7), so
`cloudkit.share` is no longer needed by new builds (it may stay in the schema; Production types cannot be removed).

| Record type | Field | Type | Index | State |
|---|---|---|---|---|
| `SSBox` | `tag` | String | QUERYABLE | in Development (done 2026-12-04), **not deployed yet** |
| `SSBox` | `box` | Bytes | none | in Development (done 2026-12-04), **not deployed yet** |
| `SSBox` | `photoData` | Bytes | none | **add it in Development now** (P9 photos), before the first deploy |
| `SSBox` | `___createdBy` (system) | Reference | QUERYABLE | in Development (done 2026-12-04), **not deployed yet** |
| `FSRecord` | `kind`, `payload` (Bytes (List)) | | none | in Production already; only old people-groups use it |

- `box` is plain **Bytes** (one value, not a list). Check this before deploying: a Production field can never change type.
- `___createdBy` is the record's creator. The app asks "records with this tag made by this person", so the index is needed.
- No security-role change: the default public-database rule (anyone signed in may create; only the creator may change or
  delete their own record) is what the app expects.

**8a. Check `SSBox` in Development.** CloudKit Console > container `iCloud.com.christinezhou.funstreak` > **Development**
> Schema > Record Types > `SSBox`: fields `tag` (String), `box` (Bytes) and `photoData` (Bytes; add it with
**Add Field** if missing: name `photoData`, type **Bytes**, not a list, no index). Indexes: `tag` QUERYABLE and `___createdBy`
QUERYABLE. If anything differs, fix it in Development first.

**8b. Optional check on the simulator.** Settings > Developer > Public DB probe > Run (Debug build, iCloud signed in).
Every line should say PASS (done 2026-12-04: all 11 checks passed).

**8c. Key-value storage (P9 hide list).** The app now asks for iCloud key-value storage
(`com.apple.developer.ubiquity-kvstore-identifier`). With automatic signing Xcode adds it to the App ID and profile when
you archive. If Xcode shows a signing error about it: Xcode > target **FunStreak-TestFlight** > Signing & Capabilities >
iCloud > tick **Key-value storage**, then archive again.

## Step 9. Deploy the schema to Production (YOU DO THIS, 5 minutes)

1. CloudKit Console > container > **Deploy Schema Changes...**. The list should show the `SSBox` type, its two fields and
   its three fields (`tag`, `box`, `photoData`) and two indexes (and nothing you did not expect) > **Deploy**. You need Admin rights on the team
   ([Deploying a schema](https://developer.apple.com/documentation/cloudkit/deploying-an-icloud-container-s-schema)).
2. **This cannot be undone.** Production schema is add-only: a deployed type or field can never be removed or renamed.
   If the list shows a type or field you do not recognise, stop and ask before deploying.
3. Then upload a new TestFlight build made after P7 (the public-DB sharing). Older builds still use CKShare.

## Step 10. Test Shared Streaks (YOU DO THIS, 45 minutes)

Go to `docs/DEVICE_TEST.md` and follow it on both phones: invite link, paste, ask to join, Yes/No, both check in, the
Together count, remove (new key), reset invite link, leave, end, and the old-streak clean-up. It lists the U-items each
step ticks off. If an invite fails with "iCloud setup is not finished", step 9 has not finished yet: wait a few minutes.

## Things to know

- Builds expire after 90 days. A new build needs a higher build number, so commit first, then archive again.
- This build has no Screen Time check and no sleep habits. That is on purpose until Apple approves Family Controls (Distribution).
- Request that approval now; it can take weeks.
- Shared-streak data lives in the CloudKit public database, sealed on the phone, so a full personal iCloud does not
  block it. Settings > Delete all my shared data removes everything this person wrote.
