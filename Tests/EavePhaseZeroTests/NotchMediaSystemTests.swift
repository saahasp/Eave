import Foundation
import EaveDomain
import Testing

// Eave 2.6 · Notch Platform, media and system stream: stats math, the sample ring, the artwork accent, formatting,
// player option parsing and the Camera module's pre-meeting footer. Every value here is synthetic.

@Suite struct NotchSystemStatsTests {
    @Test func cpuUsageSumsBusyTicksAcrossProcessors() {
        let before = [CPUTicks(user: 100, system: 50, idle: 850, nice: 0),
                      CPUTicks(user: 0, system: 0, idle: 1_000, nice: 0)]
        let after = [CPUTicks(user: 160, system: 70, idle: 910, nice: 10), // 90 busy of 150
                     CPUTicks(user: 10, system: 0, idle: 1_040, nice: 0)]   // 10 busy of 50
        #expect(CPUUsage.usage(from: before, to: after) == 0.5)
    }

    @Test func cpuUsageSurvivesCounterWraparound() {
        let before = [CPUTicks(user: UInt32.max - 9, system: 0, idle: UInt32.max - 29, nice: 0)]
        let after = [CPUTicks(user: 10, system: 0, idle: 30, nice: 0)] // 20 busy, 60 idle
        #expect(CPUUsage.usage(from: before, to: after) == 0.25)
    }

    @Test func cpuUsageNeedsComparableReadings() {
        let one = [CPUTicks(user: 1, system: 1, idle: 1, nice: 0)]
        #expect(CPUUsage.usage(from: [], to: one) == nil)
        #expect(CPUUsage.usage(from: one, to: one) == nil)
        #expect(CPUUsage.usage(from: one, to: one + one) == nil)
    }

    @Test func networkRateDividesByTheInterval() throws {
        let before = ["en0": InterfaceBytes(received: 1_000, sent: 500)]
        let after = ["en0": InterfaceBytes(received: 3_001_000, sent: 100_500)]
        let rate = try #require(NetworkRate.rate(from: before, to: after, interval: 2))
        #expect(rate == NetworkRate(down: 1_500_000, up: 50_000))
    }

    @Test func networkRateSumsInterfacesPresentInBothReadings() throws {
        let before = ["en0": InterfaceBytes(received: 0, sent: 0), "en1": InterfaceBytes(received: 0, sent: 0)]
        let after = ["en0": InterfaceBytes(received: 100, sent: 10), "en1": InterfaceBytes(received: 300, sent: 30),
                     "utun4": InterfaceBytes(received: 9_999, sent: 9_999)]
        let rate = try #require(NetworkRate.rate(from: before, to: after, interval: 1))
        #expect(rate == NetworkRate(down: 400, up: 40))
    }

    @Test func networkRateHandlesThirtyTwoBitWraparound() throws {
        let before = ["en0": InterfaceBytes(received: UInt32.max - 999, sent: 10)]
        let after = ["en0": InterfaceBytes(received: 1_000, sent: 20)]
        let rate = try #require(NetworkRate.rate(from: before, to: after, interval: 1))
        #expect(rate.down == 2_000)
        #expect(rate.up == 10)
    }

    @Test func aCounterResetCountsAsNothingRatherThanAHugeSpike() throws {
        #expect(NetworkRate.delta(from: 5_000_000, to: 1_000) == nil)
        #expect(NetworkRate.delta(from: 10, to: 30) == 20)
        let rate = try #require(NetworkRate.rate(from: ["en0": .init(received: 5_000_000, sent: 0)],
                                                 to: ["en0": .init(received: 1_000, sent: 0)], interval: 2))
        #expect(rate == .zero)
    }

    @Test func networkRateNeedsAPositiveIntervalAndSharedInterfaces() {
        let reading = ["en0": InterfaceBytes(received: 1, sent: 1)]
        #expect(NetworkRate.rate(from: reading, to: reading, interval: 0) == nil)
        #expect(NetworkRate.rate(from: [:], to: reading, interval: 2) == nil)
        #expect(NetworkRate.rate(from: ["en1": .init(received: 0, sent: 0)], to: reading, interval: 2) == nil)
    }

    @Test func memoryPressureReadsTheSysctlLevels() {
        #expect(MemoryPressure(sysctlLevel: 1) == .normal)
        #expect(MemoryPressure(sysctlLevel: 2) == .warning)
        #expect(MemoryPressure(sysctlLevel: 4) == .critical)
        #expect(MemoryPressure(sysctlLevel: 0) == nil)
    }

    @Test func batteryReadingUsesTheRelevantEstimate() throws {
        let discharging = try #require(BatteryReading(current: 41, maximum: 50, charging: false, onBattery: true,
                                                      timeToEmpty: 245, timeToFull: -1, health: "Good", condition: ""))
        #expect(discharging.percent == 82)
        #expect(discharging.minutesRemaining == 245)
        #expect(discharging.health == "Good")
        #expect(discharging.condition == nil)
        #expect(SystemFormat.battery(discharging) == "On battery, 4 h 5 min left")
        #expect(SystemFormat.batteryTime(discharging) == "4 h 5 min left")

        let estimating = try #require(BatteryReading(current: 50, maximum: 100, charging: true, onBattery: false,
                                                     timeToEmpty: 300, timeToFull: -1, health: nil, condition: nil))
        #expect(estimating.minutesRemaining == nil)
        #expect(SystemFormat.battery(estimating) == "Charging")
        #expect(SystemFormat.batteryTime(estimating) == "Charging")

        let charging = try #require(BatteryReading(current: 50, maximum: 100, charging: true, onBattery: false,
                                                   timeToEmpty: nil, timeToFull: 70, health: nil, condition: nil))
        #expect(SystemFormat.battery(charging) == "Charging, 1 h 10 min to full")
        #expect(SystemFormat.batteryTime(charging) == "1 h 10 min to full")

        let full = try #require(BatteryReading(current: 100, maximum: 100, charging: false, onBattery: false,
                                               timeToEmpty: nil, timeToFull: 0, health: nil, condition: nil))
        #expect(SystemFormat.battery(full) == "Charged")
        #expect(SystemFormat.batteryTime(full) == "Charged")

        let unplugged = try #require(BatteryReading(current: 60, maximum: 100, charging: false, onBattery: true,
                                                    timeToEmpty: -1, timeToFull: nil, health: nil, condition: nil))
        #expect(SystemFormat.batteryTime(unplugged) == "Calculating…")
        let held = try #require(BatteryReading(current: 80, maximum: 100, charging: false, onBattery: false,
                                               timeToEmpty: nil, timeToFull: nil, health: nil, condition: nil))
        #expect(SystemFormat.batteryTime(held) == "Not charging")
        #expect(BatteryReading(current: 10, maximum: 0, charging: false, onBattery: true, timeToEmpty: nil,
                               timeToFull: nil, health: nil, condition: nil) == nil)
    }
}

@Suite struct NotchSampleRingTests {
    @Test func keepsValuesInOrderUntilFull() {
        var ring = SampleRing<Int>(capacity: 3)
        #expect(ring.isEmpty)
        #expect(ring.last == nil)
        ring.append(1)
        ring.append(2)
        #expect(ring.values == [1, 2])
        #expect(ring.last == 2)
    }

    @Test func dropsTheOldestOnceFull() {
        var ring = SampleRing<Int>(capacity: 3)
        for value in 1...7 { ring.append(value) }
        #expect(ring.values == [5, 6, 7])
        #expect(ring.count == 3)
        #expect(ring.last == 7)
    }

    @Test func holdsSixtySamplesByDefault() {
        var ring = SampleRing<Double>()
        for value in 0..<125 { ring.append(Double(value)) }
        #expect(ring.capacity == 60)
        #expect(ring.values.first == 65)
        #expect(ring.values.last == 124)
    }

    @Test func removeAllStartsOver() {
        var ring = SampleRing<Int>(capacity: 2)
        for value in 1...5 { ring.append(value) }
        ring.removeAll()
        ring.append(9)
        #expect(ring.values == [9])
    }
}

@Suite struct NotchSystemFormatTests {
    @Test func percentages() {
        #expect(SystemFormat.percent(0.234) == "23%")
        #expect(SystemFormat.percent(1.4) == "100%")
        #expect(SystemFormat.percent(-1) == "0%")
    }

    @Test func rates() {
        #expect(SystemFormat.rate(0) == "0 KB/s")
        #expect(SystemFormat.rate(850_000) == "850 KB/s")
        #expect(SystemFormat.rate(1_234_000) == "1.2 MB/s")
        #expect(SystemFormat.rate(12_400_000) == "12 MB/s")
        #expect(SystemFormat.rate(999_960) == "1 MB/s")
        #expect(SystemFormat.rate(1_100_000_000) == "1.1 GB/s")
        #expect(SystemFormat.compactRate(850_000) == "850K")
        #expect(SystemFormat.compactRate(1_234_000) == "1.2M")
    }

    @Test func sizes() {
        #expect(SystemFormat.bytes(512_000_000) == "512 MB")
        #expect(SystemFormat.bytes(245_300_000_000) == "245 GB")
        #expect(SystemFormat.bytes(1_200_000_000_000) == "1.2 TB")
        #expect(SystemFormat.used(9_800_000_000, of: 16_000_000_000) == "9.8 of 16 GB")
        #expect(SystemFormat.used(850_000_000, of: 16_000_000_000) == "850 MB of 16 GB")
    }

    @Test func durationsAndThermalStates() {
        #expect(SystemFormat.duration(minutes: 45) == "45 min")
        #expect(SystemFormat.duration(minutes: 120) == "2 h")
        #expect(SystemFormat.duration(minutes: 125) == "2 h 5 min")
        #expect(SystemFormat.thermal(0) == "Normal")
        #expect(SystemFormat.thermal(2) == "Serious")
        #expect(SystemFormat.thermal(9) == "Unknown")
    }
}

@Suite struct NotchArtworkAccentTests {
    static let notch = AccentRGB(red: 0, green: 0, blue: 0)
    static let lightGlass = AccentRGB(red: 0.96, green: 0.96, blue: 0.96)

    @Test func contrastMatchesWCAG() {
        #expect(abs(AccentRGB.white.contrast(with: .black) - 21) < 0.001)
        #expect(AccentRGB.white.contrast(with: .white) == 1)
    }

    @Test func aBrightAccentIsKeptAsIs() throws {
        let orange = AccentRGB(red: 1, green: 0.6, blue: 0.1)
        let tint = try #require(ArtworkAccent.tint(from: orange, background: Self.notch))
        #expect(tint == orange)
    }

    @Test func aDarkAccentIsLightenedJustEnoughOnTheNotch() throws {
        let navy = AccentRGB(red: 0.05, green: 0.08, blue: 0.3)
        let tint = try #require(ArtworkAccent.tint(from: navy, background: Self.notch))
        let contrast = tint.contrast(with: Self.notch)
        #expect(contrast >= ArtworkAccent.minimumContrast)
        #expect(contrast < ArtworkAccent.minimumContrast + 0.05)
        // Still bluer than it is red: the hue survives.
        #expect(tint.blue > tint.red)
    }

    @Test func aPaleAccentIsDarkenedOnLightGlass() throws {
        let butter = AccentRGB(red: 1, green: 0.95, blue: 0.6)
        let tint = try #require(ArtworkAccent.tint(from: butter, background: Self.lightGlass))
        #expect(tint.contrast(with: Self.lightGlass) >= ArtworkAccent.minimumContrast)
        #expect(tint.luminance < butter.luminance)
    }

    @Test func increaseContrastRaisesTheTarget() throws {
        let purple = AccentRGB(red: 0.35, green: 0.1, blue: 0.55)
        let tint = try #require(ArtworkAccent.tint(from: purple, background: Self.notch,
                                                  minimumContrast: ArtworkAccent.increasedContrast))
        #expect(tint.contrast(with: Self.notch) >= ArtworkAccent.increasedContrast)
    }

    @Test func greyArtworkFallsBackToTheDefaultAccent() {
        #expect(ArtworkAccent.tint(from: AccentRGB(red: 0.4, green: 0.41, blue: 0.4), background: Self.notch) == nil)
    }

    @Test func glyphsOnATintPickTheReadableEnd() {
        #expect(ArtworkAccent.foreground(on: AccentRGB(red: 1, green: 0.85, blue: 0.3)) == .black)
        #expect(ArtworkAccent.foreground(on: AccentRGB(red: 0.2, green: 0.1, blue: 0.5)) == .white)
    }

    @Test func componentsAreClamped() {
        let color = AccentRGB(red: 2, green: -1, blue: .nan)
        #expect(color == AccentRGB(red: 1, green: 0, blue: 0))
    }
}

@Suite struct NotchPlayerOptionsTests {
    @Test func fourCharacterCodesRoundTrip() {
        let code = AppleEventCode.code("kRp1")
        #expect(code == 0x6B52_7031)
        #expect(AppleEventCode.text(code) == "kRp1")
        #expect(AppleEventCode.text(0x0000_0001) == nil)
    }

    @Test func musicRepeatCodesParse() {
        #expect(PlayerRepeat(musicCode: "kRpO") == .off)
        #expect(PlayerRepeat(musicCode: "kAll") == .all)
        #expect(PlayerRepeat(musicCode: "kRp1") == .one)
        #expect(PlayerRepeat(musicCode: "kShS") == nil)
        for mode in PlayerRepeat.allCases { #expect(PlayerRepeat(musicCode: mode.musicCode) == mode) }
    }

    @Test func musicOptionsOfferEveryControl() {
        let options = PlayerOptions.music(shuffle: true, repeatCode: "kRp1", favorited: false, volume: 140)
        #expect(options.shuffle == true)
        #expect(options.repeatMode == .one)
        #expect(options.favorited == false)
        #expect(options.volume == 100)
        #expect(options.supportsRepeatOne)
    }

    @Test func unansweredMusicFieldsHideTheirControls() {
        let options = PlayerOptions.music(shuffle: nil, repeatCode: "????", favorited: nil, volume: nil)
        #expect(options == PlayerOptions(supportsRepeatOne: true))
    }

    @Test func spotifyHasNoFavoriteOrRepeatOne() {
        let options = PlayerOptions.spotify(shuffling: false, repeating: true, volume: 35)
        #expect(options.favorited == nil)
        #expect(options.repeatMode == .all)
        #expect(options.volume == 35)
        #expect(!options.supportsRepeatOne)
    }

    @Test func repeatCyclesByPlayer() {
        #expect(PlayerRepeat.off.next(supportsOne: true) == .all)
        #expect(PlayerRepeat.all.next(supportsOne: true) == .one)
        #expect(PlayerRepeat.one.next(supportsOne: true) == .off)
        #expect(PlayerRepeat.all.next(supportsOne: false) == .off)
    }
}

@Suite struct NotchMeetingSoonTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    func event(_ id: String, start minutes: Double, length: Double = 30, link: String? = "https://meet.example.com/abc",
               allDay: Bool = false) -> GoogleSnapshot.Event {
        let start = Self.now.addingTimeInterval(minutes * 60)
        let timing: GoogleSnapshot.Event.Timing = allDay
            ? .allDay(start: GoogleDay("2027-01-15")!, exclusiveEnd: GoogleDay("2027-01-16")!)
            : .timed(start: start, end: start.addingTimeInterval(length * 60), timeZone: nil)
        return GoogleSnapshot.Event(id: id, title: "Synthetic \(id)", timing: timing, recurringID: nil, meetingLink: link)
    }

    func calendars(_ events: [GoogleSnapshot.Event]) -> [GoogleSnapshot.CalendarList] {
        [GoogleSnapshot.CalendarList(id: "test", title: "Test", accessRole: "owner", timeZone: nil, cursor: "",
                                     events: events, primary: true)]
    }

    @Test func picksTheSoonestLinkedMeetingWithinFifteenMinutes() throws {
        let meeting = try #require(MeetingSoon.next(in: calendars([
            event("later", start: 14), event("soon", start: 6), event("nolink", start: 2, link: nil),
            event("far", start: 16),
        ]), now: Self.now))
        #expect(meeting.id == "soon")
        #expect(meeting.minutes(from: Self.now) == 6)
        #expect(meeting.headline(at: Self.now) == "Next meeting in 6 min")
    }

    @Test func nothingBeyondTheLookAheadOrWithoutAnHTTPSLink() {
        #expect(MeetingSoon.next(in: calendars([event("far", start: 15.5)]), now: Self.now) == nil)
        #expect(MeetingSoon.next(in: calendars([event("http", start: 5, link: "http://meet.example.com/x")]),
                                 now: Self.now) == nil)
        #expect(MeetingSoon.next(in: calendars([event("creds", start: 5, link: "https://a:b@meet.example.com/x")]),
                                 now: Self.now) == nil)
        #expect(MeetingSoon.next(in: calendars([event("allday", start: 0, allDay: true)]), now: Self.now) == nil)
    }

    @Test func aMeetingThatJustStartedStillOffersJoin() throws {
        let started = try #require(MeetingSoon.next(in: calendars([event("now", start: -3)]), now: Self.now))
        #expect(started.headline(at: Self.now) == "Meeting started 3 min ago")
        #expect(MeetingSoon.next(in: calendars([event("old", start: -6)]), now: Self.now) == nil)
        #expect(MeetingSoon.next(in: calendars([event("short", start: -3, length: 2)]), now: Self.now) == nil)
    }

    @Test func minutesRoundUpUntilTheStart() {
        let meeting = MeetingSoon.Meeting(id: "x", title: "x", start: Self.now.addingTimeInterval(30),
                                          link: URL(string: "https://meet.example.com")!)
        #expect(meeting.minutes(from: Self.now) == 1)
        #expect(meeting.headline(at: Self.now.addingTimeInterval(30)) == "Next meeting now")
    }
}
