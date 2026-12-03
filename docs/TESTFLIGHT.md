# TestFlight for Fun Streak: steps for someone who has never used it

Goal: install Fun Streak on 2 iPhones (2 Apple IDs) without a cable, then run the CloudKit spike (`docs/M0_SPIKE.md`).
Everything marked **YOU DO THIS** needs you. I prepared the app and did none of these steps.
Rough time: 1 to 2 hours of your hands, plus waiting (build processing 10 to 30 minutes; invites are quick).

## What the TestFlight build is

- Scheme **FunStreak-TestFlight** (target `FunStreak-TestFlight`). Same bundle id `com.christinezhou.funstreak`, version **0.1.0**.
- The build number is the git commit count, set at build time. **Commit before every new upload**, or the upload is refused as a duplicate.
- **Left out:** Family Controls and the Screen Time monitor extension (Apple has not approved them for distribution).
  Sleep habits show "not available in this build" in English and Chinese.
- **On:** iCloud (CloudKit), push, and the spike screen at **Settings tab > Developer > CloudKit spike (M0)**.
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

## Step 8. Seed the CloudKit schema in Development (YOU DO THIS, 15 minutes)

Why: a TestFlight build always uses CloudKit **Production**. Production cannot create record types on the fly (Development can).
So the record types the spike and the sharing code use must exist in Development first, and then be **deployed** to Production.

What the spike and the sharing code use (this is everything; `FSRecord` is the one record type of the group sharing):

| Record type | Field | Type | Index needed |
|---|---|---|---|
| `SpikeResult` | `status` | String | none |
| `SpikeResult` | `changedAt` | Date/Time | none |
| `SpikeResult` | `secretName` | Encrypted String (written with `encryptedValues`) | none |
| `SpikeJoinRequest` | `displayName` | String | none |
| `FSRecord` | `kind` | String | none |
| `FSRecord` | `payload` | Bytes | none |

No index is needed because the spike never runs a query: it fetches by record ID, saves, deletes zones and subscribes.
`CKShare` is a built-in system type, nothing to add. Zones and subscriptions are made at run time and are allowed in Production.

Easiest way (creates the types for you):
1. In Xcode choose scheme **FunStreak-TestFlight** and an **iPhone simulator that is signed in to iCloud** (Simulator > Settings app > Sign in).
   Run it. A simulator run uses the Development environment.
2. Settings tab > Developer > CloudKit spike > **0 Seed schema**. It must log **PASS**. It writes one sample of each type in a throw-away zone and deletes the zone.
3. Check at [CloudKit Console](https://icloud.developer.apple.com/dashboard) > container `iCloud.com.christinezhou.funstreak` > **Development** > Schema > Record Types: all three types are listed with the fields above.

Fallback: create the two record types by hand in the Console (Schema > Record Types > +). If the Console does not offer an encrypted string type, use the simulator way.

## Step 9. Deploy the schema to Production (YOU DO THIS, 5 minutes)

1. CloudKit Console > container > **Deploy Schema Changes...** > review the list (the 3 record types) > **Deploy**.
   You need Admin rights on the team ([Deploying a schema](https://developer.apple.com/documentation/cloudkit/deploying-an-icloud-container-s-schema)).
2. **This cannot be undone for record types and fields.** Production schema is add-only. The types are tiny and harmless.
3. The spike's test zones and records are deleted in spike step 13. Only the empty types stay.
4. Never deploy anything else until we decide the real schema (M3).

## Step 10. Run the spike on the 2 phones (YOU DO THIS, 30 minutes)

1. On both phones open Fun Streak > **Settings** tab > **Developer** > **CloudKit spike (M0)**.
2. Tap **0 Seed schema** once on phone A. It should say PASS (this proves the Production schema is deployed).
   If it says FAIL with "cannot create new type ... in production", step 9 was not done or not finished: wait a minute and try again.
3. Follow the table in `docs/M0_SPIKE.md` from step 1 ("Run"). Skip its Xcode setup part.
4. **Send log** is at the bottom of the spike screen (a "Send log" button above the log lines). Send both phones' logs to me and say which phone was A.

## Step 11. Test Shared Streaks on the 2 phones (YOU DO THIS, 45 minutes)

Follow the checklist in `docs/DEVICE_TEST.md`: create, invite, accept, join with the link, both check in,
the Together count, leave, rejoin, end, and the old-groups move. It lists the U-items each step ticks off.

## Things to know

- Builds expire after 90 days. A new build needs a higher build number, so commit first, then archive again.
- This build has no Screen Time check and no sleep habits. That is on purpose until Apple approves Family Controls (Distribution).
- Request that approval now; it can take weeks.
- Production data from the spike lives in the iCloud accounts of the testers. Step 13 of the spike deletes it.
