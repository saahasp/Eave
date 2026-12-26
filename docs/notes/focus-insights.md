# Stream notes · focus-insights (Eave 2.4)

Weekly focus time per course and per task on the Focus page. Decisions are in [ADR 0011](../adr/0011-focus-insights.md).

## What changed

- `Sources/EaveDomain/FocusAnalytics.swift` (new): `FocusAnalytics.week`, `readRange`, `streakRange`, `report`, `streak` and `durationText`, plus `FocusWeekReport`, `FocusDayTotal`, `FocusCourseTotal`, `FocusItemTotal`, `FocusItemReference`, `FocusSessionSummary`, `FocusWeekComparison`, `FocusStreak` and `FocusGoalProgress`.
- `Sources/Eave/FocusInsightsView.swift` (new): `FocusInsightsSection`, and an `extension ProductivityModel` with `focusGoalKey`, `focusGoalMinutes` and `todayFocusGoalProgress`.
- `Sources/Eave/ProductivityModel.swift` (hub, +6 lines after `refreshFocusToday`): `loadFocusHistory(endingIn:)`, which forwards to the private storage actor. It's needed because `store` is private.
- `Sources/Eave/ProductViews.swift` (hub, +1 line in `FocusPage.body` after `todayStats`): `FocusInsightsSection(model: model)`.
- `Tests/EavePhaseZeroTests/FocusAnalyticsTests.swift` (new): 16 tests.
- `docs/adr/0011-focus-insights.md` (new) and one index row in `docs/adr/README.md`.
- `Eave.xcodeproj/project.pbxproj`: `FocusInsightsView.swift` registered with IDs `A24B11000000000000000001` (file reference) and `A24B11000000000000000011` (build file).

There is no schema change, dependency, entitlement or permission. Swift Charts is a system framework.

## For the lead to fold into shared docs

- **README / roadmap:** 2.4 focus insights is implemented on the Focus page.
- **experience.md, Focus section:** Insights sits below today's total. It has week navigation, the total and delta ("20 m more than this point last week"), a day bar chart with a dashed goal rule, a streak, a daily goal menu with today's progress, the session count, completion rate, longest session and break time, a recovered-session footnote, and By course and By task (top 5, then "Show all N").
- **architecture.md:** the Focus page reads focus history by day range for insights. The daily goal is a `UserDefaults` preference, not snapshot state.

## Tests

- `./scripts/swift-local.sh test --filter FocusAnalyticsTests`: 16 passed.
- `./scripts/test.sh`: 200 tests in 12 suites passed after rebasing on `ba451ea` (2.3.1).
- `./scripts/build.sh`: clean, with no warnings. An unsigned `xcodebuild` of the `EaveDev` scheme succeeded too.

## Manual checks

- The Focus page with real history: totals match the expected week, courses show the right chips and colors, and task titles are readable.
- Week navigation: ‹ and ›, the date-range title for older weeks, and › disabled on this week.
- Set a goal: the dashed rule appears, the progress bar moves after a session, and "Goal met today" shows. The streak switches to "Days at your goal".
- Finish a session while the Focus page is open: Insights updates. **Settings → Focus → Delete Focus History** shows the empty state.
- VoiceOver: the chart bars read as weekday, duration and sessions. The summary reads the week, total and delta. Rows read the title, duration and sessions.
- Light, dark and Increase Contrast. Reduce Motion: no transitions on reload or Show all.
- Narrow window width: the chart and goal menu don't clip within the 560-point column.
