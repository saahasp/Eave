# Eave

Eave is a native macOS productivity app that lives in your MacBook's notch. It brings your day into one place: focus timers, Google Tasks, Google Calendar, Canvas deadlines, Apple Reminders and countdowns, plus a notch "island" with live activities, a file shelf, clipboard history, music controls and coding-agent status. It's written in Swift and SwiftUI, runs locally, and is free and open source under the [MIT License](LICENSE).

[Download the latest release](https://github.com/saahasp/Eave/releases/latest) · [Report a bug](https://github.com/saahasp/Eave/issues/new/choose) · [Contributing](CONTRIBUTING.md)

<!-- SCREENSHOTS -->
<p align="center">
  <img src="docs/assets/screenshots/hero-open-music.png" alt="The Eave island expanded under the notch, showing the music module with playback controls" width="100%">
</p>

<table>
  <tr>
    <td width="50%"><img src="docs/assets/screenshots/open-focus.png" alt="The Focus module with a running 38-minute timer and Pause, Stop and +5 min controls"></td>
    <td width="50%"><img src="docs/assets/screenshots/open-music.png" alt="The music module with album art, a progress bar and playback controls"></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/assets/screenshots/compact-timer.png" alt="The closed island wrapping the camera housing, with a focus timer counting down beside it"></td>
    <td width="50%"><img src="docs/assets/screenshots/peek-meeting.png" alt="A peek dropping out of the notch: Design review starts in 1 minute"></td>
  </tr>
</table>

<sub>Rendered from the real SwiftUI views with synthetic data by <code>scripts/make-shots.sh</code>.</sub>
<!-- /SCREENSHOTS -->

## Features

### The notch

- **Island.** On a Mac with a notch, the closed tab wraps the camera housing like an island. Live activities sit on either side: the focus timer with inline Pause, +5 min and Stop; a countdown to your next meeting with Join; battery alerts with the time remaining; camera and microphone use by other apps; your Focus mode; now playing; and coding-agent runs. Displays without a notch get a floating panel instead.
- **Peeks.** Short, glanceable notices drop out of the notch for things that just happened (a meeting about to start, a task completed, a new track, an agent needing you, a deadline, a change of audio output or connectivity) and tuck back in on their own.
- **Hover, click and gestures.** Hover to peek, keep hovering to expand, click to pin. Esc, swipe up or a click outside closes it. ⌘1–9 jumps between modules, and dragging files onto the tab opens the shelf.
- **Privacy mode.** The notch hides its personal content while your screen is shared or mirrored, and it's hidden from screenshots and recordings by default. Clipboard and Notes can require Touch ID. Turn privacy mode on manually from the right-click menu.

### Notch modules

Choose and order modules in **Settings → Notch → Modules**.

| Module | What it does |
| --- | --- |
| Focus | Focus and Pomodoro timers, a stopwatch with laps, and keep-awake |
| Tasks | Your Google Tasks, with quick capture |
| Calendar | Today's agenda with meeting countdowns, Join buttons and meeting notifications, plus an optional forecast from Open-Meteo (uses approximate location) |
| Countdowns | Local countdowns to exams, trips and deadlines |
| Music | Now playing and controls for Apple Music and Spotify, with output switching |
| Camera | A mirror preview from your camera. Nothing is recorded |
| Shelf | Drop files, images or text to keep copies, then drag them out later. Convert, combine into a PDF, zip, AirDrop or remove an image background |
| Clipboard | Opt-in clipboard history that skips passwords, concealed items and apps you exclude |
| Notes | Quick local notes |
| System | CPU, memory, network, disk, and battery with time remaining at a glance |
| Agents | Status of Claude Code, Codex and long terminal runs, plus optional Claude Code and Codex usage |

### The workspace

- **Today.** Your agenda, due work and free study windows in one view. **Up next** ranks open Google Tasks and Canvas assignments and starts linked focus.
- **Plan my day.** Proposes study sessions in your free time around your deadlines, sized from your focus history. A week strip warns you when a week is overcommitted, and a short daily brief opens Today, phrased on your Mac by Apple Intelligence when it's available.
- **Deadline nudges.** Reminders a day before each deadline, a morning summary, quiet hours, and actions to Start focus, Open or Mark Done.
- **Focus insights.** This week's focus by day, course and task, compared with last week, with a streak and an optional daily goal.
- **Command bar.** Press **Control–Option–Space** to search tasks and events, check your agenda, control the timer, and capture phrases such as "Submit lab report Friday".
- **Menu bar.** A mini-dashboard with the focus timer, your next event and due work.
- **Guided tour.** A short on-screen tour points at the real notch, its tabs and live activities, the command bar shortcut and the menu bar item, and moves on as you try each one. Run it from **Help → Take the Tour** or the menu bar.
- **Shortcuts, Spotlight and Siri.** Start, pause, extend and stop focus, ask for the next deadline or today's focus, and open Today or Calendar.

### Claude Code and Codex usage

The Agents module can show your Claude Code and Codex tokens for today, this week and this month, with an estimated cost, a daily trend, and the projects and models that used the most. It also lists sessions that are running now. Nothing is read until you click **Connect Claude Code** or **Connect Codex**, which opens a panel already inside `~/.claude` or `~/.codex` where you click **Allow Access**. Eave reads only token counts, model names and project folder names from the session logs, on your Mac. It never opens credential files and makes no network requests for this feature. Finished Codex sessions, which Codex compresses, are included too. To see when an agent needs you or finishes, opt in to the hooks described in [docs/notes/notch-agents.md](docs/notes/notch-agents.md).

## Requirements

- macOS 26 (Tahoe) or later
- An Apple silicon or Intel Mac. The release DMG is a universal build.
- A MacBook with a notch for the island. Other displays use a floating notch panel.
- Optional: a Google account for Tasks and Calendar, and a Canvas calendar feed URL.

## Install

1. Download `Eave-<version>.dmg` from the [latest release](https://github.com/saahasp/Eave/releases/latest).
2. Open the DMG and drag **Eave** to **Applications**.
3. Open Eave. The release is ad-hoc signed, not notarized by Apple, so macOS blocks the first launch. To allow it:
   - Open **System Settings → Privacy & Security**, scroll to the message about Eave, and click **Open Anyway**. Confirm with your password or Touch ID.
   - Advanced: remove the quarantine attribute in Terminal with `xattr -dr com.apple.quarantine /Applications/Eave.app`. Only do this for a copy you downloaded from this repository's releases.
4. **Set Up Eave** opens on first launch with a quick start that takes less than a minute: turn on the notch, connect Google Tasks and Calendar with one sign-in, add optional extras (Canvas, Apple Reminders, notifications, weather and music) and take a short tour. Each choice takes effect right away and everything can be skipped. **Customize More…** on the last screen walks through every setting in detail. Run it again from **Settings → General → Run Setup Again…** or the menu bar.
5. macOS asks for permissions only when you use a feature that needs them, such as notifications, calendars and reminders, the camera, location for weather, or Automation for music players. In setup, each prompt appears only after you press its button.

If you prefer not to run an unnotarized app, [build it from source](#build-from-source).

## Set up Google Tasks and Calendar

**If you downloaded the release DMG**, click **Continue with Google** on the Connect Google screen of setup (or later in **Settings → Accounts**). Approve once in your browser and both Google Tasks and Google Calendar connect. The same approval lets Eave check off and edit tasks and events in calendars you own; make any list view only in **Settings → Lists**. That's all, once the maintainer has configured Eave's Google client for the release (see [docs/google-oauth-maintainer.md](docs/google-oauth-maintainer.md)). Until Google finishes verifying the app, Google shows "Google hasn't verified this app"; choose **Advanced → Go to Eave (unsafe)** to continue. Eave's source is public, so you can check what it does.

Eave talks to Google directly from your Mac. There's no Eave server: tasks and events are cached on your Mac, the sign-in token is stored in your Keychain, and nothing is sent anywhere else. See the [privacy policy](https://saahasp.github.io/Eave/privacy.html) and [ADR 0028](docs/adr/0028-one-click-google-sign-in.md).

### Building from source, or using your own OAuth client

In plain terms: a build from source doesn't come with Eave's Google sign-in, so you make your own free sign-in key (Google calls it an *OAuth client*) with your Google account. It takes about five minutes with the steps below, and you only do it once. Setup's Connect Google screen then offers **Open the Guide** (this section) and **Choose Key File…** for the file Google gives you; Settings shows the same import flow.

Technically, a build from source doesn't include a Google client unless you add one. You can either bundle your own client into your builds (copy `config/GoogleClient.local.xcconfig.example` to `config/GoogleClient.local.xcconfig`, which git ignores, and fill in your Desktop client's ID and secret), or import its JSON file in Settings. Anyone can also use their own client in the release build, under **Settings → Accounts → Google → Advanced → Use Your Own OAuth Client…**; it takes priority over the built-in one.

**How Eave loads an imported client.** **Choose OAuth Client File…** (or **Use Your Own OAuth Client…**) opens a file picker for the JSON file Google gives you. Eave reads the file once (it must be under 64 KB, contain an `installed` client whose ID ends in `.apps.googleusercontent.com`, and include a client secret) and stores the client ID and secret in your Keychain. It doesn't keep or copy the file, so you can delete it afterwards. Sign-in uses the system browser with PKCE and a temporary loopback port on `127.0.0.1`, and the resulting refresh token is stored in Keychain as well.

To create your own client:

1. **Create a project.** Sign in to the [Google Cloud Console](https://console.cloud.google.com/) and create a project, for example "Eave". Personal accounts can use [Personal mode](https://console.cloud.google.com/auth/overview/personal), which avoids the seven-day token expiry of apps in Testing.
2. **Enable the APIs.** In that project, enable the [Google Tasks API](https://console.cloud.google.com/apis/library/tasks.googleapis.com) and the [Google Calendar API](https://console.cloud.google.com/apis/library/calendar-json.googleapis.com).
3. **Configure Google Auth Platform.**
   - **Branding:** enter an app name and your support email.
   - **Audience:** choose Personal mode if it's offered. Otherwise choose **External**, keep the app in **Testing**, and add your own Google account under **Test users**. Testing grants expire after seven days, after which you reconnect.
   - **Data Access:** add the scopes Eave requests:

     | Use | Scopes |
     | --- | --- |
     | Read Tasks | `https://www.googleapis.com/auth/tasks.readonly` |
     | Read Calendar | `https://www.googleapis.com/auth/calendar.calendarlist.readonly`, `https://www.googleapis.com/auth/calendar.events.readonly` |
     | Edit (requested in the same sign-in) | `openid`, `https://www.googleapis.com/auth/userinfo.email`, `https://www.googleapis.com/auth/tasks`, `https://www.googleapis.com/auth/calendar.events.owned` |

4. **Create the client.** Under **Clients → Create client**, choose **Desktop app** and download its JSON. Desktop clients use a loopback redirect, so you don't register a redirect URL. Keep the file outside any git repository.
5. **Import it.** In Eave, open **Settings → Accounts**, click **Choose OAuth Client File…** (or **Advanced → Use Your Own OAuth Client…**) and choose the downloaded JSON. Or put the ID and secret in `config/GoogleClient.local.xcconfig` and rebuild.
6. **Connect.** Click **Continue with Google** and approve access in your browser once. **Connect** on each row still connects one source at a time, read-only.
7. **Edits.** With your own client, the developer write gate under **Settings → Lists** applies: a separate consent and collections approved one by one. See [docs/phase-3.md](docs/phase-3.md).

To use a different client later, open **Advanced → Replace Your OAuth Client…** and reconnect. Builds that include Eave's Google sign-in always use it. You can add read-only calendars from other Google accounts with **Add Google Calendar Account…**. To revoke access, disconnect in Eave and remove Eave from your [Google Account connections](https://myaccount.google.com/connections).

Google tokens live in your Keychain. The downloaded build stores them in the login keychain, so after an update macOS may ask once per saved item whether Eave can use it; choose **Always Allow**. If you deny it, reconnect the account in Settings.

### Canvas

Copy your Calendar Feed URL from Canvas (Calendar → Calendar Feed) and paste it in **Settings → Accounts → Canvas**. Eave stores the URL in Keychain, only reads the feed, and never changes anything in Canvas.

## Build from source

You need full Xcode with the macOS 26 SDK or later and Swift 6.2 or later. There are no third-party package dependencies.

```sh
git clone https://github.com/saahasp/Eave.git
cd Eave
./scripts/test.sh                       # run the test suite
./scripts/build.sh                      # ad-hoc signed app in .build/app/release
open .build/app/release/Eave.app
```

For a build signed with your Apple Development identity (keeps Keychain items device-only and enables App Intents):

1. Create `config/Signing.local.xcconfig` (ignored by git) with `DEVELOPMENT_TEAM = <your team ID>`, or choose your team in Xcode under **Signing & Capabilities**. A free Personal Team works.
2. Build and install:

   ```sh
   ./scripts/build-development.sh Release
   ./scripts/install-development.sh --from-built "$PWD/.build/xcode/Build/Products/Release/Eave.app"
   open "$HOME/Applications/Eave.app"
   ```

   The installer defaults to `~/Applications/Eave.app`. Pass `--destination <path>` to install elsewhere, and quit Eave first.

`scripts/render-gallery.sh` renders every main surface with synthetic data into PNGs for visual review, without touching your data. `scripts/check-public.sh` scans tracked files for personal data before you open a pull request.

## Privacy

Eave is local-first. There are no accounts, analytics, telemetry or Eave servers.

- **Stays on your Mac:** focus history, plans, countdowns, notes, the shelf, clipboard history, cached tasks and events, and everything the notch shows. Data lives in the app's sandbox container. Credentials and tokens live in Keychain.
- **Leaves your Mac only when you set it up:**
  - **Google** (`oauth2.googleapis.com`, `accounts.google.com`, `tasks.googleapis.com`, `www.googleapis.com`) to sign in and sync Tasks and Calendar, using Eave's built-in client or your own.
  - **Open-Meteo** (`api.open-meteo.com`) for weather, if you turn it on. Eave sends coordinates rounded to about 1 km and no identifiers.
  - **Canvas**, your institution's calendar feed URL, if you configure it.
  - **Spotify's artwork CDN**, to show album art for the track Spotify is playing, if you connect Spotify.
- **On-device AI:** the daily brief uses Apple Intelligence on your Mac when available, and falls back to a template otherwise.
- **Clipboard history** is off by default, skips password managers and concealed items, and is excluded from backups.

## Architecture

SwiftUI owns the workspace and presentation state, with focused AppKit bridges for the notch, menu bar and command panel. The Swift package separates pure domain logic (`EaveDomain`), SQLite persistence (`EavePersistence`), macOS platform adapters (`EavePlatform`) and Google sync (`EaveSync`). Google and EventKit keep ownership of their records. See [docs/architecture.md](docs/architecture.md) and the [architecture decision records](docs/adr/README.md).

## Documentation

| Document | Contents |
| --- | --- |
| [Architecture](docs/architecture.md) | Boundaries, storage, sync, authentication, and privacy |
| [Architecture decision records](docs/adr/README.md) | Decisions and rationale |
| [Product and UX](docs/experience.md) | Workspace, launcher, notch, and accessibility |
| [Eave 2.6](docs/eave-2.6.md) | Notch platform: live activities, shelf, clipboard and notes, Music and System, focus tools, Calendar, meeting notifications, weather and agents |
| [Eave 2.7](docs/eave-2.7.md) | Easy setup: a five-screen quick start, one-click Google, optional Canvas and extras, and a guided on-screen tour |
| [Eave 2.8](docs/eave-2.8.md) | Sign in once: one Google approval to view and edit, Settings → Lists, and simpler Accounts |
| [Eave 2.9](docs/eave-2.9.md) | Smooth start: one-click Open Anyway and location, a tour of the whole notch, and Claude Code and Codex usage |
| [Eave 2.5](docs/eave-2.5.md) | Plan my day, workload outlook, the on-device daily brief, background refresh, Liquid Glass and the render gallery |
| [Eave 2.4](docs/eave-2.4.md) | Focus insights, session extension, App Intents, and the Today, menu bar, notch, Settings and Tasks polish |
| [Eave 2.3](docs/eave-2.3.md) | Deadline nudges, the notch study-gap suggestion, Canvas direct links and schema v5 |
| [Eave 2.2](docs/eave-2.2.md) and [2.2.1](docs/eave-2.2.1.md) | Canvas deadlines, linked focus, design system and the Canvas past-due policy |
| [Eave 2.1](docs/eave-2.1.md) and [2.1.1](docs/eave-2.1.1.md) | Daily planning, command capture, study hours and focus history |
| [Eave 2.0](docs/eave-2.md) and [Daily Productivity 2.0](docs/daily-productivity-2.md) | Focus transitions, Calendar accounts, notch, media, and camera |
| [Google setup](docs/phase-2.md) and [connected features](docs/phase-3.md) | Provider setup, write approvals and verification |
| [Platform research](docs/platform.md) and [Phase 0 verification](docs/phase-0.md) | Toolchain, signing, and feasibility evidence |
| [Roadmap](docs/roadmap.md) and [Git workflow](docs/git-workflow.md) | Future milestones, release verification, and recovery |

## Contributing

Contributions are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) and [AGENTS.md](AGENTS.md) for the engineering rules, and follow the [Code of Conduct](CODE_OF_CONDUCT.md). Report security issues privately as described in [SECURITY.md](SECURITY.md).

## License and credits

Eave is released under the [MIT License](LICENSE). Copyright (c) 2026 saahasp and Eave contributors.

- Created and maintained by [saahasp](https://github.com/saahasp).
- Third-party code and its licenses are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- Weather data by [Open-Meteo](https://open-meteo.com/).
