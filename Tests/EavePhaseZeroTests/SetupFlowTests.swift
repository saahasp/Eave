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

    @Test func stepsRunFromWelcomeToAllSet() {
        #expect(SetupStep.allCases.first == .welcome)
        #expect(SetupStep.allCases.last == .finish)
        #expect(SetupStep.allCases.count == 12)
        #expect(SetupStep.welcome.previous == nil)
        #expect(SetupStep.finish.next == nil)
        #expect(SetupStep.notch.next == .modules)
        #expect(SetupStep.notch.previous == .basics)
        #expect(SetupStep.basics.number == 2)
        #expect(SetupStep.settingsSteps.count == 10)
        #expect(!SetupStep.settingsSteps.contains(.welcome) && !SetupStep.settingsSteps.contains(.finish))
        #expect(Set(SetupStep.allCases.map(\.title)).count == 12)
    }

    // MARK: Progress

    @Test func continueCompletesAndSkipMarksSkipped() {
        var progress = SetupProgress()
        #expect(progress.advance() == .basics)
        #expect(!progress.completed.contains(.welcome))
        #expect(progress.advance() == .notch)
        #expect(progress.completed.contains(.basics))
        #expect(progress.skip() == .modules)
        #expect(progress.skipped == [.notch])
        #expect(progress.state(of: .notch) == .skipped)
        #expect(progress.state(of: .modules) == .current)
        #expect(progress.state(of: .focus) == .upcoming)
        // Going back and continuing turns a skip into a completion.
        #expect(progress.back() == .notch)
        progress.advance()
        #expect(progress.completed.contains(.notch))
        #expect(progress.skipped.isEmpty)
        // Skipping an already completed step keeps it completed.
        progress.back()
        progress.skip()
        #expect(progress.completed.contains(.notch) && !progress.skipped.contains(.notch))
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

    @Test func skipSetupSkipsEverythingNotCompleted() {
        var progress = SetupProgress()
        progress.advance()
        progress.advance()
        progress.skipRemaining()
        #expect(progress.finished)
        #expect(progress.completed == [.basics])
        #expect(progress.skipped == Set(SetupStep.settingsSteps).subtracting([.basics]))
    }

    @Test func progressRoundTripsAndDropsUnknownSteps() throws {
        var progress = SetupProgress()
        progress.advance()
        progress.skip()
        progress.automaticShows = 2
        let data = try JSONEncoder().encode(progress)
        #expect(try JSONDecoder().decode(SetupProgress.self, from: data) == progress)

        let future = Data("""
            {"current":"hologram","visited":["welcome","hologram"],"completed":["basics","hologram"],"skipped":["basics","notch"]}
            """.utf8)
        let decoded = try JSONDecoder().decode(SetupProgress.self, from: future)
        #expect(decoded.current == .welcome)
        #expect(decoded.completed == [.basics])
        #expect(decoded.skipped == [.notch])
        #expect(decoded.automaticShows == 0 && !decoded.finished)
    }

    // MARK: Store

    @Test func storeSavesProgressAndCompletion() {
        withDefaults { defaults in
            let store = SetupStore(defaults: defaults)
            #expect(store.progress == nil && store.completedVersion == nil)
            var progress = SetupProgress()
            progress.go(to: .accounts)
            store.save(progress)
            #expect(SetupStore(defaults: defaults).progress?.current == .accounts)
            #expect(defaults.data(forKey: "setup.progress.v1") != nil)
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

    // MARK: Launch policy

    @Test func freshInstallsOpenSetupUntilFinishedOrClosedThreeTimes() {
        #expect(SetupLaunchPolicy.decide(install: .fresh, progress: nil, completedVersion: nil) == .show)
        var progress = SetupProgress()
        progress.go(to: .focus)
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
        let older = try? JSONDecoder().decode(SetupProgress.self, from: Data(#"{"current":"focus"}"#.utf8))
        #expect(older?.offerOpened == false && older?.current == .focus)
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

    @Test func summaryDescribesEachSettingsStep() {
        var facts = SetupFacts()
        facts.notchEnabled = true
        facts.visibleModules = ["Focus", "Tasks", "Calendar", "Shelf", "Music"]
        facts.liveActivities = 1
        facts.notifications = .allowed
        facts.nudges = 3
        facts.googleTasks = true
        facts.canvas = true
        facts.reminders = .denied
        facts.commandShortcut = "⌥Space"
        var progress = SetupProgress()
        progress.go(to: .finish)
        let items = SetupSummary.items(facts, progress: progress)
        #expect(items.map(\.step) == SetupStep.settingsSteps)
        let value = { (step: SetupStep) in items.first { $0.step == step }?.value }
        #expect(value(.notch) == "On")
        #expect(value(.modules) == "Focus, Tasks, Calendar and 2 more")
        #expect(value(.activities) == "1 live activity · Peeks on")
        #expect(value(.notifications) == "Allowed · 3 nudges")
        #expect(value(.accounts) == "Google Tasks, Canvas")
        #expect(value(.basics) == "System appearance · Command bar ⌥Space")
        // A shown Music or Shelf module counts as on, even with the forecast and clipboard history off.
        let tone = { (step: SetupStep) in items.first { $0.step == step }?.tone }
        #expect(tone(.media) == .on && value(.media) == "Automatic player · Weather off")
        #expect(tone(.shelf) == .on)
        facts.visibleModules = ["Focus"]
        let hidden = SetupSummary.items(facts, progress: progress)
        #expect(hidden.first { $0.step == .media }?.tone == .off)
        #expect(hidden.first { $0.step == .shelf }?.tone == .off)
    }

    @Test func summaryMarksSkippedStepsThatStayedOff() {
        var progress = SetupProgress()
        progress.skipRemaining()
        var facts = SetupFacts()
        facts.weather = true
        let items = SetupSummary.items(facts, progress: progress)
        let notch = items.first { $0.step == .notch }
        #expect(notch?.tone == .skipped && notch?.value == "Skipped · Off")
        // Something turned on in a skipped step still reads as on, and still says it was skipped.
        let media = items.first { $0.step == .media }
        #expect(media?.tone == .on && media?.value == "Skipped · Automatic player · Weather on")
        #expect(items.first { $0.step == .accounts }?.value == "Skipped · Nothing connected")
        var denied = SetupFacts()
        denied.notifications = .denied
        #expect(SetupSummary.items(denied, progress: SetupProgress()).first { $0.step == .notifications }?.tone == .attention)
        denied.visibleModules = []
        #expect(SetupSummary.items(denied, progress: SetupProgress()).first { $0.step == .modules }?.value == "No modules shown")
    }
}
