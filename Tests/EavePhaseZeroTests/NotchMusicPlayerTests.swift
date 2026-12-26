import CoreGraphics
import Foundation
import EaveDomain
import Testing

// Eave 2.6 · Notch Platform, media and system stream: the Music player's presentation math (timeline text and
// fill, marquee timing, artwork tilt) and the artist tint's contrast. Every value here is synthetic.

@Suite struct NotchMusicPlayerTests {
    @Test func elapsedTimeUsesMinutesAndAddsHoursPastAnHour() {
        #expect(PlaybackClock.elapsed(0) == "0:00")
        #expect(PlaybackClock.elapsed(81.9) == "1:21")
        #expect(PlaybackClock.elapsed(3_723) == "1:02:03")
    }

    @Test func unknownOrInvalidTimesShowDashes() {
        #expect(PlaybackClock.elapsed(nil) == "--:--")
        #expect(PlaybackClock.elapsed(-1) == "--:--")
        #expect(PlaybackClock.elapsed(.nan) == "--:--")
        #expect(PlaybackClock.remaining(nil, of: 200) == "--:--")
        #expect(PlaybackClock.remaining(10, of: nil) == "--:--")
        #expect(PlaybackClock.remaining(10, of: 0) == "--:--")
    }

    @Test func remainingAndElapsedAddUpToTheTrackLength() {
        // 214 s track at 81.6 s: 1:21 elapsed and 2:13 left make 3:34.
        #expect(PlaybackClock.elapsed(81.6) == "1:21")
        #expect(PlaybackClock.remaining(81.6, of: 214) == "-2:13")
        #expect(PlaybackClock.remaining(214, of: 214) == "-0:00")
        // A position read past the end never shows negative time left.
        #expect(PlaybackClock.remaining(230, of: 214) == "-0:00")
    }

    @Test func fractionIsClampedAndZeroWhenUnknown() {
        #expect(PlaybackClock.fraction(107, of: 214) == 0.5)
        #expect(PlaybackClock.fraction(300, of: 214) == 1)
        #expect(PlaybackClock.fraction(-5, of: 214) == 0)
        #expect(PlaybackClock.fraction(nil, of: 214) == 0)
        #expect(PlaybackClock.fraction(10, of: 0) == 0)
    }

    @Test func marqueeScrollsOnlyWhenTheTextOverflowsWithMotionOn() {
        #expect(MarqueeTiming.scrolls(textWidth: 400, lineWidth: 300, motion: true))
        #expect(!MarqueeTiming.scrolls(textWidth: 400, lineWidth: 300, motion: false))
        #expect(!MarqueeTiming.scrolls(textWidth: 300.4, lineWidth: 300, motion: true))
        // Before layout reports a width, nothing scrolls.
        #expect(!MarqueeTiming.scrolls(textWidth: 400, lineWidth: 0, motion: true))
    }

    @Test func marqueeLoopCoversTheTextAndGapAtThirtyPointsASecond() {
        let loop = MarqueeTiming.loop(textWidth: 280)
        #expect(loop.distance == 300)
        #expect(loop.duration == 10)
    }

    @Test func tiltFollowsThePointerWithinSixDegrees() {
        let size = CGSize(width: 120, height: 120)
        let center = ArtworkTilt.degrees(pointer: CGPoint(x: 60, y: 60), in: size)
        #expect(center.x == 0 && center.y == 0)
        let corner = ArtworkTilt.degrees(pointer: CGPoint(x: 120, y: 0), in: size)
        #expect(corner.x == -6 && corner.y == -6)
        // Outside the artwork (the hover region can overhang) the tilt stays at the limit.
        let outside = ArtworkTilt.degrees(pointer: CGPoint(x: -200, y: 500), in: size)
        #expect(outside.x == 6 && outside.y == 6)
        let empty = ArtworkTilt.degrees(pointer: CGPoint(x: 10, y: 10), in: .zero)
        #expect(empty.x == 0 && empty.y == 0)
    }

    @Test(arguments: [
        AccentRGB(red: 0.5, green: 0.1, blue: 0.4),   // deep plum
        AccentRGB(red: 0.05, green: 0.1, blue: 0.35), // navy
        AccentRGB(red: 0.9, green: 0.8, blue: 0.1),   // already bright
    ])
    func artistTintMeetsThreeToOneOnTheBlackPanel(average: AccentRGB) throws {
        let tint = try #require(ArtworkAccent.tint(from: average, background: .black))
        #expect(tint.contrast(with: .black) >= ArtworkAccent.minimumContrast)
        let increased = try #require(ArtworkAccent.tint(from: average, background: .black,
                                                        minimumContrast: ArtworkAccent.increasedContrast))
        #expect(increased.contrast(with: .black) >= ArtworkAccent.increasedContrast)
    }

    @Test func greyArtworkHasNoTintSoTheArtistFallsBackToSecondaryText() {
        #expect(ArtworkAccent.tint(from: AccentRGB(red: 0.4, green: 0.41, blue: 0.4), background: .black) == nil)
    }

    // MARK: Keyboard, second player and outputs

    @Test func arrowsSeekAndOptionArrowsSkipTracks() {
        #expect(NotchMusicKey.action(keyCode: 123, option: false, otherModifiers: false) == .seek(-10))
        #expect(NotchMusicKey.action(keyCode: 124, option: false, otherModifiers: false) == .seek(10))
        #expect(NotchMusicKey.action(keyCode: 123, option: true, otherModifiers: false) == .previous)
        #expect(NotchMusicKey.action(keyCode: 124, option: true, otherModifiers: false) == .next)
    }

    @Test func spacePlaysAndVerticalArrowsChangeVolume() {
        #expect(NotchMusicKey.action(keyCode: 49, option: false, otherModifiers: false) == .togglePlayback)
        #expect(NotchMusicKey.action(keyCode: 126, option: false, otherModifiers: false) == .volume(5))
        #expect(NotchMusicKey.action(keyCode: 125, option: false, otherModifiers: false) == .volume(-5))
    }

    @Test func otherKeysAndModifiersAreLeftToTheNotch() {
        // ⌘, ⌃ or ⇧ with any key, ⌥ with a key that has no option meaning, and unrelated keys.
        #expect(NotchMusicKey.action(keyCode: 124, option: false, otherModifiers: true) == nil)
        #expect(NotchMusicKey.action(keyCode: 49, option: true, otherModifiers: false) == nil)
        #expect(NotchMusicKey.action(keyCode: 126, option: true, otherModifiers: false) == nil)
        #expect(NotchMusicKey.action(keyCode: 53, option: false, otherModifiers: false) == nil)
        #expect(NotchMusicKey.action(keyCode: 0, option: false, otherModifiers: false) == nil)
    }

    @Test func seekingAndVolumeStayInRange() {
        #expect(NotchMusicKey.seekTarget(from: 81, by: 10, duration: 214) == 91)
        #expect(NotchMusicKey.seekTarget(from: 4, by: -10, duration: 214) == 0)
        #expect(NotchMusicKey.seekTarget(from: 210, by: 10, duration: 214) == 214)
        #expect(NotchMusicKey.seekTarget(from: .nan, by: 10, duration: 214) == 0)
        #expect(NotchMusicKey.volume(from: 98, by: 5) == 100)
        #expect(NotchMusicKey.volume(from: 3, by: -5) == 0)
        #expect(NotchMusicKey.volume(from: 50, by: 5) == 55)
    }

    @Test func theSecondPlayerIsTheOtherOnePreferringOneThatPlays() {
        let both: [(player: NotchPlayer, playing: Bool)] = [(.music, false), (.spotify, true)]
        #expect(NotchSecondPlayer.pick(primary: .music, candidates: both) == .spotify)
        #expect(NotchSecondPlayer.pick(primary: .spotify, candidates: both) == .music)
        #expect(NotchSecondPlayer.pick(primary: .music, candidates: [(.music, true)]) == nil)
        #expect(NotchSecondPlayer.pick(primary: .music, candidates: []) == nil)
    }

    @Test func outputSymbolsFollowTheDeviceNameThenItsTransport() {
        #expect(AudioOutputSymbol.symbol(name: "Example AirPods Pro", transport: .bluetooth) == "airpods.pro")
        #expect(AudioOutputSymbol.symbol(name: "Example AirPods Max", transport: .bluetooth) == "airpodsmax")
        #expect(AudioOutputSymbol.symbol(name: "Example AirPods", transport: .bluetooth) == "airpods")
        #expect(AudioOutputSymbol.symbol(name: "Example Beats Solo", transport: .bluetooth) == "beats.headphones")
        #expect(AudioOutputSymbol.symbol(name: "Living Room HomePod mini", transport: .airPlay) == "homepodmini.fill")
        #expect(AudioOutputSymbol.symbol(name: "Kitchen HomePod", transport: .airPlay) == "homepod.fill")
        #expect(AudioOutputSymbol.symbol(name: "External Headphones", transport: .builtIn) == "headphones")
        #expect(AudioOutputSymbol.symbol(name: "Example Speaker", transport: .bluetooth) == "hifispeaker.fill")
        #expect(AudioOutputSymbol.symbol(name: "Example TV", transport: .airPlay) == "airplay.audio")
        #expect(AudioOutputSymbol.symbol(name: "Example Monitor", transport: .hdmi) == "tv")
        #expect(AudioOutputSymbol.symbol(name: "Example Display", transport: .displayPort) == "display")
        #expect(AudioOutputSymbol.symbol(name: "Studio Display Speakers", transport: .usb) == "display")
        #expect(AudioOutputSymbol.symbol(name: "MacBook Pro Speakers", transport: .builtIn) == "laptopcomputer")
        #expect(AudioOutputSymbol.symbol(name: "Mac mini Speakers", transport: .builtIn) == "speaker.wave.2.fill")
        #expect(AudioOutputSymbol.symbol(name: "Example Aggregate", transport: .virtual) == "waveform")
    }
}
