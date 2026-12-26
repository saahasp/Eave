# Notch media and system (2.6 · Notch Platform)

The media and system stream of [ADR 0017](../adr/0017-notch-platform.md). It covers the Music module, the now-playing activity, the Camera module's pre-meeting footer, the System module and the optional compact-stats activity. It adds no permissions, entitlements or dependencies. Music and Spotify control still uses AppleEvents with the existing Automation entitlements, on the 2.5 dedicated serial queue. The pure logic is in `EaveDomain/SystemReadings.swift` and `EaveDomain/NotchMedia.swift`, and `NotchMediaSystemTests.swift` covers it.

## Music

- **Now-playing activity** (`MediaActivityProvider`, `eave.media/nowPlaying`).
  - While Music or Spotify plays, the closed tab shows a 16-point copy of the album art on the leading side and three small playing bars in the artwork accent on the trailing side.
  - It's ambient and 72 points wide, so a timer or alert always takes the tab. It can sit beside the deadline signal. Clicking it opens Music.
  - VoiceOver reads "Now playing in Spotify: Title by Artist". The floating tab adds the title.
  - The bars are Core Animation layers, so they cost the app nothing per frame and stop drawing when the tab's window isn't on screen. They hold still under Reduce Motion or with **Animate changes** off. The activity exists only while a track plays.
  - **Settings → Notch → Media and system → Show what's playing on the closed notch** (`notch.mediaSystem.nowPlaying`) is on by default. The activity also needs the notch on and the Music module visible in the strip.
- **How it reads players.** `NotchMusic` has two clients and reads only while one is active.
  - *The module client* is the Music module or the Now Playing row, driven by `NotchController` as in 2.5. It polls every 4 s while playing and every 12 s otherwise.
  - *The activity client* is driven by `SystemStats`. It reads once at start, again when a player posts its public distributed notification (`com.apple.Music.playerInfo`, `com.spotify.client.PlaybackStateChanged`) or launches or quits, and polls every 4 s only while something plays. Once playback stops it waits for the next notification. It never prompts for Automation access, and it pauses while the displays or the Mac sleep.
- **Artwork accent.** Artwork is processed once per track off the main actor into a 256-pixel display copy, a 32-pixel thumbnail and a CIAreaAverage color. The last 16 tracks are cached.
  - `ArtworkAccent` keeps the average hue and blends it toward white (toward black on light glass) only as far as it takes to reach 3:1 against the panel, or 4.5:1 with Increase Contrast. Near-grey artwork falls back to the system accent.
  - The accent tints the play button, with a black or white glyph, whichever reads better. It also tints the timeline, the volume slider and the toggles that are on.
  - Music artwork now loads too, from `raw data of artwork 1 of current track` (capped at 8 MB). Spotify still loads only from `i.scdn.co`.
- **Controls.**
  - Seeking uses the existing `player position` slider.
  - **Shuffle**: Music `shuffle enabled`, Spotify `shuffling`.
  - **Repeat**: Music `song repeat` cycles off, all, one. Spotify `repeating` toggles off and all.
  - **Favorite**: Music `favorited` on the current track. Spotify's `starred` is read-only, so it's hidden there.
  - Spotify's dictionary gives "shuffling enabled" the same code as "repeating enabled" (`pReE`), so neither is read.
  - Any property a player doesn't answer hides its control.
  - Toggles show their state with a filled backing as well as color, and VoiceOver reads them as On or Off ("Repeat all").
- **Volume and output.**
  - A slider replaces the 0/25/50/75/100 menu for the player's own volume. Dragging sends once on release, and keyboard steps send at once.
  - The speaker menu lists CoreAudio output devices and sets the default output (`kAudioHardwarePropertyDefaultOutputDevice`). It's public and needs no permission.
  - It listens for device changes only while the Music module shows, and reads and writes on a private queue. If macOS refuses the change, the module says so.
- **Skipped.**
  - Browser and YouTube media need MediaRemote, which is private.
  - Lyrics need a third-party service.

## Camera

- The mirror is unchanged.
- A footer reads "Next meeting in 6 min · Project sync · Join" when a synced timed event with an https meeting link starts within 15 minutes. It shows in every camera state, including off.
  - It stays for 5 minutes after the start ("Meeting started 3 min ago") until the event ends.
  - Links with credentials are rejected.
  - It reads the in-memory calendar projection through the context and re-evaluates once a minute while the module is open.
- **Lighting hint skipped.** Average frame luminance would need an `AVCaptureVideoDataOutput` on the running session, which delivers every frame to the app. Sampling one frame means reconfiguring the session, which makes the preview hitch. Neither is cheap or trivially correct.

## System

- **Readings.** Six tiles, each a single VoiceOver element with a label and value:
  - **CPU** across all cores, from `host_processor_info` tick deltas taken modulo 2³².
  - **Memory used**: app, wired and compressed memory, as Activity Monitor counts it (`host_statistics64`). Pressure comes from `kern.memorystatus_vm_pressure_level` plus a `DISPATCH_SOURCE_TYPE_MEMORYPRESSURE` source.
  - **Network** down and up, from `getifaddrs` byte deltas. Loopback, interfaces that are down, and `utun`/`ipsec` tunnels are excluded, so VPN traffic isn't counted twice. Deltas handle the 32-bit counter wrap, and a delta of 2³¹ or more is treated as an interface reset.
  - **Startup disk** free space for important use. It's read every 30 s.
  - **Battery**: percent, charging state and time remaining from IOPowerSources, plus `BatteryHealth` or `BatteryHealthCondition` when macOS provides them. There are no cycle counts or private keys. A Mac without a battery shows Power · Adapter.
  - **Thermal state** comes from `ProcessInfo.thermalState`.
- **Sparklines.** CPU, memory and network down and up draw the last 60 samples from a `SampleRing`. The lines thicken with Increase Contrast.
- **Cost.**
  - It samples every 2 s, off the main actor, only while the System module is on screen, using `onAppear`/`onDisappear`. The first rate appears 1 s after opening.
  - Nothing runs while the notch is off, the module is closed, or the displays sleep. Battery alerts stay with the live activities stream; this module only displays.
  - An Activity Monitor button opens the app.
- **Compact-stats activity** (`eave.media/stats`), off by default.
  - **Settings → Notch → Media and system → System reading on the closed notch** offers CPU use or Network speed (`notch.mediaSystem.compactStat`).
  - **Cost:** while it's on and the notch is on, it samples every 5 s with 1.25 s tolerance. Each sample reads only that one counter: a `host_processor_info` call or a `getifaddrs` walk, well under a millisecond.
  - Only the digits re-render. The activity's VoiceOver label ("CPU use about 20 percent") changes in steps, so the tab doesn't rebuild every sample.

## Tests

`NotchMediaSystemTests.swift` uses only synthetic values:

- CPU deltas, including counter wraparound and readings that can't be compared.
- Network rates, including summing interfaces, the 32-bit wrap, a counter reset, and appearing or disappearing interfaces.
- Memory pressure levels and battery readings, including estimating and charged.
- The ring buffer.
- Formatting.
- WCAG contrast and the accent adjustment on the notch, light glass and Increase Contrast, plus the grey fallback and glyph choice.
- Four-character codes, Music and Spotify option parsing from synthetic codes such as "kRp1", and the repeat cycle.
- The pre-meeting footer's window, grace period, link validation and minute rounding.

Run them with `./scripts/swift-local.sh test --filter "NotchSystemStatsTests|NotchSampleRingTests|NotchSystemFormatTests|NotchArtworkAccentTests|NotchPlayerOptionsTests|NotchMeetingSoonTests"`.

## Gallery surfaces for the coordinator

`NotchMusic.showPreview(title:artist:player:colors:)` loads a synthetic playing track with generated gradient artwork. `SystemStats` fills synthetic readings when the System module appears in a controller that never started. Suggested surfaces:

- `notch-music`: a preview controller on `.music` after `controller.music.showPreview(title: "Synthetic Song Title", artist: "Example Artist")`, 484 × 244.
- `notch-music-spotify`: the same with `player: .spotify` and dark navy colors, to show the contrast lift and the hidden Favorite.
- `notch-compact-music`: the compact tab (module nil, idle model) after `showPreview`, about 160 × 32.
- `notch-system`: `notchSurface("notch-system", model: idle, module: .system)`.
- `notch-camera-meeting`: `NotchCameraView(camera: NotchCamera(), google:)` with a calendar fixture that has an event with a `meetingLink` 6 minutes after `fixtures.now`.

## Manual checks

1. Play in Music, then in Spotify, with the notch closed. Album art and moving bars should appear within a second or two, and the deadline signal should step aside or sit beside them. Pause, and the activity should leave. Turn on Reduce Motion, and the bars should hold still.
2. Skip tracks with the notch closed. The art should follow. If it doesn't change until you open Music, the sandbox isn't delivering the players' distributed notifications. Report it.
3. In the Music module, check Shuffle, Repeat (Music cycles off, all, one) and Favorite in Music. In Spotify, check Shuffle and Repeat, with Favorite hidden. Then drag the progress bar and the volume slider.
4. Open the speaker menu, switch to headphones or AirPlay, and check that sound moves and the menu follows. If macOS refuses inside the sandbox, the module says so. Report that too.
5. Check that the play button and toggles are readable on very dark, very pale and grey album art, and with Increase Contrast.
6. Create a test event with a Meet link 10 minutes out on a dedicated test calendar, and open Camera. The footer should count down, and Join should open the link.
7. Open System and compare it with Activity Monitor: CPU, Memory Used, network and disk free. Check battery time remaining on battery and while charging.
8. Turn on the compact CPU reading, then Network. Each should update about every 5 s on the closed tab.
9. With VoiceOver on, check the tiles, the toggles ("Shuffle, On"), the output menu and both activities.
