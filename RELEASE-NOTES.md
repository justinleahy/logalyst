# Release notes

Drafts of the App Store "What's New" text, newest first. Trim to fit when submitting.

## 1.2 (40) — Internal TestFlight

- Ask Logalyst recognizes drinks like “I just had a 12fl oz Angry Orchard”. You can adjust the standard
  drink count and confirm nutrition separately. Short replies like “12 fl oz” or “1 bottle” keep the
  drink and its size together.
- Check a saved food or choose the Crisp Apple label if it matches your bottle. You can also enter or
  scan a label, or look up nutrition through **Web search**. Review the search terms before sending.

### What to Test

- Try the drink example, then reply “12 fl oz” and “1 bottle”. Check that only one count is pending.
  Choose Crisp Apple to see its separate nutrition card. Log one entry and dismiss the other.
- Try “I had two 12 fl oz bottles of hard cider”. Tap **Look up nutrition**, check the variety and
  serving, and confirm the serving count before preparing a log. Try **Enter label** offline.
- Tap **Web search** in a new chat. Check the terms, dismiss the search, then try a public query and
  choose **Open in browser**.

## 1.2 (39) — TestFlight

- Ask Logalyst “What’s a good dinner to complete my nutrition for the day?” or tap **What fits my macros
  today?** Get meal and snack ideas based on your recorded calories, protein, carbs, fat and daily goals.
  Expand a choice to see portions and the estimates for your day. Ask for another option to keep going.
- Choose **Review nutrition** under a web result. Check or edit the serving and nutrients, then choose
  **Use for ideas** to compare it with other options, or **Prepare log** to review a Health entry.
- **Privacy update.** Reading a selected page's nutrition label requires separate approval. The website
  receives a request for that page. Your goals and records stay on your device. See
  [Optional web search](PRIVACY.md#optional-web-search) for details.

### What to Test

- Ask the dinner question, then say “I want to know a good option”. Check that you get different dinner
  choices and no log card. Try “Something with more protein” or “Under 500 calories”.
- Compare **Today’s macros** with Nutrition. Check that missing and partial totals are identified.
- Ask “Search the web for black beans and rice nutrition”. Review the terms, tap **Search**, then
  **Review nutrition**. Try **Read nutrition from page** and check the serving against the source.
  Use two results with complete macros to compare them. Confirm that History stays unchanged.
- Edit a serving count and choose **Prepare log**. Check the totals and source, then try **Dismiss**.
  Repeat with **Log** and check that History shows one entry with the reviewed amounts.

## 1.2 (38) — TestFlight

Ask Logalyst now offers 28 tools. On an iPhone with Apple Intelligence ready, open Log → ✦ to try them.

- Choose **Examples** in Ask Logalyst to start with an editable request. Log earlier measurements,
  include symptom duration or glucose meal timing, and log measured portions or several saved foods together.
- Find, correct or undo a log, repeat a meal, or save a new food or recipe. Review every change on a card.
- Check goal progress, compare periods and metrics, see nutrient sources and symptom patterns, or get a
  weekly report. Manage targets, reminders and quick-log presets, and ask about supplies.
- **Privacy update.** Ask Logalyst can search the web. Review the search box and tap **Search** to send its
  contents to DuckDuckGo. The app doesn't attach your other messages or Health records. See
  [Optional web search](PRIVACY.md#optional-web-search) for the request details.

### What to Test

- Ask “I drank 12 oz of water at 9 AM yesterday”. Check the time and amount, confirm, then ask “Change
  yesterday’s last water entry to 16 oz”. Check History before and after confirming the correction.
- Try “Save a food named Cocoa with 130 calories and 8 g protein per 250 mL”. After saving, ask “How many
  calories are in 125 mL of Cocoa?” The answer should be 65 kcal.
- Ask for a weekly report, compare two periods, and check the recorded days against Health.
- Tap **Search the web**, enter a public query and dismiss the card. Try again, edit the terms and tap
  **Search**. Check that you can open a source or edit the search.

## 1.2 (37) — TestFlight

Archived and uploaded to App Store Connect on January 1, 2027 from commit `023c972` using Xcode 27.3 and an
App Store Connect API key. App Store Connect reports the build as valid and **Ready for Beta Testing** for
internal testers. The archive and upload log are in `build/testflight-1.2-37/`.

All 327 unit and HealthKit tests, both assistant UI tests and the checks against the on-device model passed on
iOS 27.0, and the steps question was asked by hand in that simulator after adding steps in Health. Sleep and
heart rate were only checked for their arithmetic (the simulator has no such data), and iOS 26 and a physical
iPhone still need checking.

Ask Logalyst can now answer from Apple Health data that Logalyst doesn't log: steps, walking and running
distance, active energy, exercise minutes, flights climbed, heart rate, resting heart rate, heart rate
variability, blood oxygen, respiratory rate and sleep. The first such question brings up Health's permission
sheet for those types, read-only. Questions can also reach back up to a year ("this year", "the last 3 months"),
listed by month. When nothing comes back, or it's asked about something it can't read, the reply is the app's
own and says so, instead of the model's guess. The privacy policy and the Health permission text list the new
types.

### What to Test

- Log → ✦. Ask "How are my steps this year?". Allow the Health types it asks for, and compare the card with the
  Health app.
- Ask "How did I sleep this week?" and "What's my heart rate been this month?".
- Ask about something it can't read, like VO2 max. It should say so plainly.

## 1.2 (36) — TestFlight

Archived and uploaded to App Store Connect on January 1, 2027 from commit `e3b0f37` using Xcode 27.3, with an
App Store Connect API key because Xcode's account sign-in had expired. App Store Connect reports the build as
valid and **In Beta Testing** for **Vitals Log Internal**. The archive and upload log are in
`build/testflight-1.2-36/`, with dSYMs for the iPhone app, Watch app and both widget extensions.

All 323 unit and HealthKit tests passed on iOS 27.0 before the saved-food tests
were added; the 25 assistant logic tests (with those), the saved-food check against the on-device model and both
assistant UI tests passed after. The assistant was used by hand in the iOS 27.0 simulator. The iOS 26.5
simulator can't run the model on the build Mac, so iOS 26 and a physical iPhone still need checking.

Ask Logalyst is an assistant you can talk to, at the top of the Log tab on iPhones with Apple Intelligence
(iOS 26 or later). Say what to log and tap Log on the card it prepares, or ask how today, this week or this month
is going. It runs on your iPhone: what you say and the health data it reads aren't sent anywhere or kept. The
privacy policy has a new *Ask Logalyst* section saying so; no data handling changes otherwise.

### What to Test

- Log → ✦. Say "I drank 500 mL of water and I have a bad headache". Tap Log on both cards, then check History.
- Say "log my weight" without a number. It should ask for it, and prepare a card only once you give one.
- Ask "How am I doing today?" and "How much water did I drink this week?". Compare the cards with the Nutrition tab.
- Say something with a unit other than yours ("I weigh 82 kilos"). The card should use the unit you wrote.

## 1.2 (35) — TestFlight

Archived and uploaded to App Store Connect on January 1, 2027 from commit `2655a29` using Xcode 27.3.
App Store Connect confirmed **Testing** for **Vitals Log Internal** after processing.
The archive, upload log and test summary are in `build/testflight-1.2-35/`. The archive contains the full
887 × 1774 figure. Signatures and dSYMs match for the iPhone app, Watch app and both widget extensions.
All 296 unit and HealthKit tests and four diagram UI tests passed on iOS 27.0. All 18 focused unit tests and
the same four UI tests passed on iOS 26.5. Simulator checks covered direct taps on all 12 sites and the
guide in both light and dark mode. Live readings from the physical tape still need verification.

Each of the 12 tape measurements now has a close-up of where to wrap the tape. Tap **View diagram** to see the
full figure, compare nearby positions or choose a side. The guide is also available on the individual Waist and
Hip Circumference forms where supported.

### What to Test

- Open Log → Body Measurements → Tape Measurements → View diagram. Compare Waist and Abdomen on the figure.
- Tap your left upper arm on the front-facing figure, then tap Measure Left Upper Arm. Check the form and history.
- Type or hold a reading. Browse a different part in the guide, then close it and check the original part and value.

## 1.2 (34) — TestFlight

Archived and uploaded to App Store Connect on January 1, 2027 from commit `a63401c` using Xcode 27.3.
App Store Connect confirmed **Testing** for **Vitals Log Internal**. The archive and upload log are in
`build/testflight-1.2-34/`. Signatures and matching dSYMs were verified for the iPhone app, Watch app and both
widget extensions. All 293 unit and HealthKit tests passed on iOS 27.0. Manual simulator checks covered adding,
editing and deleting both local and Health entries. A live Bluetooth check with the physical tape is still needed.

Adds guided tape logging on iPhone to build 33. Enter any of 12 measurements manually or connect a RENPHO
RF-BMF01. Each body part has placement instructions, history and a trend chart. The CloudKit schema is unchanged.
Waist and, on iOS 27.3 or later, hips go to Health. Other tape measurements stay on this iPhone.

### What to Test

- Open Log → Body Measurements → Tape Measurements. Wake the tape, set it to centimeters and circumference
  mode, then tap Connect Bluetooth Tape and select ES-Tape.
- Compare a few readings with the tape display. Press the checkmark once, retract the tape and tap Save.
  Check that the held value stayed put and only one entry appeared.
- Measure both sides of an arm or leg. Check the separate histories and try editing an entry.
- Let the tape sleep, then extend it slightly and check that live readings resume. Try manual entry in inches.

## 1.2 (33) — TestFlight

Archived and uploaded to App Store Connect on January 1, 2027 (`build/testflight-1.2-33/Logalyst.xcarchive`) from
commit `82e109f`. Everything in 1.2 (32), and Apple Watch now shows and logs in the units the iPhone uses, in its app, complications and
controls. Before, it used its own Health preferences or region. Also adds tests for Supplies. All 278 unit and HealthKit
tests passed on the iOS 26.5 simulator; the UI suite wasn't run. In a paired iPhone and Watch simulator, changing
Water between fl oz and mL updated the open Watch entry screen. Complications weren't checked on a watch face. The
CloudKit schema is the same as 1.2 (32).

### What to Test

- Open Logalyst on the iPhone, then on the Watch. Check that the Water complication and entry screen use your unit.
- Change a unit in Options → Units and check that the Watch and its complications follow.

## 1.2 (32) — TestFlight

Archived and uploaded to App Store Connect on January 1, 2027 (`build/testflight-1.2-32/Logalyst.xcarchive`) from
commit `068fc25`. Everything in 1.1 (31) plus the Supplies tab. All 234 unit and HealthKit tests passed on the iOS
26.5 simulator before archiving; the UI suite wasn't run.

`Config/CloudKit-1.2.ckdb` adds `CD_Supply` and `CD_SupplyEntry`. Initializing the schema from the app in Development
changed nothing, and the schema was deployed to Production the same day, including 1.1's
`CD_Food.CD_millilitersPerServing`. Re-exporting both showed them identical. Syncing between two devices and the
arrival of a refill reminder haven't been tested.

### What to Test

- Add something you use up in Supplies, log uses and a refill, and check the amount left and the costs.
- Try each way of logging a use: the same amount, a typed amount, weighing the container before and after, and
  weighing a filled measuring device.
- After a few days of logging, check that the run-out date looks right and that the refill reminder arrives at 9 AM.
- With a second iPhone on the same Apple Account, check that supplies and their logs show up on both.
- On iPhone Duo's inner display, check that the Supplies tab reads well.

## 1.1 — Unreleased additions after build 26

C6 (food portions by volume) and C7 (missing-nutrition indicators) are implemented in source. The latest signed
unit/HealthKit run on iOS 27.0 passed **201 tests in 28 suites**. The latest Release simulator build passed for the
iPhone and Watch apps and both widget targets. The confirmed UI results and remaining visual-audit findings are recorded
below. These additions are not part of the previously uploaded build 26, and no new archive, upload, website
publication or schema deployment is claimed here.

### iPhone Duo inner display — October 25, 2026

When the screen is wide enough (iPhone Duo unfolded, or any iPhone in landscape), Log, History and Options show
their list beside the open screen in two equal halves, each with a compact title bar like a phone screen, and
Nutrition shows today's water and food beside the nutrient totals. Decided from the measured width, since iOS
reports a compact size class on the inner display and `NavigationSplitView` collapses there. Build 30's first
version gave the list 42% and lost a further 84 points in one pane to the floating tab bar's inset, which each
nested navigation stack hands its content whether or not it's beside the bar; the pane on the far side now ignores
that inset, and a date picker row too narrow for its label stacks it above the pickers. Checked in the iPhone Duo simulator on iOS 27.1 in both orientations, and the unit and UI suites
passed on the iPhone 18 Pro simulator afterwards (234 and 24 tests, 3 UI tests skipped as usual); not yet checked
on hardware.

### Verified in the unit/HealthKit run

The passing cases cover volume conversions and compatible import bases; explicit zero versus omitted values;
recipe ingredient coverage; Health metadata, editing and re-logging; daily totals; and a pre-volume SwiftData
store migrated on local disk. This local migration test does not establish an iCloud round trip or mixed-version
sync.

### UI and visual verification — October 3–4, 2026

- **Passed on iOS 27.0:** incompatible replacement asks for a serving amount; 180 mL logging supports U.S.
  and Imperial conversion and retains zero versus unknown nutrition when re-logged through Health.
- **Passed on iOS 26.5:** existing no-weight food logging, and composed-meal regression with a 447 kcal total
  and Save as Recipe.
- **Partial-nutrition UI passed on iOS 26.5:** 100 mg sodium with two missing ingredients; all-unknown fiber;
  missing counts reduced from two to one to zero when excluding ingredients; and a saved recipe reopened with
  its original two missing ingredients. The recipe editor also retained the partial-total presentation.
- **Reviewed:** default-size volume/partial-nutrition screenshots; largest-text Nutrition, History and hydration
  layouts were changed to stack. On iOS 27.0, populated History rows and the full Imperial volume label were
  manually verified at the largest size, including 180 mL displayed as 6.34 Imperial fl oz. Manual iOS 26.5
  inspection confirmed no-data hydration, an unavailable goal and a dash in the ring.
- **Intermediate text size fixed:** standard XXXL reproduced a wrapped Imperial label after the initial
  default/largest checks. Amount and unit controls now stack above the default text size. Manual XXXL
  verification showed the full Imperial label, 6.34 fl oz amount and stepper clearly; the 201-test unit/HealthKit
  run and four-target Release simulator build passed again after this narrow change.
- **Save stability:** food and recipe editors now save to disk before dismissing. A failed save restores that
  editor's previous saved data and shows an error while leaving the editor open for another attempt.
- **Accessibility/relaunch scenario passed:** immediate termination and relaunch preserved the saved recipe,
  including its 100 mg partial total at the largest text size. Interaction, description, trait and hit-region
  assertions passed at default and largest sizes.
- **Visual-audit caveat:** the preceding system audit flagged volume Dynamic Type/clipping and near-threshold
  default-size contrast. The full system audit was not rerun after the intermediate-size fix; its raw findings
  remain recorded. Reviewed default/largest screenshots show full labels, values and partial/unavailable text.
  The passing scenario does not establish a blanket clean visual audit.

### What to test next

- **Measured liquids:** give a food a serving volume and log 180 mL against a 100 mL serving; each known
  nutrient should scale by 1.8. Switch between mL, U.S. fluid ounces and Imperial fluid ounces and check that
  the physical amount stays the same. Weight ounces are separate. Test barcode, label and published-source
  imports; missing or ambiguous volumes must stay serving-based until reviewed, without assuming a density.
- **Volume preservation:** log, edit and log a volume portion again; add it to a meal and save it in a recipe.
  Replacing it with a food without a compatible basis must ask for a serving amount. A finished recipe remains
  serving-based even when its ingredients have volumes.
- **Zero and unavailable nutrition:** save an explicit zero and leave another nutrient blank. Check both after
  editing and re-logging. Combine one ingredient with known sodium and two without it: the summary should show
  the known subtotal and two missing ingredients. Excluded and zero-portion ingredients should not count.
  A wholly unknown nutrient is unavailable, and a saved recipe must retain partial coverage.
  A food with no known nutrients cannot be logged directly. Add nutrition, leave it out, or save it with
  ingredients that have nutrition as a recipe; the recipe must preserve its missing-ingredient coverage.
- **Daily and compact views:** check Nutrition, widgets and spoken totals with no data, partial food data, and
  older or other-app records. Empty Health results do not prove zero intake or distinguish denied read access.
  Missing or partial data must not produce a completed-goal or under-limit success message.
- **Upgrade and mixed versions:** test local-only use and two iPhones sharing iCloud. Older app versions can
  drop volume or coverage metadata and may discard explicit zeros when rewriting records. Re-review affected
  portions and nutrients after those edits; the new version cannot recover information that was dropped.

### Remaining distribution gates

- `Food.millilitersPerServing` is an optional encrypted `Double`; the schema declaration is
  `CD_Food.CD_millilitersPerServing: ENCRYPTED DOUBLE`. The checked-in schema has been updated. Verify its import
  into Development and deployment to Production before distributing a build with these additions.
- Physical-device, iCloud round-trip, mixed-version and accessibility checks remain open. No current-device
  or iOS 27.2 beta Apple Health comparison was performed for C6/C7. The documentation check found no established
  equivalent of either complete workflow; it does not clear the hands-on release gate.

## 1.1 (31) — TestFlight

Archived and uploaded to App Store Connect on October 25, 2026 (`build/testflight-1.1-31/Logalyst.xcarchive`)
from commit `9a614df`. Supersedes
build 30's inner-display layout after the owner tried it on an iPhone Duo: the two panes are now equal halves with
compact title bars, the pane away from the floating tab bar no longer loses 84 points to its inset, the list's
title no longer truncates, and a too-narrow date row stacks its label (see
[iPhone Duo inner display](#iphone-duo-inner-display--october-25-2026)). Checked in the iPhone Duo simulator in
both landscape orientations; the unit and UI suites were not rerun for this change. Two upload attempts failed
with `Failed to Use Accounts` because the keychain's Xcode token had lapsed again since build 30's upload
(`export-failed-1.log`, `export-failed-2.log`); the third went through after signing into Xcode › Settings ›
Accounts again (`export.log`). That token seems to lapse within a couple of hours, so expect to sign in before
each upload.

### What to test on iPhone Duo

- Unfolded, in either landscape, each of Log, History and Options should show two equal halves with compact
  title bars, and the list's title should read in full. Nothing should sit under the floating tab bar except the
  pane beside it.
- Pick a metric: the form should fill its half, and the Date & Time row should show the label above the pickers
  rather than clipped.
- Folded, or any iPhone upright, each tab should be a single stack again.

## 1.1 (30) — TestFlight

Archived and uploaded to App Store Connect on October 25, 2026 (`build/testflight-1.1-30/Logalyst.xcarchive`)
from commit `c2bd416`. Includes everything in build 29 plus the
[iPhone Duo inner display layouts](#iphone-duo-inner-display--october-25-2026) and landscape support on iPhone.
The unit and UI suites passed on the iPhone 18 Pro simulator before archiving. The first upload attempt failed
with `Failed to Use Accounts` because the keychain had no Xcode token for the Apple ID; it went through after
signing into Xcode › Settings › Accounts (`build/testflight-1.1-30/export-failed-1.log`, then `export.log`).
Build 29, uploaded earlier the same day, has the security follow-up fixes but not these layouts.

### What to test on iPhone Duo

- Unfold the phone on each tab: Log, History and Options should show their list beside the open screen, and
  Nutrition two columns. Fold it, or hold any iPhone upright, and each should be a single stack again.
- Pick a metric, save an entry, and check the detail pane returns to its placeholder and the list stays put.
- Rotate while an entry is open: the selection is cleared when the layout changes between panes and a stack.
- Any iPhone in landscape now gets the same two panes, since the choice is by width.

## 1.1 (28) — Archived, not yet uploaded

Prepared October 8, 2026. Includes everything in build 27 plus the three Low-severity fixes from the
[October 8 follow-up security review](SECURITY-REVIEW.md#follow-up-review--october-8-2026): HealthKit history
paging that counts only this app's entries toward the limit (LR-1), generic reminder notifications with a
"Show Health Details in Notifications" opt-in (LR-2), and per-serving garbage ceilings on imported nutrition with
no cap on totals (LR-3). The unit/HealthKit run passed **234 tests in 37 suites** on the iPhone 18 Pro simulator.

- **Archive:** `build/testflight-1.1-28/Logalyst.xcarchive`, Release, 1.1 (28), `** ARCHIVE SUCCEEDED **`
  (`build/testflight-1.1-28/archive.log`).
- **Export: blocked.** `xcodebuild -exportArchive` failed with `No Accounts` / `No signing certificate "iOS
  Distribution" found`; the keychain is missing the Xcode token for the Apple ID. Sign into Xcode › Settings ›
  Accounts, then rerun the export and upload commands from the README with the `testflight-1.1-28` paths.
- **CloudKit schema:** on October 8 a fresh `cktool` export showed `CD_Food.CD_millilitersPerServing` in
  **neither** Development nor Production, so build 27 shipped with that gate open. The checked-in
  `Config/CloudKit-1.1.ckdb` was imported into **Development** and verified by re-export
  (`build/testflight-1.1-28/cloudkit/`). **Production still lacks the field**; deploy it from CloudKit Console's
  **Deploy Schema Changes** before distributing build 28, then re-export Production to confirm.
- Physical-device, iCloud round-trip, mixed-version and accessibility checks remain open.

## 1.1 (26) — TestFlight

### What to Test

This beta adds food logging by weight, editing logged foods, building and correcting meals, restaurant
nutrition lookup for meal photos, preset buttons on Apple Watch, saved-food Shortcuts, and first-run setup.

- **Upgrade and sync:** update from 1.0 without deleting the app. Confirm your foods, recipes, favorites,
  presets and goals are still there. Edit a food's serving weight and check it on a second iPhone using the
  same iCloud account. Also test with iCloud unavailable. If one phone still runs 1.0, check both phones after
  editing a recipe there: the older version does not preserve ingredient weights.
- **Weighed food:** enter a serving weight, then log in grams and ounces. For a food with 200 kcal per 100 g,
  logging 35 g should save 70 kcal to Health. Check barcode and label imports, and existing foods whose serving
  text includes a weight. Volume-only servings should not acquire a guessed weight.
- **Corrections and meals:** edit a logged food's amount, meal and time; check History, Nutrition and Apple
  Health for one corrected entry and the expected totals. Build a meal, add or replace foods, leave an item out,
  and save it as a recipe. Check that old logged entries keep their original nutrition.
- **Meal photos:** on an iOS 27 iPhone with Apple Intelligence available, try real Chipotle photos and a second
  restaurant. Check published nutrition, serving sizes, double portions and source links. Resolve ambiguous
  foods and confirm hidden ingredients before logging. Try offline lookup and retry; estimates must remain
  labeled. Photo analysis is on-device; restaurant lookup sends the brand to Apple Maps and reads its website.
- **Watch and Shortcuts:** change presets on iPhone and use them on Watch, including 330 mL followed by a turn
  of the Digital Crown. Run saved-food and last-meal Shortcuts with Siri, including after renaming or deleting
  a food. Check Health access denied, large text and VoiceOver on the new screens.

Send feedback through TestFlight with your device, OS version, steps, expected result and actual result.

### Distribution prerequisites

- **Verified for the uploaded build 26:** the production schema for `iCloud.com.justinleahy.HealthLogger`
  included `Food.gramsPerServing`, `Food.uuid` and `Recipe.uuid`, all optional encrypted fields. After the owner
  deployed them, Production was exported and matched Development and the schema file as it existed then.
  The current `Config/CloudKit-1.1.ckdb` also declares serving volume, which that deployment did not include.
  TestFlight uses Production; deployment of the new field remains a separate gate above.
- Physical-device and two-device iCloud checks above remain beta test work; simulator results do not establish
  that they pass. See `ROADMAP.md` for the remaining public-release gates.

Build-26 schema preparation on October 3: exported Development and Production with `cktool`; both were
missing the three new fields. Validated and imported the then-current `Config/CloudKit-1.1.ckdb` into
**Development only**, then exported both environments again to verify exactly these additions and no change
to Production:

- `CD_Food.CD_gramsPerServing`: `ENCRYPTED DOUBLE`
- `CD_Food.CD_uuid`: `ENCRYPTED STRING`
- `CD_Recipe.CD_uuid`: `ENCRYPTED STRING`

All existing fields, indexes and permissions were preserved. The owner deployed these changes with
CloudKit Console's **Deploy Schema Changes**; a fresh export verified all three fields in Production.
Schema snapshots, including `production-deployed.ckdb`, are in `build/testflight-1.1-26/cloudkit/`.
The simulator's iCloud key-trust failure prevented automatic initialization;
`cktool` provided the schema-management path without changing the app or requiring device Developer Mode.

### Build verification — October 3, 2026

- Xcode 27.0 (27A266a): Release archive succeeded. The iPhone app, Watch app and both widget extensions are
  version 1.1, build 26; their signatures and matching dSYM UUIDs were verified. Debug test hooks are absent.
- Final simulator run: **153 passed, 0 failed** (151 unit/HealthKit tests, plus the branded-meal and published-food
  replacement UI tests), on iPhone 18 Pro / iOS 27.0 (24A434). The preparation run also passed four UI smoke tests
  for weighed logging, editing, meal composition and skipping onboarding.
- Code validation caught and fixed incorrect acceptance of published nutrition with mismatched units,
  neighboring nutrient values or bounds such as `< 1 g`. Three regression tests cover the fix. The replacement
  UI test now scopes results to its sheet instead of matching older logged foods behind it.
- App Store Connect export and Apple's validation both succeeded. The exported IPA has an Apple Distribution
  signature, production CloudKit/push entitlements and debugging disabled. Version **1.1 (26)** was uploaded
  successfully on October 3, 2026; Xcode reported `Upload succeeded` and `Uploaded package is processing`.
  Processing completed, and App Store Connect shows **1.1 (26) — Testing** in **Vitals Log Internal**
  (one existing tester). The group's automatic Xcode distribution assigned the build. The What to Test
  notes above were saved and verified after reloading the build page. No external testing groups exist;
  the build has not been submitted for external beta review. The 1.0 App Store submission remains
  Waiting for Review. Upload log: `build/testflight-1.1-26/upload.log`.
- Local artifacts: `build/testflight-1.1-26/Logalyst.xcarchive`, `build/testflight-1.1-26/export/HealthLogger.ipa`,
  `build/testflight-1.1-26/VerifiedTests.xcresult`, and `build/testflight-1.1-26/validation-verified.log`.
- IPA SHA-256: `abcf37f5f2f705fa7e3f2d2e1e18a6870a99bc94c0104ca6001d30e7238d4c8d`.
- Deployment of build 26's three schema fields was subsequently verified with a fresh `cktool` export. Physical-device testing,
  real meal photos, Siri and two-device iCloud synchronization remain unverified.

## 1.1 (draft)

Editorial note (not App Store copy): C5, restaurant and brand nutrition lookup, is implemented and was checked against real restaurant websites in a simulator, but not yet with a real meal photo or on a device (see `ROADMAP.md`). C6 and C7 are implemented with the simulator checks recorded above; visual-audit follow-up and the device/iCloud gates remain open. Recheck these bullets against validation before publishing.

- **Log food by weight.** Give a food its serving weight and log it in grams or ounces: 35 g of a food measured
  per 100 g logs exactly that. Barcode lookups and label scans fill in the weight when the serving is in grams.
- **Measure liquid food portions.** Give a food its serving volume and log in mL, U.S. fluid ounces or Imperial
  fluid ounces. Keep the measured amount when editing, logging again or adding it to a recipe.
- **See what's missing.** Keep known zeros separate from unavailable nutrition. Meals and recipes show partial
  nutrient totals and missing ingredients, while daily and compact totals identify incomplete data.
- **Fix logged food.** Tap a food in History or Nutrition to change how much you had, the meal, or the time. If an
  edit is interrupted, Logalyst finishes it next time instead of logging it twice.
- **Build a meal.** Start a meal from several of your foods with New Meal, and add a food you missed or swap one
  that's wrong on any meal screen, including a photo of a meal.
- **Restaurant nutrition for meal photos.** Add the restaurant or brand to a photo of your meal, like Chipotle,
  and Logalyst finds the nutrition it publishes on its website and uses it for each part of the meal, scaled to
  what you had, with a link to the source. Choose between foods that look alike, confirm ones hidden under the
  rest, and fall back to on-device estimates when a food isn't listed or you're offline.
- **Presets on Apple Watch.** Your preset amounts now appear as buttons when you log on the Watch.
- **Privacy policy update:** food entries in Health and saved foods now include an optional serving weight or
  volume, and food entries retain nutrition coverage. An edit in
  progress is noted on your iPhone until it finishes. When you look up a restaurant's or brand's nutrition, its
  name goes to Apple Maps to find its website, which Logalyst reads like a browser, blocking advertising and
  analytics services; your photo and what you ate stay on your iPhone. Looked-up foods keep their source.
