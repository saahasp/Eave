# Proposed architecture

Record significant design choices in the [architecture decision records](adr/README.md) as they are made.

## Stack and boundaries

Use one sandboxed native macOS app, Swift 6 language mode and SwiftUI, with Observation for product state and focused AppKit adapters. Target macOS 26 on Apple Silicon initially so the planned on-device APIs fit the baseline. Use Foundation URLSession and Codable, Security Keychain, and native SQLite via SQLite3 behind a store interface. SQLite earns its place through transactional checkpoints and outbox commits, explicit migrations, and inspectable indexing. Keep SQL inside storage. Phase 0 uses one Xcode-openable Swift package with five Swift targets for composition/UI, domain, persistence, platform and sync. A local script bundles the ad-hoc product. The Xcode app target builds the same shell with the four local library products and handles Personal Team provisioning. Profile and team settings stay local. The Phase 0 probes are feasibility code and define no product schema or synchronization engine.

| Area | Responsibility |
| --- | --- |
| App composition | Scene lifecycle, dependency wiring, settings, permission flow |
| Features | Today, Tasks, Calendar, Focus, Countdowns, Internships, Connections |
| UI | Reusable controls, navigation, accessibility, AppKit adapters for panels/hotkey |
| Core | Swift value types, date semantics, use cases, command registry, injected clock and capability interfaces |
| Storage | SQLite on a serial executor/actor, transactions, versioned migrations, cache queries and indexes |
| Integrations | Independent Google Tasks, Google Calendar, EventKit and later provider adapters |
| Sync | Per-account/provider orchestration, checkpoint and outbox policies, retry and conflict handling |

Views observe snapshots on the main actor and dispatch typed commands. Commands call use cases against storage and provider interfaces. Provider DTOs stay inside adapters. A single writer serializes database transactions. Use `Sendable` value snapshots across isolation boundaries and keep network waits outside write transactions. Use the same focus controller and command registry for the dashboard, menu bar, launcher, optional notch, voice, and Shortcuts.

Phase 1 uses one main-actor model for Today, the menu bar and Settings. The model serializes local commands and publishes each new snapshot after a SQLite actor commits it. Schema v1 stores the current timer, session identity, countdowns and settings in one validated snapshot. A transactional comparison rejects a stale write from a second process. The database is `Eave/local.sqlite3` in the app container’s Application Support directory.

Focus intervals use continuous elapsed time, which includes sleep. A running timer persists its boot identifier, elapsed-time anchor and wall deadline. Across reboot, Eave recovers from the wall deadline, caps the recovered time at the saved remainder and checkpoints a new elapsed anchor. Same-boot clock corrections update the wall fallback. An on-demand expiry task and wake/activation checks reconcile state independently of display updates. Paused timers persist a fixed remainder. One shared focus display clock serves the visible Today window and menu bar views.

macOS owns delivery of opt-in focus completion alerts. Eave schedules one non-repeating request per running or automatically scheduled interval using its durable session ID. It removes obsolete requests on pause, reset, manual finish and alert disablement. Natural expiry preserves the scheduled request so it can still arrive after wake. Eave never synthesizes a second completion alert during relaunch. The local countdowns themselves are display-only.

## Data ownership

| Data | Authority | Local representation |
| --- | --- | --- |
| Google tasks and lists | Google Tasks | Cached account/list/task keys, remote baseline, pending field changes, tombstones |
| Google calendar events | Google Calendar | Account/calendar/event keys, versions, event projections, separate sync cursors |
| Apple reminders | Apple Reminders via EventKit | EventKit projection and explicit edits, with independent identity and permission state |
| Focus, countdowns, internships | Eave | Local records in Application Support, with later user-controlled export |
| Focus history | Eave | Append-only `focus_intervals` rows in the local database, kept until the user deletes them |
| Canvas assignments and calendar events | Canvas | A read-only projection from the user's calendar feed. It is a versioned file bound to a local connection UUID and excluded from backups. Eave keeps local Done marks and course names. See [ADR 0008](adr/0008-canvas-calendar-feed.md) |
| Deadline nudges | Eave | Pending local notification requests with the `eave.nudge.` prefix, and a `nudge_log` table in the local database pruned after 14 days. See [ADR 0010](adr/0010-deadline-nudges.md) |
| Gmail | Gmail | A minimal projection if enabled, with separate retention settings |

The Today view computes a unified read model with explicit source labels and deep links. Keep Google overlays independent of EventKit so a Google calendar added to macOS does not appear twice. Model date-only values, zoned instants, and exclusive all-day end dates separately. Keep user data scoped by provider account. Exclude synced cache from backups where practical, while preserving local records and pending edits under the user's backup policy.

## Sync contract

- Load cached data immediately. Refresh on launch, foreground, wake, reconnect and manual request, coalescing triggers per account. Automatic refresh continues while Eave is in the background, because the notch and menu bar don't activate it: Google every 10 minutes while frontmost and every 30 minutes otherwise (30 and 60 minutes in Low Power Mode), Canvas hourly (every 3 hours in Low Power Mode). Wake refreshes when due whether or not Eave is frontmost. Each source arms one one-shot timer with tolerance, never a periodic tick. The outbox retry timer runs regardless of activation. Display the last successful refresh and explain stale, offline, authorization and pending states. See [ADR 0015](adr/0015-background-refresh.md).
- Google Tasks: page task lists and task items. Use a conservative overlapping `updatedMin` watermark per list, stable key upserts, and a periodic full reconciliation to catch missing lists or records. Fetch completed, hidden and deleted entries. Advance the watermark only after all pages apply durably. Validate provider behavior for assigned and recurring tasks before supporting edits.
- Calendar: maintain a per-calendar cursor bound to the exact compatible query. Seed with a documented initial window if the prototype confirms stable incremental behavior, track window rollover, and expand recurring series with exceptions for the agenda. Retain cancellation tombstones. Apply pages idempotently, promote the final token only after durable receipt, and rebuild the provider snapshot on 410 while preserving pending changes. Independently reconcile calendar list membership and access changes.
- Start with read-only Google sync. Then add Tasks create/edit/complete and basic Calendar event CRUD after write gates pass. Restrict calendar writes to eligible calendars and simple events at first. Keep recurring changes, attendee invitations and unexpected side effects outside the initial write surface.
- Store an optimistic overlay and a durable outbox entry together. Record operation ID, account, baseline/version, changed fields, and replay state. Serialize writes per remote object, reconcile returned records, and keep the same outbox record across retries and restarts. Prefer Calendar ETag preconditions and preassigned API-compatible event IDs for simple creates. For Tasks, verify conditional-write support endpoint by endpoint and compare the latest server state where unavailable. If a Tasks create times out after possible acceptance, mark it uncertain and reconcile or request user resolution before attempting another create.
- Merge independent field edits when their baseline can be established. Present overlapping edits and remote deletes against pending updates as explicit conflicts. Provider state becomes authoritative after reconciliation. Keep staged changes visible until acknowledged or discarded deliberately.
- Classify 401/invalid refresh as authorization recovery, 403 by provider reason, 429 and transient 5xx with capped exponential backoff and jitter, and permanent validation errors as user-actionable. Respect Retry-After. Disconnect halts sync, then offers local cache removal and makes any pending writes visible before purge.

### Phase 2 read implementation

Google Tasks and Calendar have independent read grants and cache snapshots. Each Keychain grant has a local connection UUID, recreated on every new consent. The read cache is a versioned, atomic file per provider in Application Support, bound to that UUID and excluded from backups. Cache records and checkpoints commit together after pagination succeeds. The write queue is stored separately from these read snapshots in SQLite.

Tasks overlap the last successful watermark by five minutes and reconcile fully every 24 hours. Calendar reconciles membership on each refresh and uses an unexpanded event-ID cursor to detect changes. Changed calendars rebuild a separate, server-expanded agenda from seven days ago to 30 days ahead. A new day or changed calendar metadata also rebuilds that projection. A 410 reseeds the cursor and agenda. Today shows incomplete and completed task items and a one-week agenda. Calendar dates and exclusive all-day ends retain their civil values.

Connections use the existing desktop loopback flow and Data Protection Keychain. Calendar requests calendar list metadata and read-only events, including shared calendars. Tasks requests only task read access. Import uses the macOS file picker with a user-selected read-only Sandbox entitlement. Store the imported client in Keychain and keep access tokens in memory. Disconnect deletes the local grant and cache. The Google account controls remote revocation. Refresh on launch, on activation or wake when due, on demand, and on the cadence in the sync contract, which continues at a lower rate while Eave is in the background (ADR 0015). Automatic attempts back off on failure and use a longer cadence in Low Power Mode.

### Google test writes and Apple Reminders

A separate Google write grant verifies the signed-in account through OpenID Connect and requires explicit selection of a disposable **Eave Test** task list and owned secondary **Eave Test** calendar. The same account can continue to supply both read connections. Keychain stores the allowlist with the grant. Queue records are bound to the verified subject and both provider IDs, and legacy records without those pins cannot replay. Enqueue, queue replay, and the API adapter enforce the allowlist. Before writes the adapter also checks the current destination metadata and rejects the Google Tasks default list and the primary Calendar, including their concrete IDs. Google’s OAuth scopes cover broader account data, so the application enforces the collection restriction locally. Recurring and attendee events remain read-only.

Schema v2 adds a transactional, account-bound Google outbox. Each mutation and its replay state commit before dispatch. The queue shows pending values and conflicts separately from the provider snapshot. Calendar creates carry a stable ID and an operation marker. Calendar edits and deletes use If-Match. Tasks updates use a fresh comparison and a narrow patch. They send If-Match when Google supplies an ETag. Live stale Tasks PATCH and DELETE probes returned HTTP 412. Personal operations on existing Tasks require a usable ETag and never fall back to unconditional writes. A Tasks create left in an ambiguous state after dispatch requires manual reconciliation before the user can discard the local operation. Reconnection preserves pending work and a different Google subject cannot dispatch it.

Apple Reminders uses a retained EventKit store for reads with explicit full-reminder consent and the macOS calendars sandbox entitlement. Eave requests access only to reminders, listens for EventKit store changes, and refreshes permission on activation. Each mutation opens an EventKit store for the current destination lookup, stale-editor comparison and commit. EventKit owns persistence and cross-device sync. Only explicit user commands write reminders, and write verification uses a disposable list. Reminders retain independent source labels in Today.

### Personal collections and workspace views

Settings persists independent read exclusions and explicit personal write approvals by provider and concrete collection ID. Google write approvals are also bound to the verified write-grant subject. Google read exclusions preserve discovery metadata, clear the excluded content and its cursor or watermark from the local cache, and skip provider item requests. EventKit fetches reminders only from enabled lists. Existing connections start with reads enabled.

Production write readiness is provider-specific. Eligible Google Tasks and Calendar collections require fresh approval after the gate opens, bound to the verified account and exact collection ID. Each approved collection has an authorization ID in the durable queue. Revocation invalidates that ID, and reapproval cannot revive its pending writes. Historical approvals remain inactive. Google test authorizations retain the original paired collection IDs and are distinct from personal authorizations. The API client revalidates provider metadata and the concrete target. Personal Google updates and deletes require a conditional version check, and authorization is checked again immediately before dispatch. EventKit personal writes remain locked because checking a fresh reminder and committing its mutation are separate operations. Apple validation writes still require a separately approved disposable list and fresh EventKit list metadata. No configuration change mutates provider records.

The workspace provides Today and dedicated Tasks, Calendar, Reminders, Focus and Countdowns destinations. It reuses the existing editors, timer model, provider stores, and queue. Focus and countdowns remain local.

### Replacing Google OAuth configuration

The imported Desktop client is the default for new consent flows. Existing grants retain their own client in Keychain. A read reconnect verifies the new refresh token and fetches a fresh projection before replacing the grant. It never passes the old projection or cursors to the new grant. A write reconnect verifies the same Google subject and the pinned disposable destinations before replacing an existing grant. Queue identity remains the Google subject, provider and concrete collection IDs. Import and reconnect do not change the production write gate.

## Security and privacy

Request Google scopes per feature, read-only first. Trial a maintained OAuth library such as AppAuth if the desktop flow or security maintenance justifies the dependency. Use expiring single-use state, S256 PKCE, exact loopback redirect checks, cancellation and callback timeout. Keep refresh tokens and user-provided credentials in Keychain under account-scoped identifiers, retain short-lived access tokens in memory, and single-flight refresh. Keep secrets and authorization payloads out of preferences, databases, logs and crash diagnostics. Treat desktop OAuth client secrets as public-client metadata rather than a confidentiality boundary.

Keep the first release local and personal. Limit the database to the user’s container and protect it using macOS account permissions and FileVault when enabled. Redact diagnostics, provide cache deletion and permission controls, and keep rich provider content out of notification previews unless the user chooses otherwise. Deadline nudges show item titles by default, behind macOS Show Previews and a **Show titles in notifications** setting, and never include URLs, IDs, notes or emails (ADR 0010). Treat email and assignment text as untrusted input. AI may propose typed actions, with an explicit preview and confirmation before consequential writes or data sharing. Never pass credentials to model context. Use synthetic fixtures and avoid production account mutations in tests. The Canvas calendar feed URL is a bearer secret. It lives only in Keychain (on this device only, not synchronized). It is fetched with an ephemeral session that has no URL cache, cookies or redirects. Errors reach the UI and logs only as fixed categories, and displays show only its host. Defer direct distribution and notarization decisions until there is a distribution requirement. [Keychain services](https://developer.apple.com/documentation/security/keychain-services)

### Calendar workspace projection

The expanded Calendar snapshot records its explicit civil-day coverage. It keeps an eight-week history and sixteen-week lookahead anchored to the start of a Gregorian week, reusing the same projection until the week, timezone, membership, or cursor changes. Older snapshots retain legacy coverage until the next successful refresh. Farther navigation stays available with an explicit coverage state. Calendar color and event links are optional provider metadata. Task and reminder deadlines are separate read projections, with no event mirroring.

Timeline drag and resize open an editor with proposed changes. Saving uses the existing conditional outbox, permissions, and event capability checks. Focus objectives and optional task list/item identifiers are stored with the local timer and carry no provider write action. Following a link resolves only a currently readable task. Study planning suggests a 30-minute opening from recent synced timed events and requires explicit selection and save before writing a separate Calendar event.

### Task detail projection

The Tasks read cache refreshes its projection once to include provider notes, parent IDs, sibling positions, and assignment capability. Notes use the existing field-level merge and narrow patch. Subtask insertion is scoped to the authorized list, verifies the parent in that list before journaling, and retains the existing ambiguous-create behavior. Existing parent relationships and positions are read from Google. Moving existing tasks requires a separate provider contract and live safety verification.

### Daily Productivity 2.0 focus lifecycle

Legacy snapshots keep their configured focus length until a separate Pomodoro length is chosen. Restoring standard Pomodoro settings changes its four timing values and automatic-start preferences. Ordinary focus, quick presets, alerts and running sessions retain their saved values. New cycles capture interval lengths and round count at start.

Only an elapsed focus interval counts toward a long break. Skipping focus offers the same round again. [ADR 0005](adr/0005-daily-focus-and-sizing.md) defines deadline-based recovery through explicitly automatic phases, stable notification identities and independent module sizes. The shared model emits local sounds only after a timely expiry is committed and the app is active. Notification Center uses its separately scheduled request for background delivery.

### Additional Google Calendar accounts

Existing Tasks and Calendar grants, read caches, write authorizations and outbox records keep their original storage locations. Additional Calendar connections use local UUID namespaces for their desktop clients, Keychain grants, caches and read preferences. Each new grant pins Google's verified OpenID Connect subject. Reconnect verifies the pinned subject before replacing credentials. Additional accounts use only identity, Calendar discovery and Calendar event read scopes.

The combined display uses the concrete Calendar ID to collapse shared copies after applying visibility and coverage. It prefers the legacy projection when both are available. Every displayed event retains its source namespace. Only a legacy projection can enter the existing Calendar mutation flow. Study availability requires fresh, overlapping coverage across all included accounts.

### Native notch, camera and media

The main app owns a compact and an expanded nonactivating AppKit panel on an eligible screen. On a display with a housing both panels draw one black island centered on it ([ADR 0022](adr/0022-island-notch.md)). The closed island spans the housing plus a left and a right ear. The expanded panel covers the housing, with a module-specific frame plus a housing band, and the island morphs between the two sizes. Unnotched displays keep a floating tab and a panel below the menu bar. [Live completion cues](adr/0002-live-timer-completion-delivery.md) arrive from the persisted timer transition. [The horizontal panel decision](adr/0003-horizontal-notch-panel.md) records the previous shared bounds. The panel listens for screen, Space, session and sleep changes and shares the existing timer display clock. Camera capture uses a video-only AVFoundation input and preview layer on demand. Panel collapse, occlusion, session changes, display sleep and termination tear down capture. Media uses the scripting access groups advertised by Spotify and Music plus macOS Automation consent. Observation is bounded to intentional use of the Music module and targets running process IDs. The installer may accept these exact new signed entitlements after it verifies the rest of the entitlement set and existing signing identity.

### Daily Intelligence

Today projects visible provider records and local plans into the current civil day. The existing serialized productivity snapshot stores dated plans, ordered Google Tasks references and explicit local study blocks. Availability requires fresh coverage for enabled calendars and is rechecked at assignment. Provider changes after assignment can flag a conflict. The launcher registers one explicit system shortcut and uses the existing focus model, write gates and outbox. Capture interpretation runs on-device and requires an editable review before a write. See [ADR 0006](adr/0006-daily-intelligence.md).

Study hours are an optional snapshot field. Older snapshots use 8:00–22:00. Today's open windows and the save-time recheck read the setting from the snapshot being committed.

### Focus history (schema v3)

Schema v3 adds a `focus_intervals` table beside the unchanged snapshot and outbox rows. Eave owns this history. It stays on this Mac and is never sent to a provider. The same transaction that commits a timer transition records each finished focus or break interval, keyed by its interval session UUID. It covers every surface because all of them go through the serialized model. Rows record the reason (elapsed, manual, skipped or interrupted), active time excluding pauses, and whether the end was recovered after the fact. A linked focus interval also stores its Google Tasks connection, list and task IDs, and the title captured at start. The store reads history by end-time range and by task, and Settings can delete all of it. A binary that predates v3 refuses to open the database without writing. See [ADR 0007](adr/0007-focus-history.md).

### Canvas deadlines (schema v4)

Eave reads the Canvas Calendar Feed, an iCalendar URL, without OAuth or an API token. A strict domain parser accepts at most 8 MB and 5,000 events. Classification uses Canvas's UID forms: assignments by default, calendar events only by opt-in. Course codes come from the trailing bracketed summary text. A failed refresh keeps the last good projection and shows offline, invalid-feed, malformed or server states. Refresh runs on launch, on activation or wake when due, on demand, and hourly whether or not Eave is frontmost (every 3 hours in Low Power Mode), with backoff (ADR 0015). Canvas items join Today's due work (overdue, today and the next 7 days), the notch Tasks module and the menu bar. Done marks, course names and the calendar-events toggle live in the snapshot's optional `canvas` field. Schema v4 adds nullable `canvas_connection`, `canvas_uid` and `course_code` columns to `focus_intervals`, so Canvas-linked focus is queryable by course. See [ADR 0008](adr/0008-canvas-calendar-feed.md).

### Deadline presentation (2.2.1)

`CanvasPreferences` also holds a baseline timestamp for each Canvas connection, decoded leniently from 2.2 data, so there's no schema change. Deadlines before the baseline are resolved. A missed Canvas deadline stays Overdue for 48 hours and then moves to Past, which isn't counted on any surface. `DueWork.group`, `UpNext.rank`, `DailyAvailability.freeUntil` and `CourseDisplay` live in `EaveDomain` and are shared by Today, the notch and the menu bar. Today's priorities card is hidden; `dailyPlans` and its persistence are unchanged. The app bundle now ships an asset catalog (`Resources/Assets.xcassets`) whose `AccentColor` is the global accent (`NSAccentColorName`). macOS uses it when the system accent is Multicolor and otherwise applies the user's accent. Today's focus total comes from the history day-range query. See [ADR 0009](adr/0009-deadline-presentation-and-today-focus.md).

### Deadline nudges and schema v5 (2.3)

Eave owns two kinds of local notification request. Focus alerts (`eave.focus.`) belong to the serialized model (ADR 0002, ADR 0005). Deadline nudges (`eave.nudge.`) belong to `NudgeCoordinator`, and test nudges use `eave.nudge-test.`. Each owner removes only its own prefix.

- **Planning.** `NudgePlanner` in `EaveDomain` is a pure function of the clock, calendar, open items, settings, study hours, the morning agenda, the focus state and the delivery log. It returns the full set within 7 days.
- **Scheduling.** `NudgeScheduler` in `EavePlatform` diffs the set against pending requests through an injected `NotificationCenterScheduling` protocol. Nudges use at most 64 − max(24, other pending + 4) slots, so focus alerts always fit.
- **Reconciling.** The coordinator reconciles about 1.5 s after any observed input changes (tasks, Canvas, calendar, the outbox, the timer, settings), on activation (at most once a minute), wake, clock and time zone changes, at midnight, 60 and 15 minutes before the morning time (which also refresh the calendars when their last attempt is over 10 minutes old), and just after each nudge fires. The morning summary judges calendar freshness at the time it's planned, not at its fire time (ADR 0015).
- **Delivery.** `nudge_log` records each identity as scheduled, delivered or cancelled. A scheduled identity whose time has passed and that is no longer pending counts as delivered, and is never scheduled again.

Settings live in the snapshot's optional `nudges` field. Schema v5 adds a nullable `canvas_course_id` column to `focus_intervals`, with indexes by course ID and by Canvas item, and the `nudge_log` table, in one transactional migration that refuses newer versions without writing. The Canvas cache record moves to version 2, which stores each item's course ID and direct assignment link; a version-1 file is ignored and reseeded. Canvas-linked focus history is backfilled with course IDs after each successful refresh. Course names and colors key on the course ID, falling back to the code. See [ADR 0010](adr/0010-deadline-nudges.md).

### Focus insights, session extension and App Intents (2.4)

Eave 2.4 changes no schema (still v5), provider ownership or sync semantics.

- **Insights.** `FocusAnalytics` in `EaveDomain` is a pure function of focus history, a calendar and the clock. The Focus page reads the selected week and a 366-day streak window through the existing day-range query. The daily goal is a `UserDefaults` preference, not snapshot state. See [ADR 0011](adr/0011-focus-insights.md).
- **Extension.** `FocusTimer.extend(by:at:)` moves the persisted absolute deadline, or grows the paused remainder, and grows the interval's planned duration up to the 180-minute validator limit. The session ID is kept, so the single Focus notification identifier is replaced, not duplicated, and history records the extended plan. The snapshot encoding is unchanged. See [ADR 0012](adr/0012-session-extension.md).
- **App Intents.** Shortcuts, Spotlight and Siri actions reach the one live model through a `@MainActor` `IntentContext` registry installed at launch. Timer actions call the same model methods as the menu bar and commit through the serialized `applyChange`. Read-only answers use loaded state and never use the network, and intents log nothing. No entitlement is needed. Metadata is extracted only by Xcode builds. See [ADR 0013](adr/0013-app-intents.md).
- **Window opener.** Both the status item and the Today window register the shared `openWorkspace` closure, so the notch, nudges and intents can open a page even when the Today window was closed at quit.

### Plan My Day (2.5)

Eave 2.5 Plan My Day changes no schema (still v5), provider ownership or sync semantics.

- **Plan references.** A local plan block can reference a Canvas item (connection and UID, with an optional course ID) as well as a Google task. Google references keep the 2.4 JSON encoding. Canvas stays read-only and plans are never written to Google Calendar.
- **Proposals.** `StudyPlanner` in `EaveDomain` is a pure function of the clock, calendar, study hours, calendar completeness, busy time, existing blocks and ranked work with estimates. Today shows proposals for review, and accepted blocks are saved through `ProductivityModel.editDailyPlan` and revalidated by `DailyPlan.schedule`.
- **Estimates and outlook.** `StudyEstimate` derives per-course effort from focus history read through the existing day-range query. `WorkloadOutlook` compares work due with free study time per day and shows free time only for days with complete calendar availability.
- **Ranking.** `UpNext.rank` escalates work due within 72 hours with no logged focus within its civil day when the caller supplies the clock and focus flags. See [ADR 0014](adr/0014-plan-my-day.md).

### On-device daily brief (2.5)

Eave 2.5's daily brief changes no schema (still v5), provider ownership or sync semantics.

- **Brief.** `DailyBrief` in `EaveDomain` builds coarse facts from Today's existing read model and renders a deterministic one- or two-sentence template.
- **Framework.** The app target links Apple's FoundationModels system framework (macOS 26, on-device `SystemLanguageModel.default` only) to optionally rephrase the facts. It isn't a third-party dependency and adds no entitlement or network use. The `BriefWriter` protocol is in the domain and the FoundationModels writer in the app. The prompt carries only sanitized titles, course codes, durations and relative due phrases; prompts and outputs are never logged, and output is validated before use. The model never writes data. See [ADR 0016](adr/0016-on-device-daily-brief.md).

### Notch platform (2.6)

Eave 2.6 changes no schema (still v5), provider ownership or sync semantics. See [ADR 0017](adr/0017-notch-platform.md).

- **Structure.** The notch shell, closed tab and each module are separate files with one owning stream each. `NotchController` owns one `NotchService` per stream, built from a `NotchContext`. Each stream keeps its preferences in its own `@Observable` object on `NotchPreferences`.
- **Live activities.** Providers publish `Sendable` `NotchActivity` values to a `@MainActor` `NotchActivityCenter`. `NotchActivityLayout` in `EaveDomain` orders them by priority and recency and picks up to two for the closed tab. On the island, `NotchIslandLayout` splits them into left and right ears, and `NotchGeometry` keeps the island symmetric about the housing with each ear capped by the menu bar areas ([ADR 0022](adr/0022-island-notch.md)). The timer digits and the deadline signal are the built-in providers.
- **Modules.** Shelf, Clipboard, Notes, System and Agents join the catalog. `notch.knownModules` records offered modules: new ones are appended and start hidden, except Shelf.
- **Entitlements.** Both entitlement files add `com.apple.security.personal-information.location`, for approximate When In Use location for weather from the free Open-Meteo service over the existing `network.client`. Info.plist adds `NSLocationUsageDescription`, `NSLocationWhenInUseUsageDescription` and `NSFocusStatusUsageDescription`. The Focus Status capability (`com.apple.developer.focus-status`) is not included: the personal signing team can't provision it, so the Focus indicator uses public signals that need no capability or stays unavailable. Clipboard history needs no entitlement. Downloads access was declined. Restricted `com.apple.developer.*` entitlements go only in `EaveDevelopment.entitlements`, so the ad-hoc build keeps launching.
- **Privacy and security.** Privacy mode turns on while a display mirrors the screen (`CGDisplayIsInMirrorSet`) or a meeting app's share helper runs (`NSWorkspace` launch and quit notifications), or by hand for an hour. It's event-driven and needs no permission. While it's on, Clipboard and Notes show a placeholder, Music, Calendar and Tasks are redacted, and clipboard capture pauses. Both notch panels use `NSWindow.sharingType = .none` by default, so screenshots and recordings leave them out. An optional LocalAuthentication gate (`.deviceOwnerAuthentication`, 5-minute grace, relocks on screen lock and sleep) guards Clipboard and Notes. Nothing adds an entitlement ([ADR 0024](adr/0024-notch-privacy.md)).
- **URL scheme.** Info.plist registers `eave` (`CFBundleURLTypes`). The app delegate passes `eave://` URLs to `AgentActivity.handle(_:)`. It is a display-only activity API: input is untrusted and capped, never logged, and can't run commands, open files or write data.
- **Claude Code usage.** Opt-in and off by default. The Agents module can show today's and this week's Claude Code tokens and an estimated cost, read incrementally and off the main actor from `~/.claude/projects/**/*.jsonl` through a folder the person chooses in an open panel, kept as a read-only security-scoped bookmark under the existing `files.user-selected.read-only` entitlement. Only token counts and model names are kept; no credentials, Keychain items or network are involved. See [ADR 0025](adr/0025-claude-usage.md).
- **First-run setup.** A `Window` scene (`setup`) walks a fresh install through the notch, modules, focus, notifications, accounts and privacy. Its controls bind the same stores as Settings, it adds no permission, entitlement or network destination, and each system prompt follows a button press. `SetupStore` keeps only its own progress under `setup.*` in `UserDefaults`, and `SetupLaunchPolicy` in `EaveDomain` decides whether a launch opens it: fresh installs yes, existing installs only an offer in the menu bar extra. See [ADR 0027](adr/0027-first-run-setup.md).
- **System utilities.** The System module adds charging watts and the charger's rating (public IOPowerSources keys first, then optional undocumented `AppleSmartBattery` registry keys with a graceful fallback) and a Processes view of the five busiest and largest processes (`sysctl(KERN_PROC_ALL)` and `proc_pidinfo`, since `proc_listpids` is denied in the sandbox), read only while that view is on screen. The Clipboard module's eyedropper uses `NSColorSampler`, which needs no Screen Recording permission.

