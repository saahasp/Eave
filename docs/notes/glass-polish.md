# Liquid Glass and polish (2.5, Stream C)

This stream adopts Liquid Glass on the floating surfaces and polishes motion, Dynamic Type and accessibility. It changes no provider ownership, sync semantics, schema, dependencies, entitlements or permissions. Calendar writes still go through the same approval checks and draft review.

## Shared

- `DesignSystem.swift` gains `jGlass(in:tint:interactive:)`. It applies `glassEffect` and adds a visible border under Increase Contrast. It also gains `JFont.field` for the command bar's search field and `JMotion.replace`, which is a blur replace, or no transition under Reduce Motion. No existing token changed.
- `EaveDomain` adds `NotchMotion` (the reveal curve), `TimerReadout.notchNeedsLiveTime` and `CalendarDragSnap` (15-minute snapping), covered by `GlassPolishTests`.

## Notch

- **Glass:** the detached panel and tab on an unnotched display are Liquid Glass. Panels attached to the hardware notch stay black. The module strip is a `GlassEffectContainer`. The selected module sits on one tinted, interactive glass shape with a shared `glassEffectID`, so it morphs to the new button when the module changes.
- **Reveal:** opening and closing, and module size changes, now advance once per display refresh on the screen's display link. Before, a 16 ms or 12 ms `Task.sleep` loop drove them. Opening follows a critically damped spring over 0.34 s, which starts fast and settles without overshoot. Closing uses an ease-in-out over 0.18 s. A watchdog finishes the animation if the display stops delivering frames. Reduce Motion and **Animate changes** still skip the motion.
- **Module switch:** the content blur-replaces, and there's no transition under Reduce Motion or with animation off.
- **Display clock:** the notch now requests per-second time only while the closed tab shows the digits or the open panel shows Focus. Before, it requested it whenever any notch surface was visible. Only `CompactFocusDigits`, which holds the digits and progress line, observes the ticking value, so the rest of the closed tab no longer rebuilds every second. The tab's VoiceOver value reads the end time while running and the time left while paused, and the open Focus module still reads the exact time remaining.
- **Accessibility:**
  - The "due within 24 h" dot is now a clock symbol, so it differs from overdue in shape as well as color.
  - The completion highlight pulses twice (about 1.2 s) instead of five times.
  - A VoiceOver announcement, such as "Focus complete. Break time", posts once per completion.
  - The module strip is a labelled group, "Notch modules".
  - The task badge's unavailable state shows a checklist symbol instead of "J".
  - The disabled "Completion unavailable" menu item is gone. The row's help tag explains instead.
- **Tokens:** the expanded panel uses `JFont` and `JSpace`. The closed tab keeps its fixed sizes because they set the hardware-notch geometry.

## Command bar

- The command bar has a full-bleed glass background. Its panel is now non-opaque with a clear background (two lines in `CommandPanel.swift`), and the window clips the glass to its corners.
- Fixed sizes such as 19-point text, heights of 61, 37 and 38 points, and 17 or 19 points of padding are now `JFont` and `JSpace` roles, so rows and the header grow with Dynamic Type.
- Selected rows keep `.isSelected` and unselected rows drop it. The selected row's tint is stronger under Increase Contrast.
- Prominent buttons use `.glassProminent`.

## Menu bar

- The glance section renders on the first pass, so the window opens at its final height. It uses a `TimelineSchedule` that emits one entry while the window is closed and every minute while it's open.
- **Start focus** and **Pause or Resume** use `.glassProminent`. Start uses the accent and Pause keeps the phase color.
- Overdue relative times get an exclamation symbol as well as red.

## Focus and Countdowns

- **Countdowns:** the page is cardless like Today and Calendar: a control row, then **Upcoming**, **Past due** and **Completed** under `JSectionHeader` with counts.
- **Countdown rows:** rows use `jRow` padding and hover with pressed and focus feedback, and dividers are gone. Today's Countdowns section shares these rows.
- **Deadline badge:** the badge is a JChip-style capsule with tabular digits, and when passed it shows an exclamation symbol and red.
- **Buttons:** the Today Focus start button uses `.glassProminent` in the accent instead of a cyan prominent button. `FocusActions` primary buttons use `.glassProminent` with their existing phase tint.
- The unused `PhaseReadout` is removed.

## Calendar

- **Drag and resize:** moving and resizing an editable event now follows the pointer live. Both snap to 15 minutes, and moves snap to whole days across columns. A floating glass label shows the new time, such as "3:15 PM – 4:15 PM" or "Until 4:30 PM", and the dragged block draws above its neighbors with a light shadow. Release proposes the change through the existing draft sheet, the same as before.
- **VoiceOver:** editable events have the actions **Move 15 minutes later**, **Move 15 minutes earlier** and **Extend 15 minutes**. Each opens the same draft for review.
- **Menu commands:**
  - The hidden zero-size shortcut buttons are gone. `CalendarViewCommands` in `WorkspaceViews.swift` puts them in the standard View menu: **Previous** and **Next**, **Go to Today**, and checkable Day, Week, Month and Agenda views.
  - The commands use the same `CalendarKeyCommand` bindings and are enabled only while Calendar publishes its `focusedSceneValue`.
  - **Integration step:** add `CalendarViewCommands()` to the Today window's `.commands` in `ProductivityApp.swift`. That file was outside this stream. Until the line is added, the Calendar shortcuts don't work.

## Workspace, Insights and Settings

- **Sidebar:**
  - Today shows a badge with the overdue count, from the same projection as Due Soon.
  - Focus Timers shows a timer symbol while a timer runs and a pause symbol while it's paused.
  - **Task Views** is a collapsible `Section(isExpanded:)`.
- **Insights:** hovering over or dragging across the chart selects a day and shows a rule with a glass callout: the weekday, the exact minutes and the session count. Today's axis label reads **Today** in bold, and VoiceOver adds "today".
- **Settings:**
  - The keyboard shortcut list uses Apple's modifier order, such as ⇧⌘F.
  - It adds ⌘N for new items, ⌘R to refresh, and the Calendar shortcuts, which come from `CalendarKeyCommand` so they can't drift.

## Verification

- `./scripts/test.sh`: 258 tests pass, including the four new tests in `GlassPolishTests`.
- `./scripts/build.sh`: the ad-hoc Release build succeeds with no warnings on Swift 6.4.
- The signed Xcode build and launching the app weren't run here.

## Manual checks

1. **Notch reveal feel:** on the built-in display, hover and click to open each module, then close it.
   - The panel should start quickly and settle softly, with no stutter at 120 Hz.
   - Switching modules should morph the selected glass highlight and blur-replace the content.
   - Repeat with **Animate changes** off and with Reduce Motion on. Both should open instantly without transitions.
2. **Detached notch:** turn on **Show on an external or unnotched display** and check the glass panel and tab on an external monitor.
3. **Glass under Increase Contrast and Reduce Transparency:**
   - The detached notch, command bar, selected module, Calendar drag label and Insights callout should get a visible border under Increase Contrast.
   - Under Reduce Transparency they should turn opaque and stay readable.
   - Check the command bar's corners and shadow in light and dark mode.
4. **VoiceOver:**
   - Finish a short timer with the notch enabled and confirm one announcement.
   - On the closed tab, confirm the value reads the end time and doesn't announce each tick.
   - Check the "Notch modules" group, the Calendar event actions, the sidebar badges and the Insights bars.
5. **Calendar drag:** in Week view, drag an editable event within a day, then across days, then resize it.
   - The block should follow in 15-minute steps with the time label, then the draft sheet should open with the same times.
   - Cancel the sheet and check that nothing was written.
   - Read-only events shouldn't move.
6. **View menu:** check that ⌘←, ⌘→, ⌘T and ⌃⌘1–⌃⌘4 work only on Calendar and that the menu items are dimmed elsewhere.
7. **Display clock:** with a timer running, open the notch's Tasks module with compact timer digits off. The menu bar readout and Today should still tick when shown, and Activity Monitor should show no per-second wakeups from the notch.
8. **Menu bar:** open the menu bar window several times and check that its height doesn't jump.
