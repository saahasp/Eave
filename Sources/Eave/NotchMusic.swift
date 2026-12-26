// Owner: media and system stream (Eave 2.6 · Notch Platform). The playback service for the Music module, the Now
// Playing row and the now-playing activity; the views are in NotchMusicModule.swift.

import AppKit
import CoreAudio
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreServices
import ImageIO
import EaveDomain
import EavePlatform
import Observation
import SwiftUI

private extension NotchPlayer {
    var bundleID: String { self == .music ? "com.apple.Music" : "com.spotify.client" }
    var eventClass: String { self == .music ? "hook" : "spfy" }
    var trackIDProperty: String { self == .music ? "pDID" : "ID  " }
    /// The distributed notification each player posts when playback or the track changes.
    static let changeNotifications = ["com.apple.Music.playerInfo", "com.spotify.client.PlaybackStateChanged"]
}

/// Talks to Music and Spotify with AppleEvents. It has two clients, and it reads the players only while one is active:
///
/// - **The module** (`show(preferred:nowPlayingOnly:)` and `stop()`, driven by `NotchController`): the Music module, or
///   the Now Playing row under another module. It polls every 4 s while playing and every 12 s otherwise.
/// - **The now-playing activity** (`setAmbient(_:preferred:)`, driven by `SystemStats`): reads once when a player
///   posts its change notification or launches, polls every 4 s only while something plays (that's when the activity
///   shows), and stops polling once playback stops. It never prompts for Automation access.
@Observable @MainActor
final class NotchMusic {
    struct Track: Sendable {
        enum Playback: String, Sendable {
            case playing = "Playing"
            case paused = "Paused"
            case stopped = "Stopped"
            case scanning = "Seeking"
            case unknown = "Playback state unavailable"
        }

        struct Identity: Hashable, Sendable {
            let pid: pid_t
            let providerID: String?
            let title: String
            let artist: String
        }

        let identity: Identity
        let duration: Double?
        let position: Double?
        let sampledAt: Date
        let playback: Playback
        let player: NotchPlayer
        let artworkURL: URL?
        var options: PlayerOptions = .none

        var title: String { identity.title }
        var artist: String { identity.artist }
        var pid: pid_t { identity.pid }
        var playing: Bool { playback == .playing }
        /// Identifies the artwork across reads, including the lighter now-playing reads that skip the provider ID.
        var artworkKey: String { artworkURL?.absoluteString ?? "\(player.rawValue)|\(artist)|\(title)" }

        // Both players expose a writable position for timed playback.
        var canSeek: Bool {
            (playback == .playing || playback == .paused) && duration != nil && position != nil
        }

        func position(at date: Date) -> Double? {
            guard let position else { return nil }
            let elapsed = playing ? max(0, date.timeIntervalSince(sampledAt)) : 0
            return min(position + elapsed, duration ?? .infinity)
        }
    }

    enum Status: Sendable {
        case checking, closed, permissionRequired, noTrack(NotchPlayer), unavailable, ready(Track)

        var track: Track? {
            if case let .ready(track) = self { return track }
            return nil
        }
    }

    enum Command: Sendable {
        case play, pause, previous, next, seek(Double), volume(Int)
        case shuffle(Bool), repeatMode(PlayerRepeat), favorite(Bool)
    }

    /// What the closed tab's now-playing activity shows. Assigned only when it changes, so the tab doesn't rebuild on
    /// every poll. A paused track stays for ``NowPlayingLinger/paused`` with `playing` false.
    struct NowPlaying: Equatable, Sendable {
        let title: String
        let artist: String
        let player: NotchPlayer
        /// When this track started playing, for the activity's stable `updated` date.
        let since: Date
        var playing = true

        func isSameTrack(as track: Track) -> Bool {
            title == track.title && artist == track.artist && player == track.player
        }
    }

    /// The player the module doesn't follow, while it has a track: the second player row (Music module only).
    struct OtherPlayer: Equatable, Sendable {
        let player: NotchPlayer
        let pid: pid_t
        let title: String
        let artist: String
        var playing: Bool
    }

    var preferred: NotchPlayer?
    private(set) var status = Status.checking
    private(set) var artwork: NSImage?
    /// A 32-pixel copy of the artwork for the closed tab.
    private(set) var thumbnail: CGImage?
    /// The artwork's average color, before any contrast adjustment. Nil until computed or without artwork.
    private(set) var accent: AccentRGB?
    /// A small, heavily blurred copy of the artwork for the Music module's glow. Made off the main actor with the
    /// rest of the processed artwork and cached with it.
    private(set) var glow: NSImage?
    /// +1 after a next-track command, -1 after previous, so the artwork flips the way the user skipped.
    private(set) var skipDirection = 1
    private(set) var nowPlaying: NowPlaying?
    /// The other running player with a track, read only while the Music module shows.
    private(set) var other: OtherPlayer?
    /// The player the person switched to from the second player row. It wins over the Settings preference until the
    /// notch stops watching the players.
    private(set) var focused: NotchPlayer?
    private(set) var message: String?
    private(set) var connected = false
    private(set) var commandRunning = false
    private var rejectedSeek: Track.Identity?
    /// The output device picker, live only while the Music module is visible.
    let outputs = AudioOutputs()

    var track: Track? { status.track }

    private var observer: Task<Void, Never>?
    private var linger: Task<Void, Never>?
    private var artworkJob: Task<Void, Never>?
    private var artworkKey: String?
    private var artworkCache = ArtworkCache()
    @ObservationIgnored private var icons: [NotchPlayer: NSImage?] = [:]
    /// The module client: nil when no module or Now Playing row is showing, otherwise whether it's only the row.
    private var moduleWatch: Bool?
    private var ambient = false
    private var watched: Bool { moduleWatch != nil || ambient }
    private var nowPlayingOnly: Bool { moduleWatch ?? true }
    private var appObservers: [any NSObjectProtocol] = []
    private var changeObservers: [any NSObjectProtocol] = []
    private let automation = PlayerAutomation()

    func show(preferred: NotchPlayer?, nowPlayingOnly: Bool = false) {
        let selectionChanged = self.preferred != preferred || moduleWatch != nowPlayingOnly
        self.preferred = preferred
        let wasWatched = watched
        moduleWatch = nowPlayingOnly
        if nowPlayingOnly { outputs.stop() } else { outputs.start() }
        if wasWatched {
            if selectionChanged { observe() }
            return
        }
        startWatching()
        observe()
    }

    /// The module and Now Playing row are gone. The activity, when enabled, keeps the lighter reads going.
    func stop() {
        moduleWatch = nil
        outputs.stop()
        guard !ambient else {
            observe()
            return
        }
        teardown()
    }

    /// Turns the now-playing activity's reads on or off. Called by `SystemStats` as the notch starts and stops and as
    /// the activity setting changes.
    func setAmbient(_ enabled: Bool, preferred: NotchPlayer?) {
        // While a module shows, the controller's `show` owns the player choice.
        if moduleWatch == nil, self.preferred != preferred {
            self.preferred = preferred
            if ambient && enabled { observe() }
        }
        guard enabled != ambient else { return }
        let wasWatched = watched
        ambient = enabled
        if enabled {
            changeObservers = NotchPlayer.changeNotifications.map { name in
                DistributedNotificationCenter.default().addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.watched else { return }
                        // Players post several notifications per change; let them settle before one read.
                        self.observe(after: .milliseconds(300))
                    }
                }
            }
            if !wasWatched { startWatching() }
            if moduleWatch == nil { observe() }
        } else {
            changeObservers.forEach(DistributedNotificationCenter.default().removeObserver)
            changeObservers.removeAll()
            if moduleWatch == nil { teardown() }
        }
    }

    private func startWatching() {
        guard appObservers.isEmpty else { return }
        appObservers = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification].map { name in
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      let bundle = app.bundleIdentifier,
                      NotchPlayer.allCases.contains(where: { $0.bundleID == bundle }) else { return }
                let terminatedPID = name == NSWorkspace.didTerminateApplicationNotification ? app.processIdentifier : nil
                Task { @MainActor in
                    guard let self, self.watched else { return }
                    if let terminatedPID, self.track?.pid == terminatedPID {
                        self.status = .checking
                        self.message = nil
                        self.rejectedSeek = nil
                        self.updateArtwork(for: nil)
                        self.updateNowPlaying(ended: true)
                    }
                    if let terminatedPID, self.other?.pid == terminatedPID { self.other = nil }
                    self.observe()
                }
            }
        }
    }

    private func teardown() {
        appObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        appObservers.removeAll()
        observer?.cancel()
        observer = nil
        artworkJob?.cancel()
        artworkJob = nil
        artworkKey = nil
        artwork = nil
        thumbnail = nil
        accent = nil
        glow = nil
        status = .checking
        linger?.cancel()
        linger = nil
        nowPlaying = nil
        other = nil
        focused = nil
        message = nil
        rejectedSeek = nil
    }

    /// Gallery renders only: a synthetic playing track with every option and a generated artwork gradient, without
    /// contacting a player. The notch never calls it.
    func showPreview(title: String, artist: String, player: NotchPlayer = .music,
                     colors: (CGColor, CGColor) = (CGColor(srgbRed: 0.85, green: 0.32, blue: 0.2, alpha: 1),
                                                   CGColor(srgbRed: 0.35, green: 0.1, blue: 0.45, alpha: 1)),
                     other: OtherPlayer? = nil) {
        self.other = other
        let options = player == .music
            ? PlayerOptions.music(shuffle: true, repeatCode: "kAll", favorited: false, volume: 70)
            : PlayerOptions.spotify(shuffling: false, repeating: false, volume: 70)
        let track = Track(identity: .init(pid: 0, providerID: nil, title: title, artist: artist), duration: 214,
                          position: 81, sampledAt: .now, playback: .playing, player: player, artworkURL: nil,
                          options: options)
        status = .ready(track)
        updateNowPlaying()
        let size = 256
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let gradient = CGGradient(colorsSpace: space, colors: [colors.0, colors.1] as CFArray, locations: [0, 1]),
              let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size, y: size), options: [])
        guard let image = context.makeImage() else { return }
        apply(ProcessedArtwork(display: image, thumbnail: image, average: ArtworkProcessor.average(of: image),
                               glow: ArtworkProcessor.glow(of: image)))
    }

    func connect() {
        guard moduleWatch == false else { return }
        connected = true
        observe(prompt: true)
    }

    private func pid(for player: NotchPlayer) -> pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleID)
            .first(where: { !$0.isTerminated })?.processIdentifier
    }

    private func observe(prompt: Bool = false, after delay: Duration? = nil) {
        observer?.cancel()
        guard watched else { return }
        observer = Task { [weak self] in
            if let delay {
                do { try await Task.sleep(for: delay) } catch { return }
            }
            var mayPrompt = prompt
            while !Task.isCancelled {
                guard let self else { return }
                let candidates = NotchPlayer.allCases.compactMap { player in pid(for: player).map { (player, $0) } }
                let lightweight = nowPlayingOnly
                let (result, other) = await automation.read(candidates, preferred: focused ?? preferred,
                                                            previous: track?.player, nowPlayingOnly: lightweight,
                                                            prompt: mayPrompt)
                guard !Task.isCancelled, watched else { return }
                mayPrompt = false
                if track?.identity != result.track?.identity {
                    message = nil
                    rejectedSeek = nil
                }
                status = result
                if self.other != other { self.other = other }
                updateArtwork(for: track)
                updateNowPlaying()
                guard !candidates.isEmpty else { return }
                // The activity alone polls only while something plays; a change notification restarts it.
                if moduleWatch == nil && track?.playing != true { return }
                do { try await Task.sleep(for: .seconds(track?.playing == true ? 4 : 12), tolerance: .seconds(1)) }
                catch { return }
            }
        }
    }

    /// Playing, the activity shows the track. Paused (or no longer readable while the player still runs), it stays
    /// for ``NowPlayingLinger/paused`` with its waveform flat, then leaves; `ended` (the player quit) clears it at once.
    private func updateNowPlaying(ended: Bool = false) {
        guard let track, track.playing else {
            guard let current = nowPlaying else { return }
            let closed = if case .closed = status { true } else { false }
            if ended || closed {
                linger?.cancel()
                linger = nil
                nowPlaying = nil
                return
            }
            guard current.playing else { return }
            var paused = current
            if let track, !current.isSameTrack(as: track) {
                paused = NowPlaying(title: track.title, artist: track.artist, player: track.player, since: current.since)
            }
            paused.playing = false
            nowPlaying = paused
            linger?.cancel()
            linger = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(NowPlayingLinger.paused), tolerance: .seconds(1)) } catch { return }
                guard let self, self.nowPlaying?.playing == false else { return }
                self.nowPlaying = nil
                self.linger = nil
            }
            return
        }
        linger?.cancel()
        linger = nil
        if let nowPlaying, nowPlaying.isSameTrack(as: track) {
            if !nowPlaying.playing { self.nowPlaying?.playing = true }
            return
        }
        nowPlaying = NowPlaying(title: track.title, artist: track.artist, player: track.player, since: .now)
    }

    func send(_ command: Command, playerPID: pid_t? = nil) {
        guard watched, !commandRunning, let track, playerPID == nil || playerPID == track.pid,
              pid(for: track.player) == track.pid else { return }
        commandRunning = true
        message = nil
        if case .next = command { skipDirection = 1 }
        if case .previous = command { skipDirection = -1 }
        Task {
            let success = await automation.send(command, to: track)
            commandRunning = false
            guard watched else { return }
            if success {
                applyOptimistically(command, to: track)
                observe()
            } else if self.track?.identity == track.identity {
                switch command {
                case .seek:
                    rejectedSeek = track.identity
                    message = "Seeking is unavailable for this track."
                case .shuffle, .repeatMode, .favorite:
                    message = "\(track.player.rawValue) didn’t accept that change."
                default:
                    message = "The player couldn’t complete this action."
                }
            }
        }
    }

    /// Shows a toggle's new state at once; the read that follows confirms it.
    private func applyOptimistically(_ command: Command, to sent: Track) {
        guard var current = track, current.identity == sent.identity else { return }
        switch command {
        case .shuffle(let on): current.options.shuffle = on
        case .repeatMode(let mode): current.options.repeatMode = mode
        case .favorite(let on): current.options.favorited = on
        case .volume(let percent): current.options.volume = percent
        default: return
        }
        status = .ready(current)
    }

    /// Makes the second player's app the one the module follows.
    func switchToOther() {
        guard watched, let other else { return }
        focused = other.player
        message = nil
        observe()
    }

    /// Plays or pauses the second player's app, without changing which one the module follows.
    func toggleOther() {
        guard watched, !commandRunning, let other, pid(for: other.player) == other.pid else { return }
        commandRunning = true
        message = nil
        let command: Command = other.playing ? .pause : .play
        Task {
            let success = await automation.transport(command, player: other.player, pid: other.pid)
            commandRunning = false
            guard watched else { return }
            if success {
                if self.other?.pid == other.pid { self.other?.playing.toggle() }
                observe()
            } else {
                message = "\(other.player.rawValue) couldn’t complete this action."
            }
        }
    }

    /// The Music module's keyboard (``NotchMusicKey``). Returns false when there's no track, so the key keeps its
    /// notch meaning (← and → change modules).
    func perform(_ key: NotchMusicKey) -> Bool {
        guard moduleWatch == false, let track else { return false }
        switch key {
        case .togglePlayback: send(track.playing ? .pause : .play, playerPID: track.pid)
        case .previous: send(.previous, playerPID: track.pid)
        case .next: send(.next, playerPID: track.pid)
        case let .seek(delta):
            if canSeek(track), let position = track.position(at: .now), let duration = track.duration {
                seek(to: NotchMusicKey.seekTarget(from: position, by: delta, duration: duration), in: track)
            }
        case let .volume(delta):
            if let volume = track.options.volume {
                send(.volume(NotchMusicKey.volume(from: volume, by: delta)), playerPID: track.pid)
            }
        }
        return true
    }

    func canSeek(_ track: Track) -> Bool {
        track.canSeek && rejectedSeek != track.identity
    }

    func seek(to seconds: Double, in track: Track) {
        guard self.track?.identity == track.identity, let current = self.track,
              canSeek(current), let duration = current.duration, seconds.isFinite else { return }
        send(.seek(min(max(0, seconds), duration)), playerPID: current.pid)
    }

    /// The player's app icon for the artwork badge, looked up once per player. Nil when the player isn't installed.
    func icon(for player: NotchPlayer) -> NSImage? {
        if let cached = icons[player] { return cached }
        let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: player.bundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path(percentEncoded: false)) }
        icons[player] = icon
        return icon
    }

    func open(_ player: NotchPlayer) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: player.bundleID) else {
            message = "\(player.rawValue) isn’t installed."
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    // MARK: Artwork

    /// Loads artwork once per track: Spotify's artwork URL (its CDN only), or Music's own artwork data over
    /// AppleEvents. Processed artwork (display copy, thumbnail and average color) is cached for recent tracks.
    private func updateArtwork(for track: Track?) {
        let key = track?.artworkKey
        guard artworkKey != key else { return }
        artworkJob?.cancel()
        artworkJob = nil
        artworkKey = key
        guard let track, let key else {
            apply(nil)
            return
        }
        if let cached = artworkCache[key] {
            apply(cached)
            return
        }
        apply(nil)
        if track.player == .spotify {
            guard let url = track.artworkURL, url.scheme == "https", url.host == "i.scdn.co",
                  url.user == nil, url.password == nil else { return }
            artworkJob = Task { [weak self] in
                guard let data = await Self.download(url), !Task.isCancelled else { return }
                await self?.finishArtwork(data, key: key)
            }
        } else {
            let pid = track.pid
            artworkJob = Task { [weak self, automation] in
                guard let data = await automation.musicArtwork(pid: pid), !Task.isCancelled else { return }
                await self?.finishArtwork(data, key: key)
            }
        }
    }

    private func finishArtwork(_ data: Data, key: String) async {
        let processed = await Task.detached(priority: .utility) { ArtworkProcessor.process(data) }.value
        guard !Task.isCancelled, watched, artworkKey == key, let processed else { return }
        artworkCache[key] = processed
        apply(processed)
    }

    private func apply(_ processed: ProcessedArtwork?) {
        artwork = processed.map { NSImage(cgImage: $0.display, size: .zero) }
        thumbnail = processed?.thumbnail
        accent = processed?.average
        glow = processed?.glow.map { NSImage(cgImage: $0, size: .zero) }
    }

    private static func download(_ url: URL) async -> Data? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 8
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        guard let (bytes, response) = try? await session.bytes(from: url, delegate: ArtworkTransport()),
              (response as? HTTPURLResponse)?.statusCode == 200,
              response.expectedContentLength <= 1_500_000 else { return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                guard !Task.isCancelled, data.count < 1_500_000 else { return nil }
                data.append(byte)
            }
        } catch { return nil }
        return data
    }
}

private final class ArtworkTransport: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

struct ProcessedArtwork: Sendable {
    /// At most 256 pixels on a side: the module shows it at 120 points.
    let display: CGImage
    /// 32 pixels, for the 16-point slot on the closed tab.
    let thumbnail: CGImage
    let average: AccentRGB?
    /// 64 pixels, blurred, for the glow behind the module's artwork.
    let glow: CGImage?
}

/// The few most recent tracks' processed artwork, so skipping back and forth doesn't refetch or recompute.
private struct ArtworkCache {
    private var entries: [(key: String, value: ProcessedArtwork)] = []
    private let limit = 16

    subscript(key: String) -> ProcessedArtwork? {
        get { entries.first { $0.key == key }?.value }
        set {
            entries.removeAll { $0.key == key }
            guard let newValue else { return }
            entries.append((key, newValue))
            if entries.count > limit { entries.removeFirst(entries.count - limit) }
        }
    }
}

enum ArtworkProcessor {
    /// Core Image contexts are thread-safe and expensive to create, so one is shared.
    private static let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any, .cacheIntermediates: false,
    ])

    static func process(_ data: Data) -> ProcessedArtwork? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let display = thumbnail(source, pixels: 256), let small = thumbnail(source, pixels: 32) else { return nil }
        return ProcessedArtwork(display: display, thumbnail: small, average: average(of: small), glow: glow(of: display))
    }

    /// The glow behind the module's artwork: the artwork at 64 pixels under a Gaussian blur of 12 (about a fifth of
    /// its width), drawn stretched past the cover. Edges are clamped first so the blur doesn't fade to clear.
    static func glow(of image: CGImage) -> CGImage? {
        let input = CIImage(cgImage: image)
        let side = max(input.extent.width, input.extent.height)
        guard side > 0 else { return nil }
        let scale = 64 / side
        let small = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let filter = CIFilter.gaussianBlur()
        filter.inputImage = small.clampedToExtent()
        filter.radius = 12
        guard let output = filter.outputImage?.cropped(to: small.extent) else { return nil }
        return context.createCGImage(output, from: small.extent)
    }

    private static func thumbnail(_ source: CGImageSource, pixels: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels, kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    /// The artwork's average color, with CIAreaAverage.
    static func average(of image: CGImage) -> AccentRGB? {
        let input = CIImage(cgImage: image)
        let filter = CIFilter.areaAverage()
        filter.inputImage = input
        filter.extent = input.extent
        guard let output = filter.outputImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: space)
        guard pixel[3] > 0 else { return nil }
        // Unpremultiply in case the artwork has transparency.
        let alpha = Double(pixel[3]) / 255
        return AccentRGB(red: Double(pixel[0]) / 255 / alpha, green: Double(pixel[1]) / 255 / alpha,
                         blue: Double(pixel[2]) / 255 / alpha)
    }
}

/// AppleEvent sends wait up to 1.5 s for a reply, and the permission check can block too. A dedicated serial queue
/// keeps that blocking work off the shared cooperative pool (2.5).
private actor PlayerAutomation {
    typealias Descriptor = NSAppleEventDescriptor

    private let queue = DispatchSerialQueue(label: AppIdentity.scoped("player-automation"), qos: .utility)

    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    func read(_ candidates: [(NotchPlayer, pid_t)], preferred: NotchPlayer?, previous: NotchPlayer?,
              nowPlayingOnly: Bool, prompt: Bool) -> (NotchMusic.Status, NotchMusic.OtherPlayer?) {
        var players: [(player: NotchPlayer, pid: pid_t, playback: NotchMusic.Track.Playback)] = []
        var permissionMissing = false
        for (player, pid) in candidates {
            guard !Task.isCancelled else { break }
            let target = Descriptor(processIdentifier: pid)
            guard let address = target.aeDesc,
                  AEDeterminePermissionToAutomateTarget(address, code("core"), code("getd"), prompt) == noErr else {
                permissionMissing = true
                continue
            }
            guard let state = get("pPlS", target: target) else { continue }
            let playback = playbackState(state.enumCodeValue)
            if playback == .playing || !nowPlayingOnly { players.append((player, pid, playback)) }
        }
        guard let player = NotchPlayer.select(preferred: preferred, previous: previous,
                                             playing: players.filter { $0.playback == .playing }.map(\.player),
                                             available: players.map(\.player)),
              let current = players.first(where: { $0.player == player }) else {
            if candidates.isEmpty { return (.closed, nil) }
            return (permissionMissing ? .permissionRequired : .unavailable, nil)
        }
        let other = nowPlayingOnly ? nil : otherPlayer(players, primary: player)
        let target = Descriptor(processIdentifier: current.pid)
        let specifier = property("pTrk", of: .null())
        guard let name = get("pnam", of: specifier, target: target)?.stringValue, !name.isEmpty else {
            return (.noTrack(player), other)
        }
        let artist = get("pArt", of: specifier, target: target)?.stringValue ?? ""
        let providerID = nowPlayingOnly ? nil : get(player.trackIDProperty, of: specifier, target: target)?.stringValue
        let duration = nowPlayingOnly ? nil : trackDuration(get("pDur", of: specifier, target: target), player: player)
        let position = nowPlayingOnly ? nil : seconds(get("pPos", target: target))
        let sampledAt = Date.now
        let url = player == .spotify ? get("aUrl", of: specifier, target: target)?.stringValue.flatMap(URL.init(string:)) : nil
        let options = nowPlayingOnly ? PlayerOptions.none : self.options(for: player, track: specifier, target: target)
        return (.ready(.init(identity: .init(pid: current.pid, providerID: providerID, title: name, artist: artist),
                             duration: duration, position: position, sampledAt: sampledAt,
                             playback: current.playback, player: player, artworkURL: url, options: options)), other)
    }

    /// The other player that has a track, playing or paused: its title and artist only.
    private func otherPlayer(_ players: [(player: NotchPlayer, pid: pid_t, playback: NotchMusic.Track.Playback)],
                             primary: NotchPlayer) -> NotchMusic.OtherPlayer? {
        let active = players.filter { $0.playback == .playing || $0.playback == .paused }
        guard let pick = NotchSecondPlayer.pick(primary: primary,
                                                candidates: active.map { ($0.player, $0.playback == .playing) }),
              let other = active.first(where: { $0.player == pick }) else { return nil }
        let target = Descriptor(processIdentifier: other.pid)
        let specifier = property("pTrk", of: .null())
        guard let name = get("pnam", of: specifier, target: target)?.stringValue, !name.isEmpty else { return nil }
        return .init(player: other.player, pid: other.pid, title: name,
                     artist: get("pArt", of: specifier, target: target)?.stringValue ?? "",
                     playing: other.playback == .playing)
    }

    /// Shuffle, repeat, favorite and volume. Each is its own event, so a property the player doesn't have simply
    /// comes back nil and its control hides.
    private func options(for player: NotchPlayer, track: Descriptor, target: Descriptor) -> PlayerOptions {
        let volume = get("pVol", target: target).flatMap(integer)
        switch player {
        case .music:
            return .music(shuffle: get("pShE", target: target).flatMap(boolean),
                          repeatCode: get("pRpt", target: target).flatMap { AppleEventCode.text($0.enumCodeValue) },
                          favorited: get("pLov", of: track, target: target).flatMap(boolean), volume: volume)
        case .spotify:
            return .spotify(shuffling: get("pShu", target: target).flatMap(boolean),
                            repeating: get("pRep", target: target).flatMap(boolean), volume: volume)
        }
    }

    /// `raw data of artwork 1 of current track`, capped at 8 MB.
    func musicArtwork(pid: pid_t) -> Data? {
        let target = Descriptor(processIdentifier: pid)
        let artwork = element("cArt", index: 1, of: property("pTrk", of: .null()))
        guard let data = get("pRaw", of: artwork, target: target)?.data, !data.isEmpty, data.count <= 8_000_000 else {
            return nil
        }
        return data
    }

    private func playbackState(_ state: UInt32) -> NotchMusic.Track.Playback {
        switch state {
        case code("kPSP"): .playing
        case code("kPSp"): .paused
        case code("kPSS"): .stopped
        case code("kPSF"), code("kPSR"): .scanning
        default: .unknown
        }
    }

    private func seconds(_ value: Descriptor?) -> Double? {
        guard let number = value?.coerce(toDescriptorType: code("doub"))?.doubleValue,
              number >= 0, Int(exactly: number.rounded(.down)) != nil else { return nil }
        return number
    }

    private func boolean(_ value: Descriptor) -> Bool? {
        value.coerce(toDescriptorType: code("bool"))?.booleanValue
    }

    private func integer(_ value: Descriptor) -> Int? {
        value.coerce(toDescriptorType: code("long")).map { Int($0.int32Value) }
    }

    private func trackDuration(_ value: Descriptor?, player: NotchPlayer) -> Double? {
        guard let value = seconds(value), value > 0 else { return nil }
        // Spotify returns milliseconds for track duration. Its player position uses seconds.
        return player == .spotify ? value / 1_000 : value
    }

    /// Play, pause, previous and next for any running player, such as the second player row's.
    func transport(_ command: NotchMusic.Command, player: NotchPlayer, pid: pid_t) -> Bool {
        let target = Descriptor(processIdentifier: pid)
        switch command {
        case .play: return event(player.eventClass, "Play", target: target) != nil
        case .pause: return event(player.eventClass, "Paus", target: target) != nil
        case .previous: return event(player.eventClass, "Prev", target: target) != nil
        case .next: return event(player.eventClass, "Next", target: target) != nil
        default: return false
        }
    }

    func send(_ command: NotchMusic.Command, to track: NotchMusic.Track) -> Bool {
        let target = Descriptor(processIdentifier: track.pid)
        switch command {
        case .play, .pause, .previous, .next: return transport(command, player: track.player, pid: track.pid)
        case .seek(let seconds):
            return set("pPos", to: Descriptor(double: seconds), target: target)
        case .volume(let percent):
            return set("pVol", to: Descriptor(int32: Int32(min(100, max(0, percent)))), target: target)
        case .shuffle(let on):
            return set(track.player == .music ? "pShE" : "pShu", to: Descriptor(boolean: on), target: target)
        case .repeatMode(let mode):
            let value = track.player == .music ? Descriptor(enumCode: code(mode.musicCode)) : Descriptor(boolean: mode != .off)
            return set(track.player == .music ? "pRpt" : "pRep", to: value, target: target)
        case .favorite(let on):
            guard track.player == .music else { return false }
            return set("pLov", of: property("pTrk", of: .null()), to: Descriptor(boolean: on), target: target)
        }
    }

    private func set(_ name: String, of container: Descriptor = .null(), to value: Descriptor, target: Descriptor) -> Bool {
        event("core", "setd", target: target, object: property(name, of: container), value: value) != nil
    }

    private func get(_ name: String, of container: Descriptor = .null(), target: Descriptor) -> Descriptor? {
        event("core", "getd", target: target, object: property(name, of: container))?.paramDescriptor(forKeyword: code("----"))
    }

    private func property(_ name: String, of container: Descriptor) -> Descriptor {
        specifier(want: "prop", from: container, form: "prop", selector: Descriptor(typeCode: code(name)))
    }

    private func element(_ className: String, index: Int32, of container: Descriptor) -> Descriptor {
        specifier(want: className, from: container, form: "indx", selector: Descriptor(int32: index))
    }

    private func specifier(want: String, from container: Descriptor, form: String, selector: Descriptor) -> Descriptor {
        let record = Descriptor.record()
        record.setDescriptor(Descriptor(typeCode: code(want)), forKeyword: code("want"))
        record.setDescriptor(container, forKeyword: code("from"))
        record.setDescriptor(Descriptor(enumCode: code(form)), forKeyword: code("form"))
        record.setDescriptor(selector, forKeyword: code("seld"))
        return record.coerce(toDescriptorType: code("obj ")) ?? record
    }

    private func event(_ type: String, _ name: String, target: Descriptor,
                       object: Descriptor? = nil, value: Descriptor? = nil) -> Descriptor? {
        guard !Task.isCancelled else { return nil }
        let event = Descriptor(eventClass: code(type), eventID: code(name), targetDescriptor: target,
                               returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        if let object { event.setParam(object, forKeyword: code("----")) }
        if let value { event.setParam(value, forKeyword: code("data")) }
        let noConsentPrompt = Descriptor.SendOptions(rawValue: UInt(kAEDoNotPromptForUserConsent))
        guard let reply = try? event.sendEvent(options: [.waitForReply, .neverInteract, noConsentPrompt], timeout: 1.5),
              reply.paramDescriptor(forKeyword: code("errn"))?.int32Value ?? 0 == 0 else { return nil }
        return reply
    }

    private func code(_ text: String) -> UInt32 { AppleEventCode.code(text) }
}

// MARK: - Audio output

/// The Mac's audio output devices and the default output, through public CoreAudio properties. No permission is
/// needed. Listens for device and default changes only between `start()` and `stop()` (while the Music module shows);
/// reads and writes run on a private queue, so a slow audio daemon never blocks the main thread.
@Observable @MainActor
final class AudioOutputs {
    struct Device: Identifiable, Hashable, Sendable {
        let id: AudioObjectID
        let name: String
        let transport: UInt32

        /// AirPods, Beats, HomePod, headphones, a display or speakers (``AudioOutputSymbol``).
        var symbol: String { AudioOutputSymbol.symbol(name: name, transport: kind) }

        private var kind: AudioOutputTransport {
            switch transport {
            case kAudioDeviceTransportTypeBuiltIn: .builtIn
            case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .bluetooth
            case kAudioDeviceTransportTypeAirPlay: .airPlay
            case kAudioDeviceTransportTypeHDMI: .hdmi
            case kAudioDeviceTransportTypeDisplayPort: .displayPort
            case kAudioDeviceTransportTypeUSB: .usb
            case kAudioDeviceTransportTypeThunderbolt: .thunderbolt
            case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate,
                 kAudioDeviceTransportTypeAutoAggregate: .virtual
            default: .other
            }
        }
    }

    private(set) var devices: [Device] = []
    private(set) var current: AudioObjectID?
    private(set) var failed = false
    private var listening = false
    private var listener: AudioObjectPropertyListenerBlock?
    private var generation = 0
    private let queue = DispatchQueue(label: AppIdentity.scoped("audio-outputs"), qos: .utility)

    var currentDevice: Device? { devices.first { $0.id == current } }

    func start() {
        guard !listening else { return }
        listening = true
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.reload() }
        }
        listener = block
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice] {
            var address = Self.address(selector)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
        }
        reload()
    }

    func stop() {
        guard listening else { return }
        listening = false
        generation += 1
        if let listener {
            for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice] {
                var address = Self.address(selector)
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, listener)
            }
        }
        listener = nil
        failed = false
    }

    func select(_ device: Device) {
        guard listening, device.id != current else { return }
        failed = false
        let id = device.id
        Task {
            let succeeded = await withCheckedContinuation { continuation in
                queue.async { continuation.resume(returning: Self.setDefault(id)) }
            }
            if !succeeded { failed = true }
            reload()
        }
    }

    private func reload() {
        guard listening else { return }
        generation += 1
        let current = generation
        Task {
            let (devices, selected) = await withCheckedContinuation { continuation in
                queue.async { continuation.resume(returning: Self.read()) }
            }
            guard listening, generation == current else { return }
            if self.devices != devices { self.devices = devices }
            if self.current != selected { self.current = selected }
        }
    }

    nonisolated private static func address(_ selector: AudioObjectPropertySelector,
                                            scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    nonisolated private static func read() -> ([Device], AudioObjectID?) {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return ([], nil) }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return ([], nil) }
        let devices = ids.compactMap { id -> Device? in
            var streams = Self.address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0,
                  value(kAudioDevicePropertyIsHidden, of: id) != 1,
                  let name = name(of: id) else { return nil }
            return Device(id: id, name: name, transport: value(kAudioDevicePropertyTransportType, of: id) ?? 0)
        }
        let selected = value(kAudioHardwarePropertyDefaultOutputDevice, of: system).map { AudioObjectID($0) }
        return (devices, selected)
    }

    nonisolated private static func value(_ selector: AudioObjectPropertySelector, of id: AudioObjectID) -> UInt32? {
        var address = address(selector)
        var result: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &result) == noErr ? result : nil
    }

    nonisolated private static func name(of id: AudioObjectID) -> String? {
        var address = address(kAudioObjectPropertyName)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &name) { AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0) }
        guard status == noErr, let name else { return nil }
        let text = name.takeRetainedValue() as String
        return text.isEmpty ? nil : text
    }

    nonisolated private static func setDefault(_ id: AudioObjectID) -> Bool {
        var address = address(kAudioHardwarePropertyDefaultOutputDevice)
        var device = id
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                          UInt32(MemoryLayout<AudioObjectID>.size), &device) == noErr
    }
}
