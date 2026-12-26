import Foundation
import EaveDomain
import Testing

// Eave 2.6 · Notch Platform, privacy stream (ADR 0024). Synthetic links and keys only; none is a real credential.

@Suite struct NotchPrivacyStateTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func offUntilSomethingIsDetectedOrTurnedOn() {
        var state = NotchPrivacyState()
        state.update(detected: [], now: now)
        #expect(!state.isActive(now: now))
        state.update(detected: [.mirroring], now: now)
        #expect(state.reasons(now: now) == [.mirroring])
        state.update(detected: [], now: now)
        #expect(!state.isActive(now: now))
    }

    @Test func manualModeLastsAnHourThenTurnsItselfOff() {
        var state = NotchPrivacyState()
        state.turnOn(now: now)
        #expect(state.reasons(now: now) == [.manual])
        #expect(state.manualUntil == now.addingTimeInterval(NotchPrivacyState.manualDuration))
        let later = now.addingTimeInterval(NotchPrivacyState.manualDuration - 1)
        #expect(state.isActive(now: later))
        let after = now.addingTimeInterval(NotchPrivacyState.manualDuration)
        #expect(!state.isActive(now: after))
        state.update(detected: [], now: after)
        #expect(state.manualUntil == nil)
    }

    @Test func turningOnAgainRestartsTheHour() {
        var state = NotchPrivacyState()
        state.turnOn(now: now)
        let later = now.addingTimeInterval(1_800)
        state.turnOn(now: later)
        #expect(state.manualUntil == later.addingTimeInterval(NotchPrivacyState.manualDuration))
    }

    @Test func turningOffDismissesTheCurrentShareUntilItEnds() {
        var state = NotchPrivacyState()
        state.update(detected: [.screenSharing], now: now)
        state.turnOff()
        #expect(!state.isActive(now: now))
        // Still sharing: stays off.
        state.update(detected: [.screenSharing], now: now)
        #expect(!state.isActive(now: now))
        // A new signal still turns it on.
        state.update(detected: [.screenSharing, .mirroring], now: now)
        #expect(state.reasons(now: now) == [.mirroring])
        // The share ends, then a new one starts: on again.
        state.update(detected: [], now: now)
        state.update(detected: [.screenSharing], now: now)
        #expect(state.reasons(now: now) == [.screenSharing])
    }

    @Test func turningOffEndsTheManualHourToo() {
        var state = NotchPrivacyState()
        state.turnOn(now: now)
        state.update(detected: [.mirroring], now: now)
        #expect(state.reasons(now: now) == [.manual, .mirroring])
        state.turnOff()
        #expect(!state.isActive(now: now))
        #expect(state.manualUntil == nil)
    }

    @Test func turningOnClearsDismissals() {
        var state = NotchPrivacyState()
        state.update(detected: [.mirroring], now: now)
        state.turnOff()
        state.turnOn(now: now)
        #expect(state.reasons(now: now) == [.manual, .mirroring])
    }

    @Test func manualIsNeverADetectedSignal() {
        var state = NotchPrivacyState()
        state.update(detected: [.manual], now: now)
        #expect(!state.isActive(now: now))
    }
}

@Suite struct NotchPrivacySignalsTests {
    @Test func shareHelpersCountAsSharing() {
        #expect(NotchPrivacySignals.sharing(runningBundleIDs: ["com.apple.finder", "us.zoom.CptHost"]))
        #expect(NotchPrivacySignals.sharing(runningBundleIDs: [nil, "com.microsoft.teams2.sharing"]))
        // The meeting app itself, without its share helper, isn't sharing.
        #expect(!NotchPrivacySignals.sharing(runningBundleIDs: ["us.zoom.xos", "com.google.Chrome", nil]))
    }

    @Test func mirroringNeedsTwoDisplays() {
        #expect(NotchPrivacySignals.mirroring(onlineDisplays: 2, anyInMirrorSet: true))
        #expect(!NotchPrivacySignals.mirroring(onlineDisplays: 1, anyInMirrorSet: true))
        #expect(!NotchPrivacySignals.mirroring(onlineDisplays: 2, anyInMirrorSet: false))
    }

    @Test func automaticOffDetectsNothing() {
        #expect(NotchPrivacySignals.detected(automatic: false, mirroring: true, sharing: true).isEmpty)
        #expect(NotchPrivacySignals.detected(automatic: true, mirroring: true, sharing: false) == [.mirroring])
        #expect(NotchPrivacySignals.detected(automatic: true, mirroring: true, sharing: true) == [.mirroring, .screenSharing])
    }
}

@Suite struct NotchUnlockGraceTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func lockedUntilAuthenticated() {
        var grace = NotchUnlockGrace()
        #expect(!grace.isUnlocked(now: now))
        // A locked placeholder showing doesn't count as use.
        grace.beganShowing(now: now)
        #expect(grace.showing == 0)
        grace.didAuthenticate(at: now)
        #expect(grace.isUnlocked(now: now))
    }

    @Test func graceRunsFromTheLastTimeAModuleWasShown() {
        var grace = NotchUnlockGrace()
        grace.didAuthenticate(at: now)
        grace.beganShowing(now: now)
        // Unlocked for as long as it's on screen.
        let long = now.addingTimeInterval(3_600)
        #expect(grace.isUnlocked(now: long))
        #expect(grace.expiry(now: long) == nil)
        grace.endedShowing(now: long)
        #expect(grace.expiry(now: long) == long.addingTimeInterval(NotchUnlockGrace.standardGrace))
        #expect(grace.isUnlocked(now: long.addingTimeInterval(NotchUnlockGrace.standardGrace - 1)))
        #expect(!grace.isUnlocked(now: long.addingTimeInterval(NotchUnlockGrace.standardGrace)))
    }

    @Test func unusedUnlockExpiresAfterTheGrace() {
        var grace = NotchUnlockGrace()
        grace.didAuthenticate(at: now)
        #expect(grace.isUnlocked(now: now.addingTimeInterval(299)))
        #expect(!grace.isUnlocked(now: now.addingTimeInterval(300)))
        // A clock set back doesn't extend it.
        #expect(!grace.isUnlocked(now: now.addingTimeInterval(-10)))
    }

    @Test func lockingEndsEverything() {
        var grace = NotchUnlockGrace()
        grace.didAuthenticate(at: now)
        grace.beganShowing(now: now)
        grace.lock()
        #expect(!grace.isUnlocked(now: now))
        #expect(grace.showing == 0)
        grace.endedShowing(now: now)
        #expect(grace.showing == 0)
        #expect(!grace.isUnlocked(now: now))
    }
}

@Suite struct PrivateContentTests {
    @Test(arguments: [
        "https://example.com/reset-password?user=1",
        "https://accounts.example.com/oauth2/authorize?client_id=abc",
        "https://example.com/verify?email=a%40example.com",
        "https://meet.google.com/abc-defg-hij",
        "https://example.zoom.us/j/1234567890?pwd=abc",
        "https://example.com/invite/team",
        "https://example.com/login",
        "https://user:hunter2@example.com/",
        "https://example.com/files?token=abc",
        "https://bucket.example.com/file.pdf?X-Amz-Signature=abcdef",
        "https://example.com/redeem/code",
        "https://example.com/download?ticket=1",
        "https://example.com/page?v=Abcdefghij1234567890Klmn",
        "https://example.com/#access_token=abc",
        "https://example.com/unsubscribe?list=1",
    ])
    func privateLinksAreNeverKept(_ link: String) {
        #expect(PrivateContent.looksPrivate(link))
    }

    @Test(arguments: [
        "https://docs.google.com/document/d/1AbCdEfGhIjKlMnOpQrStUvWxYz0123456789abcd/edit",
        "https://github.com/example/repo/commit/0123456789abcdef0123456789abcdef01234567",
        "https://www.apple.com/macos/",
        "http://localhost:3000/dashboard",
        "https://en.wikipedia.org/wiki/Notch_(engineering)",
        "https://drive.google.com/file/d/1AbCdEfGhIjKlMnOpQrStUvWxYz012345/view?usp=sharing",
    ])
    func ordinaryLinksAreKept(_ link: String) {
        #expect(!PrivateContent.looksPrivate(link))
    }

    static let credentials: [String] = {
        let github: String = "ghp_" + String(repeating: "A1", count: 18)
        let token: String = "github_pat_" + String(repeating: "b2", count: 20)
        let slack: String = "xoxb-" + String(repeating: "1234", count: 6)
        let openAI: String = "sk-" + String(repeating: "x9", count: 16)
        let aws: String = "AKIA" + String(repeating: "Z", count: 16)
        let google: String = "AIza" + String(repeating: "q", count: 35)
        let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.c2lnbmF0dXJlLXNpZ25hdHVyZQ"
        let pem = "-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----"
        let padded: String = "  " + github + "\n"
        return [github, token, slack, openAI, aws, google, jwt, pem, padded]
    }()

    @Test(arguments: credentials)
    func credentialsAreNeverKept(_ text: String) {
        #expect(PrivateContent.looksPrivate(text))
    }

    @Test(arguments: [
        "Remember to log in to the course page later",
        "sk-",
        "AKIAshort",
        "Meeting notes: invite Sam, reset the board",
        "hello.world.again",
        "#FF8800",
        "",
        "Pick up the token from the front desk",
    ])
    func ordinaryTextIsKept(_ text: String) {
        #expect(!PrivateContent.looksPrivate(text))
    }
}
