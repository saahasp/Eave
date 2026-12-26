import AppKit
import CoreLocation
import Foundation
import EaveDomain
import Observation
import SwiftUI

// Owner: calendar and weather stream (Eave 2.6 · Notch Platform). Weather beside today's schedule, from the free
// Open-Meteo service and approximate location (ADR 0017, ADR 0021). When In Use location is requested only when the
// person turns weather on. The service also owns the stream's meeting notifications (NotchCalendarModule.swift).

/// The calendar and weather stream's service. Created by `NotchController`; reach it as `controller.weather`.
///
/// `init` reads the cached forecast and nothing else. `notchDidStart()` starts meeting notifications and, while weather
/// is on, the notch is enabled and location is allowed, an hourly refresh. `notchDidStop()` stops both.
@Observable @MainActor
final class NotchWeather: NotchService {
    enum Status: Equatable {
        /// Weather is off in Settings → Notch.
        case off
        /// Weather is on but macOS hasn't asked for location yet.
        case needsPermission
        case denied
        case loading
        case ready
        /// The last request failed. Cached weather, if any, still shows with its age.
        case failed
    }

    private(set) var status: Status = .off
    /// The location permission as last checked, or nil before the first check. Settings and setup read it to offer
    /// Allow Location… or Open Location Settings… whether or not the notch is running.
    private(set) var locationAccess: WeatherLocationAuthorization?
    /// The last forecast received, cached across launches. Read ``visibleReport(at:)`` for what may be shown.
    private(set) var report: WeatherReport?
    /// Meeting start notifications.
    let meetings: MeetingAlerts

    @ObservationIgnored let preferences: NotchCalendarPreferences
    @ObservationIgnored private let settings: NotchPreferences
    @ObservationIgnored private let location: any WeatherLocating
    @ObservationIgnored private let forecasts: any WeatherForecasting
    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored private let clock: @MainActor () -> Date
    @ObservationIgnored private var lastAttempt: Date?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var observing = false
    @ObservationIgnored private var activation: (any NSObjectProtocol)?

    static let cacheKey = "notch.calendar.weatherCache"
    static let attemptKey = "notch.calendar.weatherAttempt"

    convenience init(context: NotchContext) {
        self.init(context: context, location: CoreLocationWeather(), forecasts: OpenMeteoClient(), store: .standard,
                  clock: { Date() })
    }

    init(context: NotchContext, location: any WeatherLocating, forecasts: any WeatherForecasting, store: UserDefaults,
         clock: @escaping @MainActor () -> Date) {
        preferences = context.settings.calendar
        settings = context.settings
        self.location = location
        self.forecasts = forecasts
        self.store = store
        self.clock = clock
        meetings = MeetingAlerts(context: context)
        report = store.data(forKey: Self.cacheKey).flatMap { try? JSONDecoder().decode(WeatherReport.self, from: $0) }
        lastAttempt = store.object(forKey: Self.attemptKey) as? Date
    }

    func attach(to controller: NotchController) { meetings.attach(to: controller) }

    func notchDidStart() {
        running = true
        meetings.start()
        observe()
        reconcile()
        // Coming back from System Settings → Location Services picks up a changed answer without a toggle.
        if activation == nil {
            activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reconcile() }
            }
        }
    }

    func notchDidStop() {
        running = false
        if let activation { NotificationCenter.default.removeObserver(activation) }
        activation = nil
        loop?.cancel()
        loop = nil
        meetings.stop()
    }

    /// Cached weather that is recent enough to show, or nil.
    func visibleReport(at now: Date) -> WeatherReport? {
        guard preferences.weather, let report, WeatherCadence.freshness(of: report, now: now) != .expired else { return nil }
        return report
    }

    /// Settings → Notch → Show weather. Asks macOS for When In Use location the first time, from this explicit action.
    func setEnabled(_ enabled: Bool) {
        preferences.weather = enabled
        guard enabled else {
            // Turning weather off forgets the last forecast too.
            clearCache()
            return
        }
        if location.authorization == .notDetermined { requestPermission() }
    }

    /// Settings → Notch → Allow Location. Brings Eave forward so macOS shows its location prompt, then reconciles with
    /// the answer. Does nothing once the person has decided; a denial is changed in System Settings.
    func requestPermission() {
        checkLocationAccess()
        guard locationAccess == .notDetermined else {
            reconcile()
            return
        }
        if preferences.weather { status = .needsPermission }
        NSApp?.activate()
        Task {
            locationAccess = await location.requestAuthorization()
            reconcile()
        }
    }

    /// Re-reads the location permission without asking for it. Cheap; called when a weather control appears.
    func checkLocationAccess() {
        let current = location.authorization
        if locationAccess != current { locationAccess = current }
    }

    /// Reconciles whenever the weather or notch preference changes. One registration at a time.
    private func observe() {
        guard !observing else { return }
        observing = true
        withObservationTracking {
            _ = (preferences.weather, settings.enabled)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.observing = false
                guard self.running else { return }
                self.reconcile()
                self.observe()
            }
        }
    }

    /// Re-reads the preferences and authorization, then starts or stops the hourly refresh.
    private func reconcile() {
        if preferences.weather || locationAccess != nil { checkLocationAccess() }
        guard running else { return }
        let enabled = (preferences.weather, settings.enabled)
        guard enabled.0 else {
            status = .off
            stopLoop()
            return
        }
        switch location.authorization {
        case .notDetermined:
            status = .needsPermission
            stopLoop()
        case .denied:
            status = .denied
            stopLoop()
        case .authorized:
            if ![.loading, .ready, .failed].contains(status) { status = report == nil ? .loading : .ready }
            // The forecast refreshes only while the notch itself is on.
            if enabled.1 { startLoop() } else { stopLoop() }
        }
    }

    private func stopLoop() {
        loop?.cancel()
        loop = nil
    }

    /// One request when due, then one an hour. The sleep has a generous tolerance, so it coalesces with other wakes.
    private func startLoop() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let now = self.clock()
                if WeatherCadence.isDue(lastAttempt: self.lastAttempt, now: now) { await self.refresh() }
                let next = WeatherCadence.nextAttempt(after: self.lastAttempt, now: self.clock())
                let delay = max(60, next.timeIntervalSince(self.clock()))
                do { try await Task.sleep(for: .seconds(delay), tolerance: .seconds(300)) } catch { return }
            }
        }
    }

    /// Fetches the forecast for approximate coordinates. Coordinates exist only in this function and the request URL,
    /// and are never logged or stored.
    func refresh() async {
        let now = clock()
        lastAttempt = now
        store.set(now, forKey: Self.attemptKey)
        if report == nil { status = .loading }
        do {
            let coordinate = try await location.approximateLocation()
            guard let url = OpenMeteo.request(latitude: coordinate.latitude, longitude: coordinate.longitude) else {
                throw OpenMeteo.Failure.malformed
            }
            let data = try await forecasts.forecast(from: url)
            let fresh = try OpenMeteo.decode(data, fetchedAt: clock())
            report = fresh
            if let encoded = try? JSONEncoder().encode(fresh) { store.set(encoded, forKey: Self.cacheKey) }
            status = .ready
        } catch {
            // Keep the cached report; the module shows its age or hides it once it expires.
            status = location.authorization == .denied ? .denied : .failed
        }
    }

    private func clearCache() {
        report = nil
        lastAttempt = nil
        store.removeObject(forKey: Self.cacheKey)
        store.removeObject(forKey: Self.attemptKey)
    }
}

// MARK: Location

enum WeatherLocationAuthorization: Equatable, Sendable {
    case notDetermined, denied, authorized
}

struct WeatherCoordinate: Sendable {
    let latitude: Double
    let longitude: Double
}

enum WeatherLocationFailure: Error { case unavailable, denied, timedOut }

/// Approximate location for the forecast. Injected so tests and gallery renders never touch Core Location.
@MainActor
protocol WeatherLocating: AnyObject {
    var authorization: WeatherLocationAuthorization { get }
    /// Asks macOS for When In Use authorization if it hasn't been decided, and returns the outcome.
    func requestAuthorization() async -> WeatherLocationAuthorization
    /// One reduced-accuracy fix, already rounded to two decimal places.
    func approximateLocation() async throws -> WeatherCoordinate
}

/// Core Location with reduced accuracy. The manager is created on first use, never in `init`.
@MainActor
final class CoreLocationWeather: NSObject, WeatherLocating, CLLocationManagerDelegate {
    private var manager: CLLocationManager?
    private var authorizationWaiters: [CheckedContinuation<WeatherLocationAuthorization, Never>] = []
    private var fixWaiters: [CheckedContinuation<WeatherCoordinate, any Error>] = []
    private var timeout: Task<Void, Never>?

    private var locationManager: CLLocationManager {
        if let manager { return manager }
        let manager = CLLocationManager()
        manager.desiredAccuracy = kCLLocationAccuracyReduced
        manager.delegate = self
        self.manager = manager
        return manager
    }

    var authorization: WeatherLocationAuthorization { Self.map(locationManager.authorizationStatus) }

    private static func map(_ status: CLAuthorizationStatus) -> WeatherLocationAuthorization {
        switch status {
        case .notDetermined: .notDetermined
        case .authorizedAlways, .authorized: .authorized
        default: .denied
        }
    }

    func requestAuthorization() async -> WeatherLocationAuthorization {
        let current = authorization
        guard current == .notDetermined else { return current }
        return await withCheckedContinuation { continuation in
            authorizationWaiters.append(continuation)
            locationManager.requestWhenInUseAuthorization()
        }
    }

    func approximateLocation() async throws -> WeatherCoordinate {
        switch authorization {
        case .authorized: break
        case .denied: throw WeatherLocationFailure.denied
        case .notDetermined: throw WeatherLocationFailure.unavailable
        }
        return try await withCheckedThrowingContinuation { continuation in
            fixWaiters.append(continuation)
            guard fixWaiters.count == 1 else { return }
            locationManager.requestLocation()
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                self?.finishFix(.failure(WeatherLocationFailure.timedOut))
            }
        }
    }

    private func finishFix(_ result: Result<WeatherCoordinate, any Error>) {
        timeout?.cancel()
        timeout = nil
        let waiters = fixWaiters
        fixWaiters = []
        for waiter in waiters { waiter.resume(with: result) }
    }

    private func authorizationChanged(_ status: CLAuthorizationStatus) {
        let mapped = Self.map(status)
        guard mapped != .notDetermined else { return }
        let waiters = authorizationWaiters
        authorizationWaiters = []
        for waiter in waiters { waiter.resume(returning: mapped) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in self.authorizationChanged(status) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        // Rounded here, before the value leaves Core Location's callback.
        let coordinate = WeatherCoordinate(latitude: OpenMeteo.approximate(last.coordinate.latitude),
                                           longitude: OpenMeteo.approximate(last.coordinate.longitude))
        Task { @MainActor in self.finishFix(.success(coordinate)) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        Task { @MainActor in self.finishFix(.failure(WeatherLocationFailure.unavailable)) }
    }
}

// MARK: Forecast

/// The forecast request. Injected so tests and gallery renders never reach the network.
protocol WeatherForecasting: Sendable {
    func forecast(from url: URL) async throws -> Data
}

/// Open-Meteo over an ephemeral session: no cache, cookies or credentials, and nothing logged.
struct OpenMeteoClient: WeatherForecasting {
    enum Failure: Error { case status, size }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    func forecast(from url: URL) async throws -> Data {
        guard url.scheme == "https", url.host == OpenMeteo.endpoint.host else { throw Failure.status }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await Self.session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.status }
        guard data.count <= 256 * 1024 else { throw Failure.size }
        return data
    }
}

// MARK: Closed tab

/// Ambient weather on the closed tab: a symbol and "12°". Off by default (Settings → Notch → Calendar and weather).
@MainActor
final class WeatherActivityProvider: NotchActivityProvider {
    let providerID = "eave.weather"
    private let weather: NotchWeather
    private var preferences: NotchCalendarPreferences { weather.preferences }

    init(weather: NotchWeather) { self.weather = weather }

    var activities: [NotchActivity] {
        guard preferences.weatherInTab, let report = weather.visibleReport(at: .now) else { return [] }
        let unit = preferences.weatherUnit
        let condition = report.condition
        return [NotchActivity(
            id: "current", priority: .ambient, width: .short,
            leading: .symbol(report.symbol),
            trailing: .text(unit.compact(report.temperature, locale: .current)),
            detail: condition.description,
            accessibilityLabel: "Weather, \(condition.description), \(unit.spoken(report.temperature, locale: .current))",
            module: .calendar,
            // Stable between refreshes, so the order doesn't change every hour; deadlines lead on the ID tie-break.
            updated: .distantPast,
            expires: report.fetchedAt.addingTimeInterval(WeatherCadence.maximumAge)
        )]
    }
}

// MARK: Module view

/// Weather beside today's schedule in the Calendar module: symbol, temperature, high and low, and the chance of rain,
/// with the cached age when it's old. Nothing renders while weather is off or the cache has expired.
struct NotchWeatherSummary: View {
    let weather: NotchWeather
    let preferences: NotchCalendarPreferences
    let now: Date

    var body: some View {
        if let report = weather.visibleReport(at: now) {
            let unit = preferences.weatherUnit
            let freshness = WeatherCadence.freshness(of: report, now: now)
            HStack(spacing: JSpace.xs) {
                Image(systemName: report.symbol).symbolRenderingMode(.multicolor).accessibilityHidden(true)
                Text(unit.compact(report.temperature, locale: .current)).fontWeight(.semibold)
                if let high = report.high, let low = report.low {
                    Text("\(unit.compact(high, locale: .current)) / \(unit.compact(low, locale: .current))")
                        .foregroundStyle(.secondary)
                }
                if let chance = report.precipitationChance, chance >= 20 {
                    Label("\(chance)%", systemImage: "drop.fill").labelStyle(NotchWeatherDropStyle())
                        .foregroundStyle(.secondary)
                }
                if case .stale(let age) = freshness {
                    Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary).help(WeatherCadence.ageLabel(age))
                        .accessibilityHidden(true)
                }
            }
            .font(JFont.caption.monospacedDigit())
            .lineLimit(1)
            .help(helpText(report, unit: unit, freshness: freshness))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken(report, unit: unit, freshness: freshness))
        }
    }

    private func spoken(_ report: WeatherReport, unit: WeatherUnit, freshness: WeatherCadence.Freshness) -> String {
        var parts = ["Weather, \(report.condition.description)", unit.spoken(report.temperature, locale: .current)]
        if let high = report.high, let low = report.low {
            parts.append("high \(unit.compact(high, locale: .current)), low \(unit.compact(low, locale: .current))")
        }
        if let chance = report.precipitationChance { parts.append("\(chance) percent chance of precipitation") }
        if case .stale(let age) = freshness { parts.append(WeatherCadence.ageLabel(age)) }
        return parts.joined(separator: ", ")
    }

    private func helpText(_ report: WeatherReport, unit: WeatherUnit, freshness: WeatherCadence.Freshness) -> String {
        var zone = Calendar.autoupdatingCurrent
        if let identifier = report.timeZone, let timeZone = TimeZone(identifier: identifier) { zone.timeZone = timeZone }
        let clock = Date.FormatStyle(date: .omitted, time: .shortened, calendar: zone, timeZone: zone.timeZone)
        var lines = [report.condition.description]
        if let sunrise = report.sunrise, let sunset = report.sunset {
            lines.append("Sunrise \(sunrise.formatted(clock)) · Sunset \(sunset.formatted(clock))")
        }
        if case .stale(let age) = freshness { lines.append(WeatherCadence.ageLabel(age)) }
        lines.append("Forecast from Open-Meteo")
        return lines.joined(separator: "\n")
    }
}

private struct NotchWeatherDropStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 1) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

/// Allow Location… before macOS has asked, Open Location Settings… after a denial, else nothing. Shown beside each
/// weather switch while weather is on.
struct WeatherLocationButton: View {
    let weather: NotchWeather

    var body: some View {
        Group {
            switch weather.locationAccess {
            case .notDetermined?:
                Button("Allow Location…") { weather.requestPermission() }
                    .help("Shows the macOS location prompt for Eave")
            case .denied?:
                Button("Open Location Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .help("Location for Eave is off. Turn it on in System Settings → Privacy & Security → Location Services.")
            default:
                EmptyView()
            }
        }
        .onAppear { weather.checkLocationAccess() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            weather.checkLocationAccess()
        }
    }
}
