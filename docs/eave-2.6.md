# Eave 2.6 · Notch Platform

Eave 2.6 turns the notch from two fixed panels into a platform. Modules have their own files, any feature can show a live activity on the closed tab, and the shell's hover, click, gesture and keyboard handling is one tested state machine. On top of that platform, 2.6 adds a file shelf, clipboard history, quick notes, Music and System modules, focus tools, a richer Calendar module with meeting notifications and weather, and an activity API for coding agents. Schema stays v5, and there are no new third-party dependencies or paid services. The new permissions are When In Use location, only when weather is turned on, and clipboard reading, which works only when macOS's paste access is set to Always Allow. Both were approved for this release. The decisions are in ADRs [0017](adr/0017-notch-platform.md), [0018](adr/0018-clipboard-history.md), [0020](adr/0020-agent-activity-api.md) and [0021](adr/0021-weather.md). Each stream's detailed record is in [docs/notes](notes/), in the `notch-*.md` files.

Shelf is the only new module shown by default. Turn the others on in **Settings → Notch → Modules**.

## What's new

### The notch shell ([notes](notes/notch-shell.md))

- **Stages.** Hovering peeks first, showing the module strip and the first lines, with a trackpad haptic. Continued hover expands the panel fully. Leaving collapses a peek. A click pins the panel open, and the strip's pin button shows the pinned state. Press and hold expands the panel without pinning it.
- **Dismissing.** A second click, Esc, a swipe up, the collapse button or a click outside closes the panel. Explicit closes suppress hover until the pointer leaves.
- **Proximity.** The tab grows slightly as the pointer approaches, symmetrically about the housing on the island. The mouse monitor runs only while the tab shows and this option is on.
- **Motion.** There are Snappy, Smooth and Relaxed springs and a speed setting. Smooth at 1× matches 2.5 exactly for the floating panel. The island morphs on its own spring and scales by the same settings.
- **Keyboard.** Hover and click opens leave typing with the app you were in. A text field takes the keyboard when you click it and hands it back when you finish. The global shortcut makes the panel key, so Esc, ← → and ⌘1–9 work right away.
- **Right-click** on the tab or the strip opens Pin, Go To and Notch Settings…. **Hide Notch for 1 Hour** is there too.
- **Drag to open.** Dragging files onto the tab opens the Shelf.
- **Settings → Notch** is reorganized into one page with a section per module.

### Live activities ([ADR 0017](adr/0017-notch-platform.md), [notes](notes/notch-live-activities.md))

The closed tab shows up to two activities side by side, ordered by priority: critical, then live, then ambient. On a display with a housing the closed tab is now an island ([ADR 0022](adr/0022-island-notch.md)): the primary activity's glyph sits left of the camera and its value right, and a second activity adds only its glyph. Activities with inline controls show them while the pointer rests on them, without the panel opening over them.

- **Timer:** Pause or Resume, +5 min and Stop, inline.
- **Meetings:** a countdown before a meeting starts and a progress line while it runs, with Join and Dismiss.
- **Battery:** alerts at 20 % and 10 %, a plug-in flash and an optional full-charge notice, all event-driven.
- **Camera and microphone** in use by another app, from public KVO and CoreAudio listeners. No device is opened.
- **Focus mode:** a moon while a Focus that includes the **Eave** Focus filter is on. It can also start a focus session. Add the filter in System Settings → Focus.
- **Now playing**, the **stopwatch**, **keep awake**, the **shelf count**, **"Copied"**, **weather** and **agent runs** each have an optional activity too.

### File shelf ([notes](notes/notch-shelf.md))

- Drop files, images or text on the notch to keep copies there, then drag them into another app later.
- Actions: Quick Look, AirDrop and Share, convert images, combine into a PDF, zip, remove an image's background with Vision, and reveal in Finder.
- The shelf holds only its own copies, so it needs no Downloads or bookmark entitlement. Items are cleaned up after a retention period you choose.

### Clipboard history and quick notes ([ADR 0018](adr/0018-clipboard-history.md), [notes](notes/notch-clipboard.md))

- **Clipboard history** is off by default. It reads only when macOS's paste access is set to Always Allow, and skips passwords, concealed or transient items, and apps you exclude.
- Items are text, links, colors, images (with searchable text from Vision) and file references. They're kept for 200 items and 7 days by default, with pinning. History is stored locally with 0700 permissions and excluded from backups.
- **Quick notes:** a list and an editor that autosave locally. Any note can be sent to Google Tasks.

### Music and System ([notes](notes/notch-media-system.md))

- **Music** gains album art, an accent color from the artwork, seeking, shuffle, repeat, favorite, a volume slider and an output-device menu, for Music and Spotify.
- **System** shows CPU, memory and pressure, network, disk, battery health and thermal state, with sparklines. It samples only while the module is on screen.
- **Camera** gains a pre-meeting footer.
- The tab's now-playing activity and optional CPU or network reading poll only while the closed tab can be seen.

### Focus tools ([notes](notes/notch-focus-tools.md))

- **Focus module:** a 5 to 180 minute duration slider, a weekly insights row with streak and goal, and Pomodoro from the module.
- **Stopwatch** with laps. It keeps time across sleep and restarts.
- **Keep awake** for a set time, until a time, indefinitely or during focus sessions, through a public IOKit power assertion.
- **Shortcuts:** run a chosen shortcut when focus starts or ends.

### Calendar, meeting notifications and weather ([ADR 0021](adr/0021-weather.md), [notes](notes/notch-calendar.md))

- **Calendar module:** a mini-calendar with event and deadline dots, a glance at the next meeting with one-click Join for Zoom, Google Meet and Teams, a day agenda with what's due, and a quick event form. The form writes to approved calendars through the usual Google outbox.
- **Meeting notifications** arrive 1 minute before meetings with a link, with a Join action. You can change the lead time and scope. They follow the nudge settings for titles, pause and custom quiet hours.
- **Weather** is off by default. It comes from Open-Meteo, a free service with no account, using approximate location. It shows beside today's schedule and optionally on the closed tab.
- The Calendar page and command bar use the same meeting-link detection.

### Agents ([ADR 0020](adr/0020-agent-activity-api.md), [notes](notes/notch-agents.md))

- Local tools report runs through `eave://activity?…`. The route is display-only: it can't trigger actions. Input is sanitized, capped and rate-limited, kept in memory and never logged.
- The closed tab shows "Claude needs you", a running timer or a brief completion mark. The Agents module groups runs by project, with a timeline for each.
- Notifications for waiting, done and failed runs arrive while Eave isn't frontmost.
- `scripts/eave-activity` and `scripts/eave-run`, plus example Claude Code hooks and a Codex `notify` setup, are opt-in. Eave doesn't change `~/.claude` or `~/.codex`.

### First-run setup ([ADR 0027](adr/0027-first-run-setup.md))

- A fresh install opens **Set Up Eave**, a 12-step walkthrough: Welcome, Appearance, the Notch, Modules, Live Activities, Focus, Notifications, Accounts, Music & Weather, Shelf & Clipboard, Privacy & Agents, and All Set.
- Each step has an animated illustration and the real controls. A choice takes effect right away, because each control writes the same setting as Settings. Quitting part-way resumes at the same step next launch. After three launches closed without finishing, setup stops opening by itself.
- Permission prompts appear only when you press the button for them. Google, Canvas and Reminders are optional and can be skipped.
- All Set summarizes what's on, connected or skipped, with links back to each step. **Start Using Eave** opens Today and briefly opens the notch when it's on.
- Existing installs aren't interrupted. The menu bar's **Set Up Eave…** row shows a **New** chip instead. Run setup again from Settings → General, the menu bar, the Today empty state or the Window menu.

## Not built

These were left out because they need private APIs, Accessibility control, a paid service or a paid developer team, or because they don't serve how Eave is used:

- browser media and lyrics
- one-click paste into the active app
- answering agent approvals from the notch
- lock-screen widgets
- HUD replacements and notification mirroring
- AirPods batteries
- window snapping
- stocks, pets and seasonal effects
- a Downloads activity, which was declined

## Verification

- `./scripts/test.sh` passes the full suite.
- `./scripts/build.sh` builds with no warnings, and the signed Release builds.
- The render gallery covers the new notch surfaces and every setup step (`setup-*`) in light and dark.
- Manual checks are listed at the end of each stream's note. Several can only be done physically:
  - trackpad haptics, swipes and press and hold
  - Esc and arrow keys after the global shortcut
  - VoiceOver speech
  - Notification Center actions
  - Focus filter detection in a signed Xcode build
  - location and paste-access prompts
  - camera and microphone indicators
  - agent hooks from a real Claude Code session
  - the setup window's keyboard shortcuts, its automatic opening on a fresh install, and its permission buttons
