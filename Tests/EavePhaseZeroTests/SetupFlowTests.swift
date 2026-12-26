import Foundation
import EaveDomain
import Testing

/// First-run setup (ADR 0027): step order, progress, persistence, the launch policy and the summary. Each test uses
/// its own throwaway defaults suite.
struct SetupFlowTests {
    private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
        let name = "eave.setup-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    // MARK: Steps

    @Test func quickStartRunsFromWelcomeToAllSet() {
        #expect(SetupStep.quickStart == [.welcome, .notch, .google, .extras, .tour, .finish])
        #expect(SetupStep.welcome.previous == nil)
        #expect(SetupStep.finish.next == nil)
        #expect(SetupStep.notch.next == .google)
        #expect(SetupStep.tour.next == .finish)
        #expect(SetupStep.google.number == 3)
        #expect(SetupStep.quickSettingsSteps == [.notch, .google, .extras])
        #expect(SetupStep.allCases.allSatisfy { $0.path == (SetupStep.quickStart.contains($0) ? .quickStart : .customize) })
        #expect(Set(SetupStep.allCases.map(\.title)).count == SetupStep.allCases.count)
        #expect(Set(SetupStep.quickStart + SetupStep.customize) == Set(SetupStep.allCases))
    }

    @Test func customizeMoreStartsAndEndsAtAllSet() {
        #expect(SetupStep.customize.first == .basics && SetupStep.customize.last == .privacy)
        #expect(SetupStep.basics.previous == .finish)
        #expect(SetupStep.privacy.next == .finish)
        #expect(SetupStep.notchOptions.next == .modules)
        #expect(SetupStep.focus.number == 5)
        #expect(SetupStep.customize.allSatisfy { $0.hasSettings })
        var progress = SetupProgress()
        progress.go(to: .finish)
        progress.go(to: .basics)
        #expect(progress.fraction == 0.1)
        progress.go(to: .privacy)
        #expect(progress.fraction == 1)
        #expect(progress.advance() == .finish)
        #expect(progress.completed.contains(.privacy))
    }

    @Test func extrasAndTourStopsAreDistinct() {
        #expect(SetupExtra.allCases == [.canvas, .reminders, .notifications, .weather, .music])
        #expect(Set(SetupExtra.allCases.map(\.title)).count == SetupExtra.allCases.count)
        #expect(SetupTourStop.allCases.count == 5)
        #expect(Set(SetupTourStop.allCases.map(\.symbol)).count == 5)
    }

    // MARK: Progress

    @Test func continueCompletesAndSkipMarksSkipped() {
        var progress = SetupProgress()
        #expect(progress.advance() == .notch)
        #expect(!progress.completed.contains(.welcome))
        #expect(progress.advance() == .google)
        #expect(progress.completed.contains(.notch))
        #expect(progress.skip() == .extras)
        #expect(progress.skipped == [.google])
        #expect(progress.state(of: .google) == .skipped)
        #expect(progress.state(of: .extras) == .current)
        #expect(progress.state(of: .tour) == .upcoming)
        // Going back and continuing turns a skip into a completion.
        #expect(progress.back() == .google)
        progress.advance()
        #expect(progress.completed.contains(.google))
        #expect(progress.skipped.isEmpty)
        // Skipping an already completed step keeps it completed.
        progress.back()
        progress.skip()
        #expect(progress.completed.contains(.google) && !progress.skipped.contains(.google))
        // The tour isn't a settings step, so moving past it marks nothing.
        progress.go(to: .tour)
        progress.skip()
        #expect(!progress.skipped.contains(.tour) && !progress.completed.contains(.tour))
    }

    @Test func endsAndBoundaries() {
        var progress = SetupProgress()
        #expect(progress.back() == nil)
        #expect(progress.fraction == 0)
        progress.go(to: .finish)
        #expect(progress.fraction == 1)
        #expect(progress.advance() == nil)
        #expect(progress.skip() == nil)
        #expect(progress.visited.contains(.finish))
        progress.finish()
        #expect(progress.finished)
        progress.restart()
        #expect(progress.current == .welcome && progress.finished)
    }

    @Test func skipSetupSkipsTheQuickStartNotCompleted() {
        var progress = SetupProgress()
        progress.advance()
        progress.advance()
        progress.skipRemaining()
        #expect(progress.finished)
        #expect(progress.completed == [.notch])
        #expect(progress.skipped == [.google, .extras])
    }

    @Test func progressRoundTripsAndDropsUnknownSteps() throws {
        var progress = SetupProgress()
        progress.advance()
        progress.skip()
        progress.automaticShows = 2
        let data = try JSONEncoder().encode(progress)
        #expect(try JSONDecoder().decode(SetupProgress.self, from: data) == progress)

        let future = Data("""
            {"current":"hologram","visited":["welcome","hologram"],"completed":["google","hologram"],"skipped":["google","extras"]}
            """.utf8)
        let decoded = try JSONDecoder().decode(SetupProgress.self, from: future)
        #expect(decoded.current == .welcome)
        #expect(decoded.completed == [.google])
        #expect(decoded.skipped == [.extras])
        #expect(decoded.automaticShows == 0 && !decoded.finished)
    }

    @Test func version1ProgressMigrates() throws {
        let v1 = Data("""
            {"current":"focus","visited":["welcome","basics","notch","modules","focus"],"completed":["basics","notch"],
             "skipped":["modules"],"automaticShows":2,"finished":false,"offerOpened":true}
            """.utf8)
        let migrated = try SetupProgress(migratingV1: v1)
        #expect(migrated.current == .extras)
        #expect(migrated.visited.contains(.extras))
        #expect(migrated.completed == [.basics, .notchOptions])
        #expect(migrated.skipped == [.modules])
        #expect(migrated.automaticShows == 2 && migrated.offerOpened && !migrated.finished)
        let cases: [(String, SetupStep)] = [("welcome", .welcome), ("notch", .notch), ("activities", .notch),
                                            ("accounts", .google), ("privacy", .extras), ("finish", .finish),
                                            ("hologram", .welcome)]
        for (raw, step) in cases {
            #expect(try SetupProgress(migratingV1: Data(#"{"current":"\#(raw)"}"#.utf8)).current == step)
        }
    }

    // MARK: Store

    @Test func storeSavesProgressAndCompletion() {
        withDefaults { defaults in
            let store = SetupStore(defaults: defaults)
            #expect(store.progress == nil && store.completedVersion == nil)
            var progress = SetupProgress()
            progress.go(to: .extras)
            store.save(progress)
            #expect(SetupStore(defaults: defaults).progress?.current == .extras)
            #expect(defaults.data(forKey: "setup.progress.v2") != nil)
            #expect(defaults.data(forKey: "setup.progress.v1") == nil)
            store.markCompleted(version: "2.6.0")
            #expect(defaults.string(forKey: "setup.completedVersion") == "2.6.0")
        }
    }

    @Test func installIsDecidedOnceFromPriorUse() {
        withDefaults { defaults in
            let store = SetupStore(defaults: defaults)
            #expect(store.resolveInstall(keys: ["AppleLanguages", "NSWindow Frame Today"], storeExists: false) == .fresh)
            // Later launches keep the first answer, even though preferences now exist.
            #expect(store.resolveInstall(keys: ["notch.knownModules"], storeExists: true) == .fresh)
        }
        withDefaults { defaults in
            #expect(SetupStore(defaults: defaults).resolveInstall(keys: ["notch.knownModules"], storeExists: false) == .existing)
        }
        withDefaults { defaults in
            #expect(SetupStore(defaults: defaults).resolveInstall(keys: [], storeExists: true) == .existing)
        }
        #expect(SetupLaunchPolicy.hasPriorUse(keys: ["workspace.appearance"], storeExists: false))
        #expect(SetupLaunchPolicy.hasPriorUse(keys: ["command-bar.shortcut"], storeExists: false))
        #expect(!SetupLaunchPolicy.hasPriorUse(keys: ["setup.install", "NSNavLastRootDirectory"], storeExists: false))
    }

    @Test func storeMigratesVersion1Once() {
        withDefaults { defaults in
            defaults.set(Data(#"{"current":"accounts","automaticShows":1,"finished":true}"#.utf8), forKey: "setup.progress.v1")
            let store = SetupStore(defaults: defaults)
            #expect(store.progress?.current == .google)
            #expect(store.progress?.finished == true && store.progress?.automaticShows == 1)
            #expect(defaults.data(forKey: "setup.progress.v2") != nil)
            // The v1 value stays for older versions, and v2 wins from now on.
            #expect(defaults.data(forKey: "setup.progress.v1") != nil)
            var progress = SetupProgress()
            progress.go(to: .tour)
            store.save(progress)
            #expect(store.progress?.current == .tour)
            // A finished v1 walkthrough never opens by itself again.
            defaults.removeObject(forKey: "setup.progress.v2")
            store.resolveInstall(keys: [], storeExists: false)
            #expect(store.launchAction() == .none)
        }
    }

    // MARK: Launch policy

    @Test func freshInstallsOpenSetupUntilFinishedOrClosedThreeTimes() {
        #expect(SetupLaunchPolicy.decide(install: .fresh, progress: nil, completedVersion: nil) == .show)
        var progress = SetupProgress()
        progress.go(to: .extras)
        progress.automaticShows = 2
        #expect(SetupLaunchPolicy.decide(install: .fresh, progress: progress, completedVersion: nil) == .show)
        progress.automaticShows = 3
        #expect(SetupLaunchPolicy.decide(install: .fresh, progress: progress, completedVersion: nil) == .offer)
        progress.finished = true
        #expect(SetupLaunchPolicy.decide(install: .fresh, progress: progress, completedVersion: nil) == .none)
        #expect(SetupLaunchPolicy.decide(install: .fresh, progress: nil, completedVersion: "2.6.0") == .none)
    }

    @Test func existingInstallsAreOfferedSetupButNeverInterrupted() {
        #expect(SetupLaunchPolicy.decide(install: .existing, progress: nil, completedVersion: nil) == .offer)
        #expect(SetupLaunchPolicy.decide(install: .existing, progress: SetupProgress(), completedVersion: nil) == .offer)
        #expect(SetupLaunchPolicy.decide(install: .existing, progress: nil, completedVersion: "2.6.0") == .none)
        // Opening the window from the offer ends it, so the New chip doesn't come back on later launches.
        var opened = SetupProgress()
        opened.offerOpened = true
        #expect(SetupLaunchPolicy.decide(install: .existing, progress: opened, completedVersion: nil) == .none)
        opened.automaticShows = 3
        #expect(SetupLaunchPolicy.decide(install: .fresh, progress: opened, completedVersion: nil) == .none)
        let decoded = try? JSONDecoder().decode(SetupProgress.self, from: JSONEncoder().encode(opened))
        #expect(decoded?.offerOpened == true)
        let older = try? JSONDecoder().decode(SetupProgress.self, from: Data(#"{"current":"google"}"#.utf8))
        #expect(older?.offerOpened == false && older?.current == .google)
    }

    @Test func storeCountsAutomaticShows() {
        withDefaults { defaults in
            let store = SetupStore(defaults: defaults)
            store.resolveInstall(keys: [], storeExists: false)
            for _ in 0..<3 {
                #expect(store.launchAction() == .show)
                store.recordAutomaticShow()
            }
            #expect(store.launchAction() == .offer)
            #expect(store.progress?.automaticShows == 3)
        }
        withDefaults { defaults in
            // No recorded install reads as existing, so an unknown state never interrupts.
            #expect(SetupStore(defaults: defaults).launchAction() == .offer)
        }
    }

    // MARK: Summary

    @Test func summaryDescribesTheQuickStart() {
        var facts = SetupFacts()
        facts.notchEnabled = true
        facts.googleTasks = true
        facts.googleCalendar = true
        facts.canvas = true
        facts.reminders = .denied
        facts.notifications = .allowed
        facts.musicShown = true
        facts.musicPlayer = "Spotify"
        var progress = SetupProgress()
        progress.go(to: .finish)
        let items = SetupSummary.items(facts, progress: progress)
        #expect(items.map(\.line) == SetupSummaryItem.Line.allCases)
        let item = { (line: SetupSummaryItem.Line) in items.first { $0.line == line } }
        #expect(item(.notch)?.value == "On · opens on hover" && item(.notch)?.step == .notch)
        #expect(item(.google)?.value == "Tasks and Calendar connected" && item(.google)?.tone == .on)
        #expect(item(.canvas)?.tone == .on && item(.canvas)?.step == .extras)
        #expect(item(.reminders)?.tone == .attention && item(.reminders)?.value == "Off in System Settings")
        #expect(item(.notifications)?.value == "Allowed")
        #expect(item(.weather)?.value == "Off" && item(.weather)?.tone == .off)
        #expect(item(.music)?.value == "On · Spotify")
        facts.googleCalendar = false
        #expect(SetupSummary.items(facts, progress: progress).first { $0.line == .google }?.value == "Tasks connected")
    }

    @Test func summaryMarksSkippedStepsThatStayedOff() {
        var progress = SetupProgress()
        progress.skipRemaining()
        var facts = SetupFacts()
        facts.weather = true
        let items = SetupSummary.items(facts, progress: progress)
        let notch = items.first { $0.line == .notch }
        #expect(notch?.tone == .skipped && notch?.value == "Skipped")
        // Something turned on in a skipped step still reads as on.
        let weather = items.first { $0.line == .weather }
        #expect(weather?.tone == .on && weather?.value == "On")
        #expect(items.first { $0.line == .google }?.value == "Skipped")
        #expect(SetupSummary.items(SetupFacts(), progress: SetupProgress()).allSatisfy { $0.tone == .off })
    }
}
