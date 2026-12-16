# Dual camera post, "Posted!" screen, Feed and post detail restyle (plan, not built)

Status: PLAN ONLY, 2026-12-15, after build 152. Nothing is built until Christine answers the open decisions (section 9),
because this changes the 0.1 scope. Designs: `~/.kiro/crew/uploads/fd58a8f1..._Sleep_Early_Check-In_Posted.png`
(Share a Moment + Posted!) and `~/.kiro/crew/uploads/998b0d6a..._FunStreak_Sleep_Streak_Social_UI.png` (Feed + Post).

## 1. What exists today (reuse, do not duplicate)

| Today | File | Notes |
|---|---|---|
| Post sheet after a check-in ("Add a photo or a few words?") | `FunStreak/Feed/PostSheet.swift` (`PostSheet`, `PostPrompt`) | Opened by `AppModel.postPrompt` after a check-in (`AppModel.swift` ~570-595); shared or personal target |
| Camera / library | `CameraPicker` (UIImagePickerController) in `PublicDB/PhotoProofViews.swift`, `PhotosPicker` in `PostSheet` | one camera at a time |
| Photo pipeline | `PublicDB/PhotoPrep.swift` | strips all metadata, HEIC/JPEG <= **150 KB** (1600 px long edge first), 160 px thumb |
| Sealed photo record | `PhotoPayload` in `PublicDB/PublicStreakModel.swift`, `PublicStreakSync+Photos.swift` | photo + 160 px thumb + caption (<= **140** chars and <= 420 bytes, cut on write AND on read) in one sealed box; one post per day per streak. The post time is `PhotoRef.at` (in the member record), not in `PhotoPayload` |
| Feed list and card | `Feed/FeedView.swift` (`FeedView`, `FeedCard`, `CardPhotoActions`), `Feed/FeedItem.swift` | newest first, blur option, ··· menu (`Feed/MoreMenu.swift`). The card shows only a **56 pt thumb** (from the 160 px sealed thumb) beside the header; the 150 KB photo is fetched only in `PhotoViewer` |
| Comments | `Feed/FeedCommentsSheet.swift`, `PublicStreakSync+Comments.swift`, `FeedComment` | flat list, 200 chars, 5 per person per item, word filter, report/hide/delete |
| Likes | `FeedLike` in `ReactionsPayload.likes` (keyed by feed item) | likes on posts only |
| Avatars, marks, group streak | `SharedStreaks/Avatars.swift`, `StreakMark`, `GroupCardView`, `StreakMark.groupText` | 30 animals, flame/💯/⌛ |
| Hero art | `Assets.xcassets/Hero/hero-*` (day, evening, morning, night) + fire frames | campfire scenes, no animal scene |
| Camera permission | `NSCameraUsageDescription` in `InfoPlist.xcstrings` ("Take a photo to show your check-in to the people in your shared streak.") | present, EN + zh |

## 2. Scope

IN (adapted to private groups):
1. **Share a Moment** page replaces the body of `PostSheet` (same entry points, same targets, same one-post-per-day rule).
2. **Dual camera**: Dual / Front / Back / Photo modes, Retake, selfie inset top-left.
3. **Posted!** success screen.
4. **Feed card** restyle.
5. **Post detail** (photo, likes, comments with replies and likes on comments, "Add a comment" bar).

NOT BUILT (do not fit the private-groups model): For You / Groups / Following tabs, search, Discover tab, bookmarks,
public or "following" feed, the mockup's bottom tab bar (My Habits / Groups / + / Discover / Me). The Feed stays
group-only, newest first. The mockup's "Newest" sort menu on comments is also left out (comments stay oldest-first in
a thread, as now).

## 3. Mockup notes: each design element -> where it goes

### Share a Moment (`Feed/PostSheet.swift`, new `Feed/DualCamera.swift`)
| Element | Plan |
|---|---|
| Cancel / "Share a Moment" / Post | `PostSheet` toolbar: Cancel = today's Skip (changes nothing); Post = today's Share; disabled while empty or working |
| Group + habit row with chevron | New `PostTargetRow`: group avatar = group emoji (no group pictures exist), group name, habit emoji + name + "Check-in". Menu lists only targets that can take a post today: groups where I checked in today and have not posted, plus "Only me" (personal post, stays on the phone). Default = the check-in that opened the sheet |
| Big photo with selfie inset top-left, × to remove | `DualPhotoView`: back photo fills, selfie 30% width, rounded 12 pt, 2 pt cream border, top-left 12 pt inset. × clears both |
| Retake | re-opens the camera in the current mode |
| "Dual" pill on the photo + Dual / Front / Back / Photo buttons | `CaptureModePicker` (4 buttons, the chosen one outlined green). Photo = `PhotosPicker` (no inset). The pill on the photo only shows which mode took it (not a second control). Dual hidden when the device has no camera (simulator) |
| Camera off (denied or restricted) | Dual / Front / Back disabled; one line "Camera is off for Fun Streak" with Open Settings; Photo (library) still works |
| Caption with "46 / 200" | the existing caption field and counter (limit: decision D3) |
| Emoji row (🛏 🔥 ⛰ ☕ 🌱 🌙 ···) | Quick emoji that are **inserted into the caption** (no new data). First is the habit's emoji, then a fixed set; ··· opens the existing emoji picker (`HabitEditor`'s) |

### Posted! (new `Feed/PostedView.swift`, shown inside the same sheet after Post succeeds)
| Element | Plan |
|---|---|
| Pixel scene with "Posted!" ribbon and ✓ | Reuse `Hero/hero-*` for the time of day plus a ribbon drawn in SwiftUI. The mockup's dog/hedgehog/cat scene is **new art** (decision D5) |
| "You checked in for Sleep Early 🌙" | `tr("You checked in for \(habit)")` + habit emoji |
| Group Streak card with flame and laurels | `StreakMark.groupText` + group streak number (same as `GroupCardView`); laurels as SF Symbols `laurel.leading/trailing`. Personal post: the habit's own streak instead |
| Post preview card with ··· | the new `FeedCard` (section below) for my own post, built from the local copy, with a **pending** state ("Sending…", then "Sent"; "Not sent yet, tries again" on failure, as `addPhoto` already tracks). ··· = Edit / Delete as today |
| View in Group / Back to Home | View in Group sets `model.openSharedID` (opens Today > Groups > that group). Back to Home closes the sheet. Personal post: only "Done" |
| Reduce Motion | ribbon pops with a spring; with Reduce Motion, a plain fade |

### Feed card (`Feed/FeedView.swift` `FeedCard`)
| Element | Plan |
|---|---|
| Avatar, name, "2h ago · 🌙 Sleep Early" | avatar from `Avatars` (member's `avatar` id), time from `PhotoRef.at` (fixed post time), habit chip = group goal emoji + name |
| ··· | existing `FeedMoreMenu` (Report / Hide / Delete own) |
| Text then a large photo | **new layout** (today only a 56 pt thumb): caption, then a full-width photo. Needs the 150 KB photo in the list: load lazily when the card appears, keep a small in-memory cache, show the thumb (blurred if the blur switch is on) until it arrives. The selfie inset is part of the composite (D1) |
| "12-day streak" chip + group name | the **poster's own** streak from `FeedMarks.cur` with `StreakMark` (flame); group name right-aligned. (The Posted! screen shows the **group** streak; the card shows the person's own.) |
| ♥ 24  💬 5 | existing like button and comment count; tap opens the post detail |
| Bookmark | **not built** (no bookmarks) |

### Post detail (restyle `Feed/FeedCommentsSheet.swift` into a pushed "Post" page)
| Element | Plan |
|---|---|
| Header, text, photo, streak chip, ♥ / 💬 | same parts as the card, photo full width, tap = `PhotoViewer` (Save to Photos for own photos only, as now) |
| Comments (5) list with avatar, name, time, ··· | existing rows + avatar; ··· = Report / Hide / Delete own |
| ♥ 6 on a comment | **new**: a like on a comment (decision D4) |
| Reply | **new**: one level of replies (decision D4) |
| "Add a comment…" bar with my avatar | existing comment field restyled with my avatar at the left; the image button is **not built** (no photos in comments) |

## 4. Dual camera design

- **Dual** uses `AVCaptureMultiCamSession` with the back wide camera and the front TrueDepth camera, two
  `AVCapturePhotoOutput`s, one shutter press captures both. Live preview: back full, front inset (same layout as the result).
- **Support check**: `AVCaptureMultiCamSession.isMultiCamSupported` is a device flag (Apple lists iPhone XS / XR and later,
  SE 2nd gen and later), checked at runtime; do not assume it from the iOS version. Formats must be picked from those with
  `AVCaptureDevice.Format.isMultiCamSupported` on both cameras, so the Dual back photo may be lower resolution than Back
  only (fine at our 1600 px / 150 KB output). After wiring, `hardwareCost` must be <= 1; watch `systemPressureCost` and
  the system-pressure state for heat, and fall back when it is high.
- **Wiring**: inputs and outputs added with `addInputWithNoConnections` / `addOutputWithNoConnections` and explicit
  connections; two `AVCaptureVideoPreviewLayer`s (back full, front inset). The two `capturePhoto` calls are tens of ms
  apart (not atomic); fine for this use.
- **Fallback** (no multi-cam, session fails, or `hardwareCost > 1`): take the back photo, then the app switches to the
  front camera and shows "Now a selfie" with a 3-second countdown, then composes both. Same result, two presses.
- **Front only / Back only**: one camera, no inset. **Photo**: library pick, no inset, no camera permission needed.
- **Mirroring**: the front preview is mirrored, the captured selfie is not. The composite uses the **mirrored** selfie so the
  post looks like what the person saw (BeReal does the same). Tested on a phone.
- **One aspect ratio**: preview, capture crop and composite all use 3:4 portrait; the back photo is center-cropped to 3:4,
  the selfie to 3:4, so what is framed is what is posted.
- **Memory**: both photos are first downscaled with ImageIO (the `PhotoPrep` path, about 1600 px back, 480 px selfie), then
  composited, then encoded; never two full-size decodes at once.
- **Interruptions**: `AVCaptureSession.wasInterruptedNotification` (calls, Control Center, another app using the camera)
  pauses with "Camera paused"; `interruptionEnded` resumes. Backgrounding stops the session.
- **Thumb**: the 160 px thumb is made from the composite (selfie still visible as a small block); the card no longer uses the
  56 pt thumb as its main image (see Feed card), so this is enough.
- Our own `AVCaptureSession` view replaces `UIImagePickerController` for the Share a Moment page (`CameraPicker` stays for
  the older check-in photo path until it is removed). Camera is started only while the page is visible and stopped on
  dismiss / background (`scenePhase`), so no camera indicator lingers.
- Permission: the existing `NSCameraUsageDescription` (text updated to "…to the people in your group", EN + zh).
  **No microphone** (photos only; `AVCaptureMultiCamSession` with photo outputs needs no audio input).

## 5. Storage (decision D1 and D2)

**Recommendation D1: one composited image.** The selfie inset is drawn onto the back photo on the phone, then the
result goes through `PhotoPrep` unchanged (metadata stripped, <= 150 KB, 160 px thumb).
- No schema change, no new sealed field, no new record, old builds show it correctly (they see one photo).
- Same storage as today's single photo.
- What we lose: the inset cannot be moved, hidden, swapped (BeReal's tap-to-swap) or shown larger later. A report, a Save to
  Photos (own posts only) or a screenshot always contains both faces, and readers cannot blur only the selfie. The poster
  sees the composite before Post, so they know both are in it.
- Alternative (two images): a second `selfie` field in `PhotoPayload` (sealed, optional so old builds ignore it, but old
  builds then show only the back photo), double storage per post, two downloads, more code in `PhotoPrep`/viewer/report.
  Only worth it if tap-to-swap is wanted.

**D2 size and quality.** Keep 150 KB per post (HEIC, up to 1600 px long edge; the composite's inset is ~480 px wide, sharp
enough). Each post is one public-database record (~150 KB sealed + thumb ~6 KB). CloudKit public database storage is the
app's (not the person's iCloud): Apple's free allowance grows with active users; check the current numbers in CloudKit
Console > Usage before release (UNVERIFIED here). The composite has a sharp inset edge, so it may need a lower quality step
than a plain photo to fit 150 KB; test with real photos. Per person: one post a day for a year = ~55 MB; 20 people in a group
posting daily = ~1.1 GB a year. We promised photos do not expire, so this only grows. Options if needed later: lower to
100 KB for new posts, or a "posts older than a year become thumbnails" rule (would need a policy and privacy text change,
not in this plan).

## 6. Privacy label, permissions, App Review (C)

- Photos or Videos is already declared (not linked, App Functionality). Selfies are still photos: **we believe no label
  change** (Apple decides). We do no face detection, no Vision, and depth data is not enabled, so no face-data wording is
  needed. State in the review notes that groups are private and selfies are readable only by group members.
- Camera string: update wording only ("group"). No microphone string.
- App Review notes: add "Dual camera: one tap takes a back photo and a selfie; they are joined into one photo on the phone,
  stripped of metadata, sealed, and seen only by the group." Screenshots: add Share a Moment and Posted!.
- UGC rules unchanged (word filter on captions and comments, report/hide/delete, blur switch blurs the whole composite).

## 7. Fit with check-ins (F)

- A check-in never needs a photo. The Complete button, "Going to bed", weekly counts and sleep settling are unchanged.
- The Share a Moment sheet opens exactly where `PostSheet` opens today (after a check-in in a group, or for a personal
  habit when that prompt is on). Cancel changes nothing.
- Sleep habits: the prompt after "Going to bed" stays (a bedtime selfie fits); the post's day is the night key, as now.
- One post per day per group stays; posting again edits the same record (existing `rev`).
- The target row only offers groups I checked in to today; choosing another group posts to that group's record.
- Personal posts ("Only me") stay on the phone, as today; no Posted! group streak card for them.

## 8. Accessibility (E)

- Photo alt text is "Photo by <name>" for every post, because a composite carries no "dual" flag (no new field); the
  caption is read next.
- The capture page: every button has a label ("Take photo", "Switch to front camera", "Retake", mode buttons say their
  mode and "selected"). The countdown in the fallback is announced.
- Dynamic Type: cards and the detail page grow; the photo keeps its aspect; header rows wrap.
- Reduce Motion: no ribbon spring, no confetti; fades only.
- VoiceOver order on the card: name, time, habit, caption, photo, streak, likes, comments, More actions.

## 9. Open decisions for Christine

| # | Decision | Recommendation |
|---|---|---|
| D1 | One composite photo vs two images | **One composite** (no schema change, same storage; loses tap-to-swap and moving the inset) |
| D2 | Photo size | **Keep 150 KB**; check CloudKit Console usage before release |
| D3 | Caption 140 -> 200 characters (mockup shows /200) | **Keep 140 for 0.1** (the counter shows /140). Builds before the change cut longer captions to 140 on their screens, on read and write (not rejected), and Chinese or emoji hit the 420-byte cap first. Raising it needs 200 chars and ~600 bytes, in 0.2 |
| D4 | Replies and likes on comments | **Not in 0.1.** Both need new optional sealed fields (`FeedComment.replyTo`, a new key space for comment likes, since `ReactionsPayload.likes` is keyed by feed item). Older builds show replies as flat comments, and each reply counts toward the 5-comments-per-person-per-post cap. Build later as its own step |
| D5 | Posted! art: reuse the campfire hero vs new animal pixel scene | **Reuse hero art** now; new scene only if she makes or orders the art |
| D6 | 0.1 or after 0.1 | **Dual camera after 0.1.** It is new native camera code testable only on real phones, adds review risk, and must not hold up the 2-phone test (`docs/DEVICE_TEST.md`). Build B (Feed + detail restyle) is lower risk and could go first, even in 0.1 |
| D7 | Emoji row meaning | **Inserts the emoji into the caption** (no new data, no reactions) |

## 10. Effort and order (G)

| Build | Content | Size | Risk |
|---|---|---|---|
| A | Share a Moment page, dual camera (multi-cam + fallback), Front/Back/Photo, composite, Posted! screen | ~2 builds of work, real-phone test needed (simulator has no camera) | medium: camera session, thermal, permissions, orientation |
| B | Feed card and post detail restyle (no data change, but a new large-photo list with lazy loading and caching) | ~1 to 1.5 builds | low to medium |
| C (later, if D3/D4 yes) | 200-char captions, replies, comment likes | ~1-2 builds | medium: sealed-format change, mixed-build behavior |

Tests: unit tests for the compositor (inset size and position, output <= 150 KB, no metadata), the target-row rules, and
the Posted! view model; UI tests on the simulator with the Photo mode (library) and a fake capture source for Dual (an
injected `CaptureSource` protocol), screenshots of each screen. Real-phone list for multi-cam and fallback.

## 11. Review (2026-12-15)

A separate reviewer read this plan, the designs and the cited code. Applied: the Feed card today shows only a 56 pt thumb
(so Build B is a new large-photo layout with lazy loading, re-sized); caption limits are cut on read and write and the
420-byte cap; comment replies vs the 5-per-person cap; multi-cam is a device flag, format choice, `systemPressureCost`,
manual connections; mirroring, one aspect ratio, memory, interruptions, camera-denied state; the pending state on Posted!;
the card shows the poster's own streak, Posted! the group streak; alt text made one rule; privacy wording "we believe";
D6 now "dual camera after 0.1, Build B may go first". Not changed: the composite recommendation (D1) and 150 KB (D2).
