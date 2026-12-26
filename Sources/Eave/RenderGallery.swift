import AppKit
import EaveDomain
import EavePlatform
import SwiftUI

/// Developer render gallery: `Eave --render-gallery <output-dir> [--appearance light|dark]`.
///
/// Renders the real SwiftUI surfaces with ``GalleryFixtures`` into offscreen windows and writes 2x PNGs. Preview only:
/// every model uses its preview initializer, so nothing opens the default store, Keychain, caches, the network,
/// EventKit, the camera or Notification Center. `@AppStorage` reads come from an in-memory registration domain and
/// nothing writes defaults. The only files written are the PNGs and a temporary store that is removed afterwards.
@MainActor
enum RenderGallery {
    enum Failure: Error, CustomStringConvertible {
        case arguments, capture(String)

        var description: String {
            switch self {
            case .arguments: "Usage: Eave --render-gallery <output-dir> [--appearance light|dark]"
            case .capture(let name): "Couldn’t capture \(name)"
            }
        }
    }

    static func run(_ arguments: [String]) async -> Int32 {
        do {
            let (output, schemes) = try parse(arguments)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            NSApplication.shared.setActivationPolicy(.prohibited)
            let scratch = FileManager.default.temporaryDirectory
                .appendingPathComponent("eave-render-gallery-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: scratch) }
            let fixtures = GalleryFixtures()
            print("Render gallery at \(fixtures.now.formatted(date: .complete, time: .standard)) (\(fixtures.calendar.timeZone.identifier))")
            fflush(stdout)
            let gallery = try Gallery(fixtures: fixtures, scratch: scratch)
            for scheme in schemes {
                // EAVE_GALLERY_ONLY=today,menu-bar renders a subset while iterating on a view.
                let only = ProcessInfo.processInfo.environment["EAVE_GALLERY_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
                for surface in gallery.surfaces where only?.contains(surface.name) ?? true {
                    let name = "\(surface.name)-\(scheme == .dark ? "dark" : "light").png"
                    let url = output.appendingPathComponent(name)
                    try await render(surface, scheme: scheme, tick: gallery.tickReference, to: url)
                    print(url.path)
                    fflush(stdout)
                }
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data("FAIL --render-gallery: \(error)\n".utf8))
            return 1
        }
    }

    private static func parse(_ arguments: [String]) throws -> (URL, [ColorScheme]) {
        guard let path = arguments.first, !path.hasPrefix("--") else { throw Failure.arguments }
        var schemes: [ColorScheme] = [.light, .dark]
        var rest = arguments.dropFirst()
        while let flag = rest.popFirst() {
            guard flag == "--appearance", let value = rest.popFirst() else { throw Failure.arguments }
            switch value {
            case "light": schemes = [.light]
            case "dark": schemes = [.dark]
            default: throw Failure.arguments
            }
        }
        return (URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL, schemes)
    }

    // MARK: Surfaces

    @MainActor
    struct Surface {
        let name: String
        let width: CGFloat
        /// Nil sizes the window to the content's fitting height.
        let height: CGFloat?
        var settle: Duration = .milliseconds(1200)
        /// The backdrop behind the content. Attached notch panels sit on black.
        var backdrop: NSColor = .windowBackgroundColor
        /// Registered defaults for `@AppStorage` reads in this surface.
        var defaults: [String: Any]
        /// The height the content asks for once it has settled, for surfaces sized by their owner (the notch).
        var requestedHeight: (@MainActor () -> CGFloat?)? = nil
        /// Runs after the first settle, for example to open a review or select a tab. Returns false on failure.
        var interact: (@MainActor (NSView) async -> Bool)? = nil
        let content: @MainActor () -> AnyView
    }

    /// The models and connections every surface shares. The running variants get their own model.
    @MainActor
    private struct Gallery {
        let surfaces: [Surface]
        /// When the running timer's clock sample was taken. Its displayed seconds tick on this phase.
        let tickReference: Date

        init(fixtures: GalleryFixtures, scratch: URL) throws {
            let idleDirectory = scratch.appendingPathComponent("idle", isDirectory: true)
            let runningDirectory = scratch.appendingPathComponent("running", isDirectory: true)
            for directory in [idleDirectory, runningDirectory] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            let idle = try ProductivityModel(preview: fixtures.snapshot, history: fixtures.history, directory: idleDirectory)
            tickReference = .now
            let running = try ProductivityModel(preview: fixtures.snapshot, history: fixtures.history,
                                                directory: runningDirectory, prepare: fixtures.startRunningFocus)
            // A namespace no real install uses, so collection reads come from defaults and nothing is shared.
            let collections = CollectionSettings(namespace: UUID(uuidString: "6A11E2A0-0000-4000-8000-0000000000FF"))
            let google = GoogleConnections(previewSnapshots: fixtures.googleSnapshots, connection: fixtures.googleConnection,
                                           email: "student@example.edu", collections: collections)
            let writes = GoogleWrites(preview: collections)
            let releaseCollections = CollectionSettings(namespace: UUID(uuidString: "6A11E2A0-0000-4000-8000-0000000000FE"))
            let releaseGoogle = GoogleConnections(previewSnapshots: fixtures.googleSnapshots, connection: fixtures.googleConnection,
                                                  email: "student@example.edu", collections: releaseCollections,
                                                  bundledClient: .validated(id: "gallery-example.apps.googleusercontent.com",
                                                                            secret: "gallery-example"))
            let releaseWrites = GoogleWrites(preview: releaseCollections, editingAs: "student@example.edu", editable: [
                .tasks: (fixtures.googleSnapshots[.tasks]?.taskLists ?? []).map(\.id),
                .calendar: ["gallery-calendar-personal"],
            ])
            let reminders = AppleReminders(collections: collections)
            let canvas = CanvasConnection(previewSnapshot: fixtures.canvasSnapshot, connection: fixtures.canvasConnection)
            for model in [idle, running] {
                model.taskConnection = { [connection = fixtures.googleConnection] in connection }
            }
            // Reading module sizes migrates and saves when the key is absent; a registered empty value prevents the write.
            UserDefaults.standard.register(defaults: ["notch.moduleSizes.v2": [String: Any]()])
            let notch = NotchPreferences()
            let commandBar = CommandPanelController()
            let nudges = NudgeCoordinator(preview: idle, google: google, writes: writes, canvas: canvas)

            let week = RenderGallery.defaults(["workspace.calendar.mode": "Week"])
            let day = RenderGallery.defaults(["workspace.calendar.mode": "Day"])
            let standard = week

            func page<V: View>(_ title: String, @ViewBuilder _ content: @escaping @MainActor () -> V) -> @MainActor () -> AnyView {
                { AnyView(NavigationStack { content().navigationTitle(title) }) }
            }

            func today(_ model: ProductivityModel) -> @MainActor () -> AnyView {
                page("Today") {
                    TodayView(model: model, google: google, writes: writes, reminders: reminders, canvas: canvas,
                              briefs: DailyBriefStore(writer: TemplateOnlyBriefWriter()),
                              open: { _ in }, openTask: { _ in }, planTask: { _ in })
                }
            }

            /// A notch surface: the expanded `module`, or the closed tab when it's nil. The preview controller is built as
            /// the surface renders, so each appearance starts from fresh state and `prepare` can load fixtures whose
            /// display depends on the clock (completion cues, alerts). `overrides` are defaults a stream reads once in an
            /// initializer; a module hidden by default is shown in the strip, as after turning it on in Settings.
            /// `hovered` renders the closed tab with that activity's inline controls showing. An island surface (ADR 0022)
            /// gets a synthetic housing: the panel grows by its height, and a fake camera housing is drawn over the top
            /// center, so the render shows whether anything sits under the camera.
            func notchSurface(_ name: String, model: ProductivityModel, module: NotchModule?,
                              attachment: NotchGeometry.Attachment = .island, width: CGFloat? = nil,
                              google surfaceGoogle: GoogleConnections? = nil, overrides: [String: Any] = [:],
                              hovered: String? = nil,
                              prepare: @escaping @MainActor (NotchController) -> Void = { _ in }) -> Surface {
                let google = surfaceGoogle ?? google
                var overrides = overrides
                if let module, notch.hidden.contains(module) {
                    overrides["notch.hidden"] = notch.hidden.subtracting([module]).map(\.rawValue)
                }
                if !overrides.isEmpty {
                    // Known modules match, so NotchPreferences never saves its arrangement.
                    overrides["notch.knownModules"] = NotchModule.allCases.map(\.rawValue)
                }
                let box = PreviewBox()
                let island = attachment == .island
                // The expanded island adds the housing band above the module strip; the closed island is the housing height.
                let size = module.map { CGSize(width: $0.naturalSize.width,
                                               height: $0.naturalSize.height + (island ? GalleryFixtures.housing.height : 0)) }
                    ?? CGSize(width: island ? GalleryFixtures.islandGeometry()?.compact.width ?? 112 : 112,
                              height: island ? GalleryFixtures.housing.height : 32)
                let requested: (@MainActor () -> CGFloat?)? = module.map { module in
                    { @MainActor in
                        box.controller?.requestedHeight(for: module).map { $0 + (island ? GalleryFixtures.housing.height : 0) }
                    }
                }
                return Surface(name: name, width: width ?? size.width, height: size.height,
                               backdrop: island ? GalleryFixtures.islandBackdrop : attachment == .detached
                                   ? .windowBackgroundColor : .black,
                               defaults: standard, requestedHeight: requested, content: { [overrides] in
                    let controller = RenderGallery.reading(overrides) {
                        NotchController.preview(settings: overrides.isEmpty ? notch : NotchPreferences(), model: model,
                                                google: google, writes: writes, reminders: reminders, canvas: canvas,
                                                module: module, attachment: attachment,
                                                housing: island ? GalleryFixtures.housing : nil)
                    }
                    box.controller = controller
                    // The Focus filter state is shared; only the surface that shows the moon turns it on.
                    NotchFocusFilterState.shared.preview(active: nil)
                    prepare(controller)
                    let surface: AnyView
                    if module == nil, let hovered {
                        surface = AnyView(NotchCompactTab(controller: controller, google: google, hovered: hovered)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .environment(\.colorScheme, .dark))
                    } else {
                        surface = AnyView(NotchContent(controller: controller, google: google, writes: writes,
                                                       reminders: reminders, canvas: canvas, isCompact: module == nil))
                    }
                    guard island else { return surface }
                    let radii = controller.settings.interaction.radii
                    return AnyView(surface.modifier(GalleryIsland(
                        radius: module == nil ? min(NotchGeometry.islandClosedRadius, max(2, GalleryFixtures.housing.height / 2 - 2))
                                              : NotchGeometry.islandOpenRadius(preference: radii.attachedPanel))))
                })
            }

            /// The live activities stream's system provider, for fixed camera, microphone, battery and Focus state.
            func system(_ controller: NotchController) -> SystemActivityProvider? {
                controller.activities.providers.lazy.compactMap { $0 as? SystemActivityProvider }.first
            }

            /// Feeds agent reports at their backdated times, with notifications off, then returns the clock to now.
            func report(_ reports: [GalleryFixtures.AgentReport], to controller: NotchController) {
                let agents = controller.agents
                agents.deliver = { _ in }
                agents.isFrontmost = { true }
                let reference = Date.now
                for report in reports {
                    agents.now = { reference.addingTimeInterval(-report.secondsAgo) }
                    agents.handle(report.url)
                }
                agents.now = { .now }
            }

            let meetingSoon = GoogleConnections(previewSnapshots: fixtures.meetingSnapshots(startingIn: 4),
                                                connection: fixtures.googleConnection, email: "student@example.edu",
                                                collections: collections)
            let meetingCamera = GoogleConnections(previewSnapshots: fixtures.meetingSnapshots(startingIn: 6),
                                                  connection: fixtures.googleConnection, email: "student@example.edu",
                                                  collections: collections)
            let meetingNow = GoogleConnections(previewSnapshots: fixtures.meetingSnapshots(startingIn: -10),
                                               connection: fixtures.googleConnection, email: "student@example.edu",
                                               collections: collections)
            let weather: [String: Any] = ["notch.calendar.weather": true, NotchWeather.cacheKey: fixtures.weatherCache]
            let lowBattery = NotchBatteryReading(percent: 18, pluggedIn: false, charging: false)
            let criticalBattery = NotchBatteryReading(percent: 9, pluggedIn: false, charging: false)
            let navy = (CGColor(srgbRed: 0.04, green: 0.07, blue: 0.2, alpha: 1), CGColor(srgbRed: 0.02, green: 0.03, blue: 0.1, alpha: 1))

            let notchPlatform: [Surface] = [
                // Shell
                notchSurface("notch-focus-detached", model: running, module: .focus, attachment: .detached),
                // Island (ADR 0022): the expanded panel covers the housing; the closed island wraps it with two ears.
                notchSurface("notch-island-focus", model: running, module: .focus),
                notchSurface("notch-island-music", model: idle, module: .music) {
                    $0.music.showPreview(title: "Synthetic Song Title", artist: "Example Artist")
                },
                // With few modules the tab bar fits in the housing band's left ear (ADR 0022, "Open panel").
                notchSurface("notch-island-few-modules", model: running, module: .focus, overrides: [
                    "notch.order": NotchModule.allCases.map(\.rawValue),
                    "notch.hidden": NotchModule.allCases.filter { ![.focus, .tasks, .calendar, .music].contains($0) }
                        .map(\.rawValue),
                ]),
                notchSurface("notch-island-compact-timer", model: running, module: nil,
                             width: GalleryFixtures.islandCompactWidth(.standard)),
                notchSurface("notch-island-compact-music", model: idle, module: nil,
                             width: GalleryFixtures.islandCompactWidth(.short)) {
                    $0.music.showPreview(title: "Synthetic Song Title", artist: "Example Artist")
                },
            ] + NotchPeekEvent.gallery.map { name, peek, privacy in
                // Peeks (ADR 0023): the closed island widened for an event, and icon-only under privacy mode.
                notchSurface(name, model: idle, module: nil, width: peek.galleryWidth(privacy: privacy)) {
                    $0.presentation.privacyActive = privacy
                    $0.activities.peeks.preview(peek)
                }
            } + [
                // Marketing shot (scripts/make-shots.sh): a track peek whose title fits without scrolling.
                { () -> Surface in
                    let peek = NotchPeekEvent(
                        id: "gallery/track-shot", kind: .track, glyph: .symbol("music.note", tint: JColor.accent),
                        privateGlyph: .symbol("music.note", tint: JColor.accent), privateLabel: "Now playing",
                        text: "Synthetic Song Title", spoken: "Now playing Synthetic Song Title",
                        privateSpoken: "Track changed", module: .music)
                    return notchSurface("notch-island-peek-track-shot", model: idle, module: nil,
                                        width: peek.galleryWidth(privacy: false)) { $0.activities.peeks.preview(peek) }
                }(),
                Surface(name: "notch-settings", width: 605, height: 3400, defaults: standard, content: {
                    AnyView(NotchSettingsView(settings: notch))
                }),
                Surface(name: "settings-notch", width: 605, height: 1400, defaults: standard,
                        interact: { await RenderGallery.selectTab(5, titled: "Notch", in: $0) }, content: {
                    AnyView(EaveSettingsView(model: idle, google: google, writes: writes, reminders: reminders,
                                               canvas: canvas, notch: notch, commandBar: commandBar, nudges: nudges))
                }),
                // Focus tools
                notchSurface("notch-focus-idle", model: idle, module: .focus),
                notchSurface("notch-focus-stopwatch", model: idle, module: .focus,
                             overrides: [FocusTools.stopwatchKey: fixtures.stopwatch]) { $0.focusTools.tool = .stopwatch },
                notchSurface("notch-focus-keep-awake", model: idle, module: .focus) {
                    $0.focusTools.showPreview(keepAwake: .duration(3_600))
                },
                notchSurface("notch-compact-stopwatch", model: idle, module: nil, attachment: .right,
                             overrides: [FocusTools.stopwatchKey: fixtures.stopwatch]),
                notchSurface("notch-compact-keep-awake", model: idle, module: nil, attachment: .right, width: 144) {
                    $0.focusTools.showPreview(keepAwake: .duration(3_600))
                },
                // Calendar and weather
                notchSurface("notch-calendar", model: idle, module: .calendar),
                notchSurface("notch-calendar-weather", model: idle, module: .calendar, overrides: weather),
                notchSurface("notch-compact-idle", model: idle, module: nil, attachment: .right, width: 156,
                             overrides: weather.merging(["notch.calendar.weatherInTab": true]) { _, new in new }),
                // Shelf
                notchSurface("notch-shelf-empty", model: idle, module: .shelf) { $0.shelf.preview([]) },
                notchSurface("notch-shelf", model: idle, module: .shelf) {
                    $0.shelf.preview(fixtures.shelfEntries, selected: fixtures.shelfSelection)
                },
                notchSurface("notch-compact-shelf", model: idle, module: nil, attachment: .right, width: 144) {
                    $0.shelf.preview(fixtures.shelfEntries)
                },
                // Clipboard and notes
                notchSurface("notch-clipboard", model: idle, module: .clipboard) {
                    $0.clipboard.showPreview(fixtures.clipboardEntries)
                },
                // Marketing shots (scripts/make-shots.sh): fewer entries, so no row or tile sits under a scroll edge.
                notchSurface("notch-shelf-shot", model: idle, module: .shelf) {
                    $0.shelf.preview(Array(fixtures.shelfEntries.prefix(5)), selected: fixtures.shelfSelection)
                },
                notchSurface("notch-clipboard-shot", model: idle, module: .clipboard) {
                    $0.clipboard.showPreview(Array(fixtures.clipboardEntries.prefix(3)))
                },
                notchSurface("notch-clipboard-paused", model: idle, module: .clipboard) {
                    $0.clipboard.showPreview(Array(fixtures.clipboardEntries.prefix(1)), status: .needsAccess(.default))
                },
                notchSurface("notch-clipboard-off", model: idle, module: .clipboard) { $0.clipboard.showPreview([], status: .off) },
                notchSurface("notch-notes", model: idle, module: .notes) { $0.notes.showPreview(fixtures.notes) },
                notchSurface("notch-notes-pinned", model: idle, module: .notes) {
                    $0.notes.showPreview(fixtures.notes.enumerated().map { index, note in
                        var note = note
                        note.pinned = index == 2
                        return note
                    })
                },
                // Media and system
                notchSurface("notch-music", model: idle, module: .music) {
                    $0.music.showPreview(title: "Synthetic Song Title", artist: "Example Artist")
                },
                notchSurface("notch-music-spotify", model: idle, module: .music) {
                    $0.music.showPreview(title: "Synthetic Song Title", artist: "Example Artist", player: .spotify, colors: navy)
                },
                notchSurface("notch-compact-music", model: idle, module: nil, attachment: .right, width: 160) {
                    $0.music.showPreview(title: "Synthetic Song Title", artist: "Example Artist")
                },
                notchSurface("notch-system", model: idle, module: .system),
                notchSurface("notch-system-processes", model: idle, module: .system) { $0.systemStats.galleryShowsProcesses = true },
                notchSurface("notch-camera-meeting", model: idle, module: .camera, google: meetingCamera),
                // Live activities
                notchSurface("notch-activity-pair", model: running, module: nil, attachment: .right, width: 224) {
                    system($0)?.preview(battery: lowBattery, minutes: 38, alert: .low(threshold: 20))
                },
                notchSurface("notch-activity-overflow", model: running, module: nil, attachment: .right, width: 204) {
                    system($0)?.preview(camera: true, microphone: true, battery: criticalBattery, minutes: 17,
                                        alert: .low(threshold: 10))
                },
                notchSurface("notch-activity-microphone", model: running, module: nil, attachment: .right, width: 144) {
                    system($0)?.preview(microphone: true)
                },
                notchSurface("notch-activity-hover-timer", model: running, module: nil, attachment: .right, width: 190,
                             hovered: "eave.timer/\(TimerActivityProvider.digitsID)"),
                notchSurface("notch-activity-hover-alert", model: idle, module: nil, attachment: .right, width: 138,
                             hovered: "eave.system/battery-alert") {
                    system($0)?.preview(battery: lowBattery, minutes: 38, alert: .low(threshold: 20))
                },
                notchSurface("notch-activity-ambient", model: idle, module: nil, attachment: .right, width: 104) {
                    system($0)?.preview(focus: true)
                },
                notchSurface("notch-activity-meeting", model: idle, module: nil, attachment: .right, width: 144,
                             google: meetingSoon),
                notchSurface("notch-activity-meeting-now", model: idle, module: nil, attachment: .right, width: 144,
                             google: meetingNow),
                notchSurface("notch-activity-meeting-hover", model: idle, module: nil, attachment: .right, width: 190,
                             google: meetingSoon, hovered: "eave.system/meeting"),
                // Agents
                notchSurface("agents-module", model: idle, module: .agents) { report(fixtures.agentModuleReports, to: $0) },
                notchSurface("agents-usage", model: idle, module: .agents) {
                    report(fixtures.agentModuleReports, to: $0)
                    $0.agents.usage.previewSample()
                },
                notchSurface("agents-usage-connect", model: idle, module: .agents) {
                    $0.agents.usage.preview([.claudeCode: .init(state: .disconnected), .codex: .init(state: .disconnected)])
                },
                notchSurface("agents-empty", model: idle, module: .agents),
                notchSurface("agents-tab-waiting", model: idle, module: nil, attachment: .right, width: 156) {
                    report(fixtures.agentWaitingReports, to: $0)
                },
                notchSurface("agents-tab-running", model: idle, module: nil, attachment: .right, width: 112) {
                    report(fixtures.agentRunningReports, to: $0)
                },
                notchSurface("agents-tab-done", model: idle, module: nil, attachment: .right, width: 32) {
                    report(fixtures.agentDoneReports, to: $0)
                },
            ]

            surfaces = [
                Surface(name: "today", width: 1060, height: 1100, defaults: standard, content: today(idle)),
                Surface(name: "today-plan-my-day", width: 1060, height: 1720, defaults: standard,
                        interact: { host in
                            // "Plan my day" is the topmost 24-point button about 120 points wide.
                            if await RenderGallery.press("Plan my day", in: host) { return true }
                            return await RenderGallery.click(in: host) { $0.height == 24 && (100...140).contains($0.width) }
                        }, content: today(idle)),
                Surface(name: "focus-idle", width: 760, height: 1900, defaults: standard, content: page("Focus Timers") {
                    FocusPage(model: idle, canvas: canvas, openTask: { _ in })
                }),
                Surface(name: "focus-running", width: 760, height: 1000, defaults: standard, content: page("Focus Timers") {
                    FocusPage(model: running, canvas: canvas, openTask: { _ in })
                }),
                Surface(name: "focus-insights", width: 640, height: nil, defaults: standard, content: {
                    AnyView(FocusInsightsSection(model: idle).padding(JSpace.xl))
                }),
                Surface(name: "calendar-week", width: 1240, height: 900, defaults: week, content: page("Calendar") {
                    CalendarPage(model: idle, google: google, writes: writes, reminders: reminders, canvas: canvas,
                                 route: nil, open: { _ in }, openTask: { _ in })
                }),
                Surface(name: "calendar-day", width: 900, height: 900, defaults: day, content: page("Calendar") {
                    CalendarPage(model: idle, google: google, writes: writes, reminders: reminders, canvas: canvas,
                                 route: nil, open: { _ in }, openTask: { _ in })
                }),
                Surface(name: "tasks", width: 960, height: 900, defaults: standard, content: {
                    AnyView(NavigationStack {
                        WorkspaceContent(page: .tasks, title: TaskScope.inbox.title) {
                            GoogleWorkspace(google: google, writes: writes, source: .tasks, reminders: reminders,
                                            taskScope: .inbox, focusTask: { _ in }, planTask: { _ in })
                        }
                    })
                }),
                Surface(name: "countdowns", width: 960, height: 720, defaults: standard, content: {
                    AnyView(NavigationStack {
                        WorkspaceContent(page: .countdowns) { WorkspaceCountdownPanel(model: idle) }
                    })
                }),
                Surface(name: "menu-bar", width: 340, height: nil, defaults: standard, content: {
                    AnyView(FocusMenuView(model: running, google: google, writes: writes, canvas: canvas,
                                          reminders: reminders, commandBar: commandBar, navigate: { _ in },
                                          openTask: { _ in }))
                }),
                notchSurface("notch-focus", model: running, module: .focus),
                notchSurface("notch-tasks", model: idle, module: .tasks),
                notchSurface("notch-compact", model: running, module: nil, attachment: .left),
                Surface(name: "command-bar", width: 670, height: 455, defaults: standard, content: {
                    AnyView(CommandBarView(controller: commandBar, model: idle, google: google, writes: writes,
                                           reminders: reminders, navigate: { _, _ in }))
                }),
                Surface(name: "settings-general", width: 605, height: 760, defaults: standard, content: {
                    AnyView(EaveSettingsView(model: idle, google: google, writes: writes, reminders: reminders,
                                               canvas: canvas, notch: notch, commandBar: commandBar, nudges: nudges))
                }),
                Surface(name: "settings-focus", width: 605, height: 760, defaults: standard,
                        interact: { await RenderGallery.selectTab(1, titled: "Focus", in: $0) }, content: {
                    AnyView(EaveSettingsView(model: idle, google: google, writes: writes, reminders: reminders,
                                               canvas: canvas, notch: notch, commandBar: commandBar, nudges: nudges))
                }),
                Surface(name: "settings-notifications", width: 605, height: 1300, defaults: standard,
                        interact: { await RenderGallery.selectTab(2, titled: "Notifications", in: $0) }, content: {
                    AnyView(EaveSettingsView(model: idle, google: google, writes: writes, reminders: reminders,
                                               canvas: canvas, notch: notch, commandBar: commandBar, nudges: nudges))
                }),
                Surface(name: "settings-accounts", width: 605, height: 900, defaults: standard,
                        interact: { await RenderGallery.selectTab(3, titled: "Accounts", in: $0) }, content: {
                    AnyView(EaveSettingsView(model: idle, google: google, writes: writes, reminders: reminders,
                                               canvas: canvas, notch: notch, commandBar: commandBar, nudges: nudges))
                }),
                Surface(name: "settings-lists", width: 605, height: 760, defaults: standard,
                        interact: { await RenderGallery.selectTab(4, titled: "Lists", in: $0) }, content: {
                    AnyView(EaveSettingsView(model: idle, google: google, writes: writes, reminders: reminders,
                                               canvas: canvas, notch: notch, commandBar: commandBar, nudges: nudges))
                }),
                // As the release DMG shows them: Eave's own Google client, signed in with editing on.
                Surface(name: "settings-accounts-release", width: 605, height: 900, defaults: standard,
                        interact: { await RenderGallery.selectTab(3, titled: "Accounts", in: $0) }, content: {
                    AnyView(EaveSettingsView(model: idle, google: releaseGoogle, writes: releaseWrites, reminders: reminders,
                                               canvas: canvas, notch: notch, commandBar: commandBar, nudges: nudges))
                }),
                Surface(name: "settings-lists-release", width: 605, height: 760, defaults: standard,
                        interact: { await RenderGallery.selectTab(4, titled: "Lists", in: $0) }, content: {
                    AnyView(EaveSettingsView(model: idle, google: releaseGoogle, writes: releaseWrites, reminders: reminders,
                                               canvas: canvas, notch: notch, commandBar: commandBar, nudges: nudges))
                }),
            ] + notchPlatform + Self.setupSurfaces(SetupServices(model: idle, google: google, writes: writes,
                                                                reminders: reminders, canvas: canvas, notch: notch,
                                                                commandBar: commandBar, nudges: nudges))
                + RenderGallery.tourSurfaces { module in
                    // The real open panel with every module in the strip, so the tour's tab and button marks can be
                    // checked against the layout they point at.
                    let controller = RenderGallery.reading([
                        "notch.hidden": [String](), "notch.knownModules": NotchModule.allCases.map(\.rawValue),
                    ]) {
                        NotchController.preview(settings: NotchPreferences(), model: idle, google: google, writes: writes,
                                                reminders: reminders, canvas: canvas, module: module,
                                                attachment: .island, housing: GalleryFixtures.housing)
                    }
                    return AnyView(NotchContent(controller: controller, google: google, writes: writes,
                                                reminders: reminders, canvas: canvas, isCompact: false)
                        .environment(\.colorScheme, .dark))
                }
        }

        /// First-run setup (ADR 0027): every quick-start screen and card state, and every Customize More step, at the
        /// window's fixed size. Progress and the stage's beat are preview values, so nothing is saved or animates. The
        /// notch is on, with a few modules shown; `setup-notch-off` shows Your Notch as a fresh install first sees it, and
        /// `setup-notch-unnotched` as a Mac without a camera housing sees it.
        /// Google states come from preview ``SetupGoogleActions``, and Canvas is disconnected for Add More.
        private static func setupSurfaces(_ base: SetupServices) -> [Surface] {
            let on = RenderGallery.reading([
                "notch.enabled": true,
                "notch.hidden": [NotchModule.countdowns, .camera, .clipboard, .notes, .system, .agents].map(\.rawValue),
                "notch.knownModules": NotchModule.allCases.map(\.rawValue),
            ]) { NotchPreferences() }
            let fresh = SetupServices(model: base.model, google: base.google, writes: base.writes, reminders: base.reminders,
                                      canvas: CanvasConnection.previewDisconnected(), notch: on, commandBar: base.commandBar,
                                      nudges: base.nudges, googleActions: .preview(), hasNotchedDisplay: true)
            func progress(at step: SetupStep) -> SetupProgress {
                var progress = SetupProgress()
                let path = step.path == .quickStart ? SetupStep.quickStart : SetupStep.quickStart + SetupStep.customize
                for earlier in path.prefix(while: { $0 != step }) {
                    progress.go(to: earlier)
                    if earlier == .google { progress.skip() } else { progress.advance() }
                }
                progress.go(to: step)
                return progress
            }
            func surface(_ name: String, step: SetupStep, services: SetupServices = fresh, beat: Int = 0,
                         expanded: SetupExtra? = nil, draft: String = "") -> Surface {
                let progress = progress(at: step)
                return Surface(name: name, width: SetupCoordinator.size.width, height: SetupCoordinator.size.height,
                               defaults: RenderGallery.defaults([:]), content: {
                    AnyView(SetupView(setup: SetupCoordinator(preview: progress, beat: beat, expandedExtra: expanded,
                                                              canvasDraft: draft),
                                      services: services))
                })
            }
            let connected = fresh.with(googleActions: .preview(signIn: .connected(sources: [.tasks, .calendar], missing: []),
                                                               tasks: .connected, calendar: .connected))
            return [
                surface("setup-welcome", step: .welcome, beat: 2),
                surface("setup-notch-off", step: .notch, services: fresh.with(notch: base.notch)),
                surface("setup-notch", step: .notch),
                surface("setup-notch-unnotched", step: .notch, services: fresh.with(hasNotchedDisplay: false)),
                surface("setup-google", step: .google),
                surface("setup-google-waiting", step: .google, services: fresh.with(googleActions: .preview(
                    signIn: .waitingForBrowser, tasks: .waiting, calendar: .waiting))),
                surface("setup-google-finishing", step: .google, services: fresh.with(googleActions: .preview(
                    signIn: .finishing, tasks: .syncing, calendar: .syncing))),
                surface("setup-google-connected", step: .google, services: fresh.with(googleActions: .preview(
                    signIn: .connected(sources: [.tasks, .calendar], missing: []), tasks: .connected, calendar: .connected))),
                surface("setup-google-partial", step: .google, services: fresh.with(googleActions: .preview(
                    signIn: .connected(sources: [.tasks], missing: [.calendar]), tasks: .connected))),
                surface("setup-google-failed", step: .google, services: fresh.with(googleActions: .preview(
                    signIn: .failed(.declined)))),
                surface("setup-google-key", step: .google, services: fresh.with(googleActions: .preview(needsClientFile: true))),
                surface("setup-extras", step: .extras),
                surface("setup-extras-canvas", step: .extras, beat: 1, expanded: .canvas),
                surface("setup-extras-canvas-valid", step: .extras, beat: 2, expanded: .canvas,
                        draft: "https://school.example.edu/feeds/calendars/user_example.ics"),
                surface("setup-extras-canvas-invalid", step: .extras, expanded: .canvas, draft: "https://school.example.edu/calendar"),
                surface("setup-extras-canvas-connected", step: .extras, services: base.with(googleActions: .preview()),
                        expanded: .canvas),
                surface("setup-extras-reminders", step: .extras, expanded: .reminders),
                surface("setup-extras-notifications", step: .extras, expanded: .notifications),
                surface("setup-extras-weather", step: .extras, expanded: .weather),
                surface("setup-extras-music", step: .extras, expanded: .music),
                surface("setup-tour", step: .tour, beat: 1),
                surface("setup-tour-pin", step: .tour, beat: 3),
                surface("setup-tour-swipe", step: .tour, beat: 5),
                surface("setup-tour-command", step: .tour, beat: 7),
                surface("setup-tour-menu", step: .tour, beat: 9),
                surface("setup-tour-guided", step: .tour, services: fresh.with(startTour: .some({})), beat: 0),
                surface("setup-finish", step: .finish, services: connected),
            ] + SetupStep.customize.map { surface("setup-\($0.rawValue)", step: $0) }
        }
    }

    /// The controller a notch surface built for its current render, for its requested height.
    @MainActor
    private final class PreviewBox {
        var controller: NotchController?
    }

    /// Runs `make` while `overrides` sit in the volatile argument domain, for objects that read defaults once as they
    /// initialize (`NotchPreferences`, `NotchWeather`, `FocusTools`). The domain is in memory only and is restored before
    /// returning, so nothing is saved to the gallery's defaults and no other surface sees the values.
    private static func reading<T>(_ overrides: [String: Any], _ make: () -> T) -> T {
        guard !overrides.isEmpty else { return make() }
        let defaults = UserDefaults.standard
        let saved = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(saved.merging(overrides) { _, new in new }, forName: UserDefaults.argumentDomain)
        defer {
            defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
            defaults.setVolatileDomain(saved, forName: UserDefaults.argumentDomain)
        }
        return make()
    }

    /// `@AppStorage` values for a surface. They go in the process-wide registration domain, which is never persisted.
    /// Registration is global, so each surface re-registers its values just before it renders; nothing writes defaults.
    private static func defaults(_ values: [String: Any]) -> [String: Any] {
        let registered: [String: Any] = [
            "workspace.calendar.mode": "Week",
            "workspace.calendar.showStudy": true,
            "workspace.calendar.showDeadlines": true,
            ProductivityModel.focusGoalKey: 120,
        ]
        return registered.merging(values) { _, new in new }
    }

    // MARK: Rendering

    private static func render(_ surface: Surface, scheme: ColorScheme, tick: Date, to url: URL) async throws {
        UserDefaults.standard.register(defaults: surface.defaults)
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let root = surface.content()
            .environment(\.colorScheme, scheme)
            .environment(\.galleryOpaqueGlass, true)
            // Draw controls as in the frontmost window (see GalleryWindow).
            .environment(\.controlActiveState, .key)
            .frame(width: surface.width, height: surface.requestedHeight == nil ? surface.height : nil, alignment: .top)
            .frame(maxHeight: .infinity, alignment: .top)
        let host = NSHostingView(rootView: root)
        // A fitting-height surface reports its ideal height through the intrinsic content size.
        host.sizingOptions = surface.height == nil ? [.intrinsicContentSize] : []
        host.appearance = appearance
        // The backdrop is the host layer's color rather than a SwiftUI background: content under Liquid Glass is drawn
        // through a backdrop layer that an offscreen capture can't render.
        host.wantsLayer = true
        appearance?.performAsCurrentDrawingAppearance { host.layer?.backgroundColor = surface.backdrop.cgColor }
        let initialHeight = surface.height ?? 1600
        let window = GalleryWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: surface.width, height: initialHeight),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.backgroundColor = .windowBackgroundColor
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: surface.width, height: initialHeight)
        window.orderFrontRegardless()
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        try? await Task.sleep(for: surface.settle)
        if let interact = surface.interact {
            if !(await interact(host)) {
                FileHandle.standardError.write(Data("warning: \(surface.name) interaction didn’t complete\n".utf8))
            }
            try? await Task.sleep(for: surface.settle)
        }
        if surface.height == nil || surface.requestedHeight?() != nil {
            host.layoutSubtreeIfNeeded()
            let fitting = max(32, ceil(surface.requestedHeight?() ?? host.intrinsicContentSize.height))
            window.setFrame(NSRect(x: -20_000, y: -20_000, width: surface.width, height: fitting), display: false)
            host.frame = NSRect(x: 0, y: 0, width: surface.width, height: fitting)
            try? await Task.sleep(for: .milliseconds(500))
        }
        // Capture mid-second, after the running timer's digit transition has finished.
        let phase = Date.now.timeIntervalSince(tick).truncatingRemainder(dividingBy: 1)
        try? await Task.sleep(for: .seconds((1.6 - phase).truncatingRemainder(dividingBy: 1)))
        host.layoutSubtreeIfNeeded()
        host.display()
        // EAVE_GALLERY_SCALE=3 renders at a higher pixel density, for marketing shots (scripts/make-shots.sh).
        let scale = ProcessInfo.processInfo.environment["EAVE_GALLERY_SCALE"].flatMap(Double.init).map { CGFloat($0) } ?? 2
        guard let data = snapshot(host, scale: scale)?.representation(using: .png, properties: [:]) else {
            throw Failure.capture(surface.name)
        }
        try data.write(to: url, options: .atomic)
    }

    /// An offscreen window that reports itself key and main, so prominent buttons and selections draw in the accent
    /// color as they do in the frontmost window, rather than an inactive window's gray. The gallery never activates, so
    /// nothing takes keyboard focus from another app. Switches need a stand-in (``EaveSwitchToggleStyle``).
    private final class GalleryWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }

    /// A 2x bitmap of `view`, drawn through AppKit so Form, List, Toggle and Picker render as real controls.
    private static func snapshot(_ view: NSView, scale: CGFloat = 2) -> NSBitmapImageRep? {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale),
                                         pixelsHigh: Int(bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else {
            return view.bitmapImageRepForCachingDisplay(in: bounds).map { rep in
                view.cacheDisplay(in: bounds, to: rep)
                return rep
            }
        }
        rep.size = bounds.size
        view.cacheDisplay(in: bounds, to: rep)
        return rep
    }

    // MARK: Interaction

    /// Press the first accessibility element labelled `label`, the way VoiceOver would. In-process, so it needs no
    /// Accessibility permission.
    static func press(_ label: String, in root: NSView) async -> Bool {
        guard let element = find(in: root, where: { element in
            element.accessibilityLabel() == label || element.accessibilityTitle() == label
        }) else {
            return false
        }
        return element.accessibilityPerformPress()
    }

    /// Click the topmost focusable control whose size matches `size`. SwiftUI only builds its accessibility tree for
    /// a connected assistive client, so without one this falls back to the key-view proxies SwiftUI keeps for each
    /// focusable control and a synthetic click at the proxy's center.
    static func click(in root: NSView, size matches: (CGSize) -> Bool) async -> Bool {
        guard let window = root.window else { return false }
        let proxies = subviews(of: root).filter { String(describing: type(of: $0)) == "KeyViewProxy" }
            .map { ($0, $0.convert($0.bounds, to: nil)) }
            .filter { matches($0.1.size) }
        guard let (_, frame) = proxies.max(by: { $0.1.midY < $1.1.midY }) else { return false }
        let point = NSPoint(x: frame.midX, y: frame.midY)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                 clickCount: 1, pressure: 1) else { return false }
            window.sendEvent(event)
            try? await Task.sleep(for: .milliseconds(60))
        }
        return true
    }

    /// Select a TabView tab: the backing NSTabView when there is one, otherwise the tab's accessibility element.
    static func selectTab(_ index: Int, titled title: String, in root: NSView) async -> Bool {
        if let tabs = subviews(of: root).compactMap({ $0 as? NSTabView }).first, tabs.numberOfTabViewItems > index {
            tabs.selectTabViewItem(at: index)
            return true
        }
        if let segmented = subviews(of: root).compactMap({ $0 as? NSSegmentedControl }).first,
           segmented.segmentCount > index {
            segmented.selectedSegment = index
            if let action = segmented.action { NSApp.sendAction(action, to: segmented.target, from: segmented) }
            return true
        }
        return await press(title, in: root)
    }

    private static func subviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(subviews(of:))
    }

    private static func find(in root: Any, where matches: (NSAccessibilityProtocol) -> Bool) -> NSAccessibilityProtocol? {
        var queue: [(Any, Int)] = [(root, 0)]
        var visited = Set<ObjectIdentifier>()
        while !queue.isEmpty {
            let (candidate, depth) = queue.removeFirst()
            guard let element = candidate as? NSAccessibilityProtocol & NSObject,
                  visited.insert(ObjectIdentifier(element)).inserted else { continue }
            if matches(element) { return element }
            guard depth < 40 else { continue }
            queue += (element.accessibilityChildren() ?? []).map { ($0, depth + 1) }
        }
        return nil
    }
}

// MARK: Liquid Glass stand-ins

extension EnvironmentValues {
    /// Set only by the render gallery. An offscreen capture can't draw Liquid Glass, and a glass container or a
    /// full-bleed glass surface also breaks the rest of the capture, so those surfaces draw an opaque stand-in.
    @Entry var galleryOpaqueGlass = false
}

extension View {
    /// `glassEffect(glass, in: shape)`, or `fallback` filling `shape` under the render gallery.
    func galleryGlass<S: Shape>(_ glass: Glass, in shape: S, fallback: Color) -> some View {
        modifier(GalleryGlassModifier(glass: glass, shape: shape, fallback: fallback))
    }
}

private struct GalleryGlassModifier<S: Shape>: ViewModifier {
    let glass: Glass
    let shape: S
    let fallback: Color
    @Environment(\.galleryOpaqueGlass) private var opaque

    func body(content: Content) -> some View {
        if opaque {
            content.background { shape.fill(fallback) }
        } else {
            content.glassEffect(glass, in: shape)
        }
    }
}

/// `.toggleStyle(.eaveSwitch)`, or a drawn stand-in under the render gallery: an offscreen capture draws the system
/// switch's track without its fill, so an on switch looks gray. The stand-in matches the system switch's size for the
/// control size, and its accent fill, knob and shadow.
struct EaveSwitchToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        EaveSwitch(configuration: configuration)
    }
}

extension ToggleStyle where Self == EaveSwitchToggleStyle {
    static var eaveSwitch: EaveSwitchToggleStyle { EaveSwitchToggleStyle() }
}

private struct EaveSwitch: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.galleryOpaqueGlass) private var gallery
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.labelsVisibility) private var labelsVisibility
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if gallery {
            HStack {
                if labelsVisibility != .hidden { configuration.label; Spacer(minLength: 8) }
                track
            }
        } else {
            Toggle(configuration).toggleStyle(.switch)
        }
    }

    private var track: some View {
        let size = Self.size(controlSize)
        let inset: CGFloat = 2
        let knob = CGSize(width: (size.width * 0.6).rounded(), height: size.height - inset * 2)
        let on = configuration.isOn
        return Capsule()
            .fill(on ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.1)))
            .overlay(alignment: on ? .trailing : .leading) {
                Capsule().fill(.white)
                    .shadow(color: .black.opacity(0.22), radius: 1.5, y: 0.5)
                    .frame(width: knob.width, height: knob.height)
                    .padding(inset)
            }
            .frame(width: size.width, height: size.height)
            .opacity(isEnabled ? 1 : 0.5)
    }

    /// The system switch's size at a control size.
    private static func size(_ controlSize: ControlSize) -> CGSize {
        let control = NSSwitch()
        control.controlSize = switch controlSize {
        case .mini: .mini
        case .small: .small
        case .large: .large
        case .extraLarge: .extraLarge
        default: .regular
        }
        return control.fittingSize
    }
}

/// `GlassEffectContainer`, or its content alone under the render gallery.
struct GalleryGlassContainer<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: Content
    @Environment(\.galleryOpaqueGlass) private var opaque

    var body: some View {
        if opaque { content } else { GlassEffectContainer(spacing: spacing) { content } }
    }
}


/// The island's outline and camera housing for a gallery render. The app's AppKit surface masks the island shape; the
/// gallery clips to the same ``NotchIslandShape`` path over a lighter backdrop, then draws the housing over the top
/// center with a hairline edge, as the hardware would cover anything drawn there.
private struct GalleryIsland: ViewModifier {
    let radius: CGFloat

    func body(content: Content) -> some View {
        let housing = GalleryFixtures.housing
        content
            .clipShape(GalleryIslandShape(bottomRadius: radius, shoulder: NotchGeometry.islandShoulder))
            .overlay(alignment: .top) {
                let shape = UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10)
                shape.fill(.black)
                    .overlay { shape.strokeBorder(.white.opacity(0.28), lineWidth: 1) }
                    .overlay(alignment: .center) {
                        Circle().fill(Color(white: 0.14)).frame(width: 7, height: 7)
                    }
                    .frame(width: housing.width, height: housing.height)
                    .allowsHitTesting(false)
            }
    }
}

/// ``NotchIslandShape`` as a SwiftUI shape. Both use a y-down space.
private struct GalleryIslandShape: Shape {
    let bottomRadius: CGFloat
    let shoulder: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(NotchIslandShape.path(size: rect.size, bottomRadius: bottomRadius, shoulder: shoulder))
            .offsetBy(dx: rect.minX, dy: rect.minY)
    }
}

/// Keeps gallery renders deterministic: the brief always shows its template, never on-device model text.
private struct TemplateOnlyBriefWriter: BriefWriter {
    struct Unavailable: Error {}
    func write(_ facts: DailyBrief.Facts) async throws -> String { throw Unavailable() }
}

// MARK: Guided tour (ADR 0030)

extension RenderGallery {
    /// Tour steps' overlays over a synthetic 1512 × 982 desktop with a fixture housing, laid out by the same resolver
    /// and card measurement the live tour uses. Open-notch steps draw the real open panel from `openPanel` with every
    /// module in the strip. `tour-2-pin` and `tour-done` freeze their bursts.
    static func tourSurfaces(openPanel: @escaping @MainActor (NotchModule) -> AnyView) -> [Surface] {
        let modules = NotchModule.allCases.map(\.rawValue)
        let island = GuidedTourPlan.cards(surface: .island, shortcut: "⌃⌥Space", modules: modules)
        let off = GuidedTourPlan.cards(surface: .off, shortcut: "⌃⌥Space")
        let floating = GuidedTourPlan.cards(surface: .floating, shortcut: "⌃⌥Space", modules: modules)
        let noHover = GuidedTourPlan.cards(GuidedTourOptions(surface: .island, shortcut: "⌃⌥Space", modules: modules,
                                                             hover: false, click: false))
        func surface(_ name: String, cards: [GuidedTourCard], step: GuidedTourStep, desktop: GalleryTourDesktop.Notch,
                     showing: NotchModule = .focus, waiting: Bool? = nil, celebrate: Bool = false,
                     burst: Double? = nil) -> Surface {
            Surface(name: name, width: GalleryTourDesktop.size.width, height: GalleryTourDesktop.size.height,
                    settle: .milliseconds(900), defaults: RenderGallery.defaults([:]), content: {
                let index = cards.firstIndex { $0.step == step } ?? 0
                let card = cards[index]
                var scene = GalleryTourDesktop.scene(desktop)
                scene.modules = modules
                let waiting = waiting ?? (card.trigger != .manual)
                let draft = GuidedTourFrame(card: card, index: index, count: cards.count, cardRect: .zero,
                                            waiting: waiting)
                let point = celebrate ? GuidedTourResolver.celebrationPoint(for: cards[max(0, index - 1)].target,
                                                                            scene: GalleryTourDesktop.scene(.closed))
                                      : nil
                let frame = GuidedTourResolver.frame(card: card, index: index, count: cards.count, waiting: waiting,
                                                     scene: scene, cardSize: GuidedTourController.measure(draft),
                                                     celebration: celebrate ? 1 : 0, celebrationPoint: point)
                let stage = GuidedTourStage()
                stage.frame = frame
                stage.visible = true
                return AnyView(ZStack {
                    GalleryTourDesktop(notch: desktop, openPanel: desktop == .open ? openPanel(showing) : nil)
                    GuidedTourOverlayView(stage: stage, frozenBurst: burst)
                }
                .frame(width: GalleryTourDesktop.size.width, height: GalleryTourDesktop.size.height))
            })
        }
        return [
            surface("tour-1-notch", cards: island, step: .notch, desktop: .closed),
            surface("tour-1-notch-no-hover", cards: noHover, step: .notch, desktop: .closed),
            surface("tour-2-pin", cards: island, step: .pin, desktop: .open, celebrate: true, burst: 0.3),
            surface("tour-2-pin-closed", cards: island, step: .pin, desktop: .closed),
            surface("tour-2-pin-button-only", cards: noHover, step: .pin, desktop: .open),
            surface("tour-3-module-focus", cards: island, step: .module("Focus"), desktop: .open),
            surface("tour-3-module-tasks", cards: island, step: .module("Tasks"), desktop: .open, showing: .tasks),
            surface("tour-3-module-camera", cards: island, step: .module("Camera"), desktop: .open, showing: .music),
            surface("tour-3-module-agents", cards: island, step: .module("Agents"), desktop: .open, showing: .agents),
            surface("tour-4-pin-button", cards: island, step: .pinButton, desktop: .open, showing: .agents),
            surface("tour-4-settings-button", cards: island, step: .settingsButton, desktop: .open, showing: .agents),
            surface("tour-4-collapse", cards: island, step: .collapse, desktop: .open, showing: .agents),
            surface("tour-5-activities", cards: island, step: .activities, desktop: .ears),
            surface("tour-6-command-bar", cards: island, step: .commandBar, desktop: .closed),
            surface("tour-7-menu-bar", cards: island, step: .menuBar, desktop: .closed),
            surface("tour-8-settings", cards: island, step: .settings, desktop: .closed),
            surface("tour-done", cards: island, step: .done, desktop: .closed, burst: 0.38),
            surface("tour-off", cards: off, step: .notch, desktop: .none),
            surface("tour-floating", cards: floating, step: .notch, desktop: .floating),
            surface("tour-floating-activities", cards: floating, step: .activities, desktop: .floating),
        ]
    }
}

/// A synthetic desktop for tour renders: a wallpaper, a menu bar with made-up status items, a window, and the island
/// in one of its states.
struct GalleryTourDesktop: View {
    enum Notch { case closed, open, ears, floating, none }

    static let size = CGSize(width: 1512, height: 982)
    static var menuBarHeight: CGFloat { GalleryFixtures.housing.height }
    /// The Eave status item in the fake menu bar, in the desktop's top-left space.
    static let eaveItem = CGRect(x: 1196, y: 0, width: 30, height: 32)

    let notch: Notch
    /// The real open panel for `.open`, or nil for the drawn stand-in.
    var openPanel: AnyView? = nil
    @Environment(\.colorScheme) private var colorScheme

    static func geometry(_ notch: Notch) -> NotchGeometry? {
        switch notch {
        case .none: return nil
        case .floating:
            let screen = CGRect(origin: .zero, size: size)
            return NotchGeometry(screen: screen, visible: CGRect(x: 0, y: 0, width: size.width, height: size.height - 24),
                                 topInset: 0, left: nil, right: nil, allowUnnotched: true)
        case .ears:
            let item = NotchIslandLayout.Item(id: "gallery", priority: .live, width: .standard, hasTrailing: true)
            return GalleryFixtures.islandGeometry(ears: NotchIslandLayout.resolve([item]).ears)
        case .closed, .open:
            return GalleryFixtures.islandGeometry()
        }
    }

    @MainActor static func scene(_ notch: Notch) -> GuidedTourScene {
        let screen = CGRect(origin: .zero, size: size)
        return GuidedTourScene(screen: screen, menuBarHeight: notch == .floating ? 24 : menuBarHeight,
                               geometry: geometry(notch), open: notch == .open,
                               statusItem: GuidedTourSpace.screen(eaveItem, in: screen))
    }

    var body: some View {
        let dark = colorScheme == .dark
        let local = { (rect: CGRect) in GuidedTourSpace.local(rect, in: CGRect(origin: .zero, size: Self.size)) }
        ZStack(alignment: .topLeading) {
            wallpaper(dark: dark)
            window(dark: dark)
                .frame(width: 760, height: 470)
                .position(x: 470, y: 600)
            menuBar(dark: dark)
            if let geometry = Self.geometry(notch) {
                switch notch {
                case .open:
                    if let openPanel {
                        let frame = local(geometry.expanded)
                        openPanel
                            .frame(width: frame.width, height: frame.height)
                            .background(Color.black)
                            .clipShape(GalleryTourIslandShape(
                                bottomRadius: NotchGeometry.islandOpenRadius(preference: NotchCornerRadii.standard),
                                shoulder: NotchGeometry.islandShoulder))
                            .position(x: frame.midX, y: frame.midY)
                    } else {
                        openIsland(local(geometry.expanded), band: geometry.housingBand)
                    }
                case .floating:
                    let tab = local(geometry.compact)
                    Capsule().fill(Color(white: dark ? 0.12 : 0.1))
                        .overlay { Image(systemName: "timer").font(.system(size: 13, weight: .semibold)).foregroundStyle(.cyan) }
                        .frame(width: tab.width, height: tab.height)
                        .position(x: tab.midX, y: tab.midY)
                default:
                    closedIsland(local(geometry.compact), ears: notch == .ears)
                }
            }
            if notch != .floating, notch != .none { housing }
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    private func wallpaper(dark: Bool) -> some View {
        ZStack {
            LinearGradient(colors: dark ? [Color(red: 0.07, green: 0.09, blue: 0.2), Color(red: 0.2, green: 0.1, blue: 0.27)]
                                        : [Color(red: 0.62, green: 0.76, blue: 0.95), Color(red: 0.98, green: 0.8, blue: 0.72)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill((dark ? Color.purple : Color.white).opacity(dark ? 0.35 : 0.45))
                .frame(width: 700).blur(radius: 120).offset(x: 380, y: 260)
            Circle().fill((dark ? Color.teal : Color.orange).opacity(dark ? 0.25 : 0.3))
                .frame(width: 600).blur(radius: 120).offset(x: -420, y: -180)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    private func menuBar(dark: Bool) -> some View {
        let ink = dark ? Color.white : Color.black
        return HStack(spacing: 18) {
            Image(systemName: "apple.logo").font(.system(size: 14, weight: .medium))
            Text("Finder").fontWeight(.bold)
            ForEach(["File", "Edit", "View", "Go", "Window", "Help"], id: \.self) { Text($0) }
            Spacer()
        }
        .font(.system(size: 13))
        .foregroundStyle(ink.opacity(0.9))
        .padding(.leading, 18)
        .frame(width: Self.size.width, height: Self.menuBarHeight)
        .background(Color(white: dark ? 0 : 1).opacity(dark ? 0.25 : 0.3))
        .overlay(alignment: .topLeading) {
            // Status items, from the Eave item to the clock.
            let items = ["sparkles", "wifi", "battery.75percent", "magnifyingglass", "switch.2"]
            HStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, symbol in
                    Image(systemName: index == 0 ? "timer" : symbol)
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: Self.eaveItem.width, height: Self.menuBarHeight)
                        .padding(.trailing, 10)
                }
                Text("Tue Oct 13  10:30 AM").font(.system(size: 13)).padding(.leading, 6)
            }
            .foregroundStyle(ink.opacity(0.9))
            .offset(x: Self.eaveItem.minX)
        }
    }

    private func window(dark: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.85)).frame(width: 12) }
                Spacer()
            }
            RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.16)).frame(width: 220, height: 22)
            ForEach(0..<5, id: \.self) { row in
                HStack(spacing: 10) {
                    Circle().strokeBorder(Color.primary.opacity(0.3), lineWidth: 1.5).frame(width: 16)
                    RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.1))
                        .frame(width: CGFloat(260 + (row * 53) % 180), height: 12)
                }
            }
            Spacer()
        }
        .padding(18)
        .background(shape.fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(shape.strokeBorder(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.25), radius: 30, y: 14)
    }

    private func closedIsland(_ frame: CGRect, ears: Bool) -> some View {
        let radius = min(NotchGeometry.islandClosedRadius, max(2, frame.height / 2 - 2))
        return GalleryTourIslandShape(bottomRadius: radius, shoulder: NotchGeometry.islandShoulder)
            .fill(.black)
            .overlay {
                if ears {
                    HStack {
                        ZStack {
                            Circle().stroke(Color.cyan.opacity(0.25), lineWidth: 2.5)
                            Circle().trim(from: 0, to: 0.62).stroke(Color.cyan, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            Image(systemName: "brain.head.profile").font(.system(size: 9, weight: .bold)).foregroundStyle(.cyan)
                        }
                        .frame(width: 20, height: 20)
                        Spacer()
                        Text("24:12").font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundStyle(.cyan)
                    }
                    .padding(.horizontal, 16)
                }
            }
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
    }

    private func openIsland(_ frame: CGRect, band: CGFloat) -> some View {
        let symbols = ["timer", "checklist", "calendar", "music.note", "cloud.sun"]
        return GalleryTourIslandShape(bottomRadius: NotchGeometry.islandOpenRadius(preference: NotchCornerRadii.standard),
                                      shoulder: NotchGeometry.islandShoulder)
            .fill(.black)
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 14) {
                        ForEach(Array(symbols.enumerated()), id: \.offset) { index, symbol in
                            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(index == 0 ? Color.white : Color.white.opacity(0.45))
                        }
                    }
                    .frame(height: band)
                    HStack(spacing: 18) {
                        ZStack {
                            Circle().stroke(Color.cyan.opacity(0.25), lineWidth: 6)
                            Circle().trim(from: 0, to: 0.62).stroke(Color.cyan, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        .frame(width: 92, height: 92)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Focus").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                            Text("24:12").font(.system(size: 34, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.white)
                            Text("Problem set 4").font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
                        }
                    }
                }
                .padding(.horizontal, 30)
            }
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
    }

    private var housing: some View {
        let housing = GalleryFixtures.housing
        return UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10)
            .fill(.black)
            .overlay(alignment: .center) { Circle().fill(Color(white: 0.14)).frame(width: 7, height: 7) }
            .frame(width: housing.width, height: housing.height)
            .position(x: Self.size.width / 2, y: housing.height / 2)
    }
}

private struct GalleryTourIslandShape: Shape {
    let bottomRadius: CGFloat
    let shoulder: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(NotchIslandShape.path(size: rect.size, bottomRadius: bottomRadius, shoulder: shoulder))
            .offsetBy(dx: rect.minX, dy: rect.minY)
    }
}
