# Logalyst

An iPhone + Apple Watch app for logging health data that Apple Watch doesn't capture. Entries go to Apple Health
(HealthKit) when it has a matching type. Other tape measurements stay on the iPhone.

## What you can log

| Category | Metrics |
| --- | --- |
| Vitals | Blood pressure, blood glucose (with before/after meal), body temperature |
| Body | Weight, body fat %, lean body mass, [12 tape measurements](#tape-measurements) |
| Intake | Water, caffeine, alcoholic drinks, calories, protein, carbs, fat, saturated fat, sugar, fiber, cholesterol, sodium |
| Symptoms & events | 18 symptoms with severity (and optional duration), inhaler use, toothbrushing (duration), sexual activity (with protection used) |

- **Favorites:** swipe right on a metric (or touch and hold it on iPhone) to star it and pin it to the top of the
  Log list. Favorites sync between iPhone and Watch; if both change at once, the latest edit wins.
- Units follow your Health app preferences (e.g. lb vs kg, mg/dL vs mmol/L) unless you pick one in the
  **Options** tab, and you can switch per entry.
- Measurements like weight and blood pressure are prefilled with your last reading.
- **Presets:** tap a preset amount on an entry screen to fill it in. Type an amount and tap *Save as Preset* to add
  your own (up to 6 per unit, for any number metric), touch and hold one to remove it, or restore the defaults.
  Presets are kept per unit, so a 330 mL preset doesn't show when you enter fl oz. The Water widget's buttons use
  your first water presets, and they're edited on the iPhone and sent to the Watch.
- **Nutrition** tab tracks today's water against a daily goal (with a progress ring and a
  list of today's water to tap and fix or swipe away), shows calories, macros, sugar, fiber, cholesterol, sodium and caffeine against daily
  targets or limits, and charts any intake metric over the last 7 days. Totals include data other apps
  save to Health. Tap the target button to edit goals.
- **Log reminders:** in **Options → Log Reminders**, add a reminder for any metric, such as water, blood pressure
  or weight. Each one comes at set times of day, or whenever you haven't logged the metric for a while (1 to 12
  hours) between the times you pick. They repeat every so many days, on chosen weekdays every so many weeks, or on
  chosen dates (or a weekday like the last Friday) every so many months. Logging the metric anywhere (the app,
  widgets, Siri, the Watch or other apps) skips a set-time reminder that's already been answered or pushes the next
  not-logged one back. Metrics with a daily target, like water, can stop for the day once it's reached, and their
  reminders show how much is left. Touch and hold a reminder to log a quick-log amount (your first preset, e.g. a
  glass of water) without opening the app, or tap it to open the metric. Reminders are scheduled on the iPhone
  ahead of time and show on the Watch while the iPhone is locked. Water reminders set up in earlier versions carry
  over.
- **Suggest Goals:** in the goals sheet, estimates water, calories, protein, carbs, fat, sugar and fiber from your weight,
  height, age and sex (read from Health when set, otherwise typed in), activity level, and whether you want to
  lose, maintain or gain weight. Calories burned at rest come from Apple Health's resting energy when there are at
  least 3 days of it in the last two weeks (the median day, so days the Watch was off for a while don't lower it;
  you can turn this off), otherwise from the Mifflin–St Jeor equation. Protein is 1.6 g/kg (1.2 g/kg to maintain),
  capped at 35% of calories. Fat is 30% and carbs are the rest. Sugar stays under 10% and fiber is 14 g per
  1,000 kcal. Losing weight takes off up to 500 kcal (never more than 20%, or below 1,200/1,500 kcal), and
  gaining adds 300 kcal. Water is the US National Academies' adequate intake from drinks (2.2 L for women, 3.0 L
  for men, 2.6 L otherwise; about 80% of total water, since food supplies the rest) plus 250 mL to 1 L for
  activity, and doesn't change with the weight goal. It only suggests goals for adults, and nothing changes until
  you tap *Use These Goals*. The caffeine, saturated fat, cholesterol and sodium limits aren't touched.
- **Foods:** save foods with their nutrition per serving (My Foods), then log them by the serving. Each one is
  saved to Health as a single food entry, so Health shows it by name and History lists it once. Each food is
  logged at a meal (breakfast, lunch, dinner or snack), which follows the time until you pick one, and the
  Nutrition tab lists today's food by meal. Scan a
  barcode to jump straight to a saved food, or to fill in a new one from
  [Open Food Facts](https://world.openfoodfacts.org), a free, open food database. You can also type the number
  if the camera can't read it. Saved foods are kept on the iPhone and synced through iCloud (see below).
- **Nutrition labels:** *Scan Nutrition Label* (in the Nutrition tab, or under ＋ in Add Food) photographs a
  nutrition facts panel, or reads a photo you choose, and fills in a new food from it: the serving size and each
  nutrient it lists. Tap *Scan Label* in the food editor to fill in a food you're already making, such as one
  whose barcode isn't in Open Food Facts. Text is read on the iPhone with Apple's Vision framework, and photos
  aren't kept. It reads US, Canadian and European labels. For European ones it uses the per 100 g column, scaled
  to the serving size when the label gives one in grams (or mL for drinks), and works out sodium from salt. Check
  the amounts before saving, since print can be misread.
- **Logging food again:** *Add Food* starts with your recent meals (two or more foods at the same meal) and the
  foods you've logged in the last 30 days. Tap ⊕ to log one again now, as much as last time, or tap the row to
  change the servings, meal or time first (a meal lets you leave foods out). Swipe right on a food in History
  or the Nutrition tab (or touch and hold it) to log it again, and swipe right on a saved food to make it a
  favorite, which keeps it at the top of My Foods. Recents come from Health, which also stores each entry's
  servings, serving size, brand and meal, so they work even after the saved food is deleted.
- **Photo of Meal** (iOS 27 or later with Apple Intelligence on): take or choose a photo of a meal, and Apple
  Intelligence's on-device model lists each food and drink with the amount shown and its estimated calories,
  macros, sugar, fiber and caffeine. Foods named like one of your saved foods or recipes use your nutrition
  instead. Check and adjust them on the meal screen (servings, leaving foods out, meal and time) before logging,
  or save them as a recipe. A photo from your library is logged at the time it was taken. Nothing leaves the
  iPhone, and the button only appears where the model is available.
- **Recipes:** in *Add Food*, tap ＋ and *New Recipe* to combine servings of saved foods into a dish, and say how
  many servings it makes. It's logged by the serving like any food (e.g. "1/4 recipe"), and saved to Health as
  one food entry with the per-serving nutrition, so it shows in Recent and can be logged again. You can also
  save a recent meal as a recipe from its screen. Ingredients are copies, so editing or deleting a saved food
  later doesn't change recipes made with it.
- **Supplies** tab tracks things that aren't health data and run out, like coffee pods, detergent or pet food. Each
  item is logged in one of two ways:
  - *Each Use*: tap **Use** whenever you use some. The amount left and the average over the last 90 days predict when
    it runs out. For things used in varying amounts, like grams of a fluid, **Use** can ask for the amount, for what
    the container weighs before and after (the next use starts from the last reading), or for what a filled measuring
    device weighs, subtracting its empty weight. Each use shows what it cost. *Set Amount Left* corrects it, counting
    the difference as used.
  - *Refills Only*: just log when you buy more. The prediction comes from how long the last few refills lasted.

  Refills can have a cost, which gives the cost per use, the estimated cost per month (at the last price you paid)
  and a chart of what you spent over the last 6 months. A reminder comes at 9 AM a number of days you choose before
  an item runs out, once per refill. Supplies are kept on the iPhone and in iCloud, not in Health, so they don't
  show in History, on the Watch or in widgets.
- **iCloud:** saved foods, recipes, supplies and settings (units, goals, favorites, presets, log reminders and Suggest
  Goals answers) sync to the app's private database in the user's iCloud account, with every field end-to-end
  encrypted (CloudKit encrypted values), so they carry over to a new or second iPhone. The most recent edit to
  a setting wins. Without iCloud they stay on the device. The Health app handles sync for entries saved to Health.
  Local tape measurements stay on this iPhone. The Watch still gets its settings from the iPhone.
- **History** tab lists everything logged from either device; swipe to delete, or tap an entry to fix it. Health
  can't change a saved entry, so editing saves the corrected one and then deletes the original. Foods can't be
  edited, only deleted or logged again.
- **Widgets** (iPhone Home Screen, Lock Screen and Control Center):
  - *Water*: today's water against your goal, with buttons that log a glass without opening the app.
  - *Nutrition*: calories and nutrients against your daily goals. On the Lock Screen it shows a calorie gauge,
    or calories with protein, carbs and fat.
  - *Quick Log*: your favorites (or a few common metrics until you star some); tap one to open its entry screen.
  - *Metric*: pick any metric to see its latest reading, or today's total for intake.
  - *Log Water* and *Log Metric* controls for Control Center and the buttons at the bottom of the Lock Screen.
    Log Metric opens the entry screen for the metric you pick.
- **Siri and Shortcuts** (iPhone and Apple Watch):
  - *Log Water*: "Log water in Logalyst" logs a glass (your smallest water preset) in your unit. In Shortcuts you
    can set any amount and unit.
  - *Log Water Serving*: "Log 16 ounces of water in Logalyst" (or 8, 12, 20, 24 or 32 oz, 250, 330, 500 or
    750 mL, or a liter) logs it in one sentence. Siri phrases can't hold any number, only choices from a list.
  - *Log Metric*: "Log my weight in Logalyst" (or blood glucose, caffeine, or any other metric logged as a
    number that the device offers) asks for the value in your unit, then saves it. In Shortcuts you can set the
    value and unit, which makes automations like "log 95 mg of caffeine when I arrive at the coffee shop" possible.
  - Every phrase has to include the app's name. Siri says what was saved and, for intake, today's total. Like
    the widgets, these ask you to unlock first.
- The app handles `healthlogger://log/<metric ID>` and `healthlogger://nutrition` links, which the widgets and
  controls use, and `healthlogger://supplies`.
- **Complications** on Apple Watch: the Metric widget, showing a metric's latest reading or today's total.
  Tapping it opens that metric's entry screen. For water and caffeine it shows a ring toward your daily goal.
  Goals are set on the iPhone and reach the Watch the next time the Watch app opens.
- **Controls** on Apple Watch (watchOS 26 and later): *Log Water* logs a glass of water in your unit without
  opening the app, and *Log Metric* opens the entry screen for the metric you pick. Add them to Control Center.
- Widgets read Health directly. While the phone is locked, Health can't be read, so they show the last values
  they read (daily totals reset at midnight). Logging from a widget asks you to unlock first.
- Every Health sample is tagged `HKMetadataKeyWasUserEntered`, including readings you review and save from a tape.
- **Tip Jar:** in **Options → Tip Jar**, optional tips (consumable in-app purchases) support the app. They don't
  unlock anything.

## Tape measurements

On iPhone, open **Log → Body Measurements → Tape Measurements**. Choose a body part and follow the placement
hint. The sequence is neck, shoulders, chest, waist, abdomen, hips, then left and right upper arms, thighs and
calves. Each side has its own history. You can search Log for a body part to start there.

1. Type a measurement, or wake a RENPHO RF-BMF01. Set the tape to **centimeters** and **circumference mode**.
   Tap **M** to change units or hold it to switch modes. Close any other app connected to the tape.
   Tap **Connect Bluetooth Tape**, allow Bluetooth access and select **ES-Tape**.
2. Extend the tape and compare the live reading with the display. Press the tape's checkmark button or tap
   **Hold Reading**. The value stays put when the tape retracts. **Retake** clears it.
3. Choose cm or in, check the date and tap **Save**. Only Save logs an entry. Tap the next body part to keep
   measuring on the same connection. If the tape falls asleep, extend it slightly to help it reconnect.
4. Review the chart and entries for each body part below the form or open **History**. Tap an entry to correct
   it or swipe to delete it.

Waist measurements go to Health, as do hips on iOS 27.3 and later. Their individual Health entry forms also
accept tape readings. Other measurements use a protected local file marked for exclusion from backups. They
don't sync to iCloud or another phone. Hip entries made on earlier iOS versions remain visible and editable
on the original phone after an upgrade. Local measurements follow **Options → Units → Waist Circumference**.

The read-only adapter follows the [observed ES-Tape protocol](https://github.com/akunopaka/smart-e-tape-measure-web-bluetooth/blob/main/docs/protocol.md).
It accepts metric notifications and can display inches alongside the centimeter reading. Other unit codes
are unverified. The [RF-BMF01 manual](https://renpho.com/pages/005) describes a 2.1 cm difference between
length and circumference modes. Logalyst uses the reported value without applying an additional offset.
No raw packets or Bluetooth identifiers are saved.

Run the **HealthLogger** scheme's tests with **Product → Test** on an iPhone simulator. To verify the radio
on a physical iPhone, compare several lengths with the tape, press the button once, retract, and check that
Save adds one entry. Switch sides and verify the previous value is cleared. Allow an idle disconnect, wake the
tape, and check that a new live reading arrives. Delete any trial entries.

## Running it

1. Open `HealthLogger.xcodeproj` in Xcode 27.3 or later. The hip circumference type needs the iOS 27.3 SDK.
2. For **all four** targets (`HealthLogger`, `HealthLoggerWatch`, `HealthLoggerWidgets` and
   `HealthLoggerWatchWidgets`), open *Signing & Capabilities* and pick your Team.
   If Xcode says the bundle ID is taken, change the `com.justinleahy` prefix on every target (the Watch target's
   `WKCompanionAppBundleIdentifier` build setting must match the iPhone app's bundle ID, and each widget
   extension's ID must start with its app's ID). The apps and widgets share settings through the
   `group.com.justinleahy.HealthLogger` app group; if you rename it, update `AppGroup.id` in
   `Shared/AppGroup.swift` and the four entitlements files in `Config/`.
3. Select the `HealthLogger` scheme and your iPhone, then Run. The Watch app installs through the Watch app on
   your iPhone (or run the `HealthLoggerWatch` scheme directly on your watch).
4. Approve the Health permission sheet on first launch (on each device).
5. The Tip Jar loads its tips from `Config/TipJar.storekit` when run from Xcode, so they can be bought for free in
   testing. For TestFlight and the App Store, create consumable in-app purchases in App Store Connect with the
   product IDs in `TipJar.productIDs` (`HealthLogger/TipJar.swift`).

## Adding a metric

Everything is driven by the catalog in `Shared/Metric.swift`. Add a `Metric` entry with its HealthKit
identifier and unit options (plus an optional `dailyGoal` for intake metrics), and it will appear in the log list, permission request and history on both devices.

## Layout

```
HealthLogger/        iPhone app (Log, Entry, Nutrition, Supplies, History, Options screens)
HealthLoggerWatch/   Watch app (Favorites, Digital Crown entry)
HealthLoggerWidgets/ iPhone widget extension (Water, Nutrition, Quick Log)
HealthLoggerWatchWidgets/  Watch widget extension (complications)
AppShortcuts/        Siri phrases, compiled into the iPhone and Watch apps
Widgets/             Metric widget, Log Water and Log Metric controls, and widget helpers, compiled into both
                     widget extensions
Shared/              Metric catalog, HealthStore (HealthKit read/write), NutritionGoals, DeviceSync
                     (favorites and goals, Watch ↔ iPhone), app group settings, and the logging intents Siri, Shortcuts,
                     widget buttons and controls run, compiled into every target
Config/              Entitlements and the widget extensions' Info.plists
```
