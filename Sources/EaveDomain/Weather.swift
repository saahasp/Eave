import Foundation

// Weather beside today's schedule (Eave 2.6, ADR 0021). Pure parts: the Open-Meteo request and response, WMO code
// symbols, units and the refresh cadence. The app supplies approximate location and the network.

/// Today's weather, as cached and shown. It holds no coordinates.
public struct WeatherReport: Codable, Equatable, Sendable {
    /// When Eave received it.
    public let fetchedAt: Date
    public let temperature: Double
    public let code: Int
    public let isDay: Bool
    public let high: Double?
    public let low: Double?
    /// Today's highest chance of precipitation, 0...100.
    public let precipitationChance: Int?
    public let sunrise: Date?
    public let sunset: Date?
    /// The forecast location's time zone, from `timezone=auto`.
    public let timeZone: String?

    public init(fetchedAt: Date, temperature: Double, code: Int, isDay: Bool, high: Double?, low: Double?,
                precipitationChance: Int?, sunrise: Date?, sunset: Date?, timeZone: String?) {
        self.fetchedAt = fetchedAt
        self.temperature = temperature
        self.code = code
        self.isDay = isDay
        self.high = high
        self.low = low
        self.precipitationChance = precipitationChance
        self.sunrise = sunrise
        self.sunset = sunset
        self.timeZone = timeZone
    }

    public var condition: WeatherCondition { WeatherCondition(code: code) }
    public var symbol: String { condition.symbol(isDay: isDay) }
}

// MARK: WMO weather codes

/// The WMO weather interpretation codes Open-Meteo reports, grouped as SF Symbols can show them.
public enum WeatherCondition: Equatable, Sendable {
    case clear, mainlyClear, partlyCloudy, overcast, fog, drizzle, freezingDrizzle, rain, heavyRain, freezingRain
    case snow, snowGrains, rainShowers, heavyShowers, snowShowers, thunderstorm, thunderstormHail, unknown

    public init(code: Int) {
        self = switch code {
        case 0: .clear
        case 1: .mainlyClear
        case 2: .partlyCloudy
        case 3: .overcast
        case 45, 48: .fog
        case 51, 53, 55: .drizzle
        case 56, 57: .freezingDrizzle
        case 61, 63: .rain
        case 65: .heavyRain
        case 66, 67: .freezingRain
        case 71, 73, 75: .snow
        case 77: .snowGrains
        case 80, 81: .rainShowers
        case 82: .heavyShowers
        case 85, 86: .snowShowers
        case 95: .thunderstorm
        case 96, 99: .thunderstormHail
        default: .unknown
        }
    }

    /// A filled SF Symbol available on macOS 26, with night variants where the sky shows.
    public func symbol(isDay: Bool) -> String {
        switch self {
        case .clear: isDay ? "sun.max.fill" : "moon.stars.fill"
        case .mainlyClear, .partlyCloudy: isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case .overcast: "cloud.fill"
        case .fog: "cloud.fog.fill"
        case .drizzle: "cloud.drizzle.fill"
        case .freezingDrizzle, .freezingRain: "cloud.sleet.fill"
        case .rain: "cloud.rain.fill"
        case .heavyRain, .heavyShowers: "cloud.heavyrain.fill"
        case .snow, .snowShowers: "cloud.snow.fill"
        case .snowGrains: "snowflake"
        case .rainShowers: isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill"
        case .thunderstorm: "cloud.bolt.rain.fill"
        case .thunderstormHail: "cloud.hail.fill"
        case .unknown: "thermometer.medium"
        }
    }

    /// Words for VoiceOver and the module, so the symbol is never the only signal.
    public var description: String {
        switch self {
        case .clear: "Clear"
        case .mainlyClear: "Mostly clear"
        case .partlyCloudy: "Partly cloudy"
        case .overcast: "Cloudy"
        case .fog: "Fog"
        case .drizzle: "Drizzle"
        case .freezingDrizzle: "Freezing drizzle"
        case .rain: "Rain"
        case .heavyRain: "Heavy rain"
        case .freezingRain: "Freezing rain"
        case .snow: "Snow"
        case .snowGrains: "Snow grains"
        case .rainShowers: "Showers"
        case .heavyShowers: "Heavy showers"
        case .snowShowers: "Snow showers"
        case .thunderstorm: "Thunderstorm"
        case .thunderstormHail: "Thunderstorm with hail"
        case .unknown: "Weather"
        }
    }
}

// MARK: Units

public enum WeatherUnit: String, CaseIterable, Codable, Sendable {
    /// Follows the locale's measurement system: Fahrenheit for the US system, Celsius otherwise.
    case automatic, celsius, fahrenheit

    public func resolved(locale: Locale) -> Self {
        guard self == .automatic else { return self }
        return locale.measurementSystem == .us ? .fahrenheit : .celsius
    }

    /// Whole degrees in this unit from Celsius, which Eave always fetches and caches.
    public func degrees(fromCelsius celsius: Double, locale: Locale) -> Int {
        let value = resolved(locale: locale) == .fahrenheit ? celsius * 9 / 5 + 32 : celsius
        return Int(value.rounded())
    }

    /// "12°", the compact form beside the schedule and in the tab.
    public func compact(_ celsius: Double, locale: Locale) -> String { "\(degrees(fromCelsius: celsius, locale: locale))°" }

    /// "12 degrees Fahrenheit", for VoiceOver.
    public func spoken(_ celsius: Double, locale: Locale) -> String {
        let degrees = degrees(fromCelsius: celsius, locale: locale)
        let unit = resolved(locale: locale) == .fahrenheit ? "Fahrenheit" : "Celsius"
        return "\(degrees) \(abs(degrees) == 1 ? "degree" : "degrees") \(unit)"
    }
}

// MARK: Open-Meteo

public enum OpenMeteo {
    public static let endpoint = URL(string: "https://api.open-meteo.com/v1/forecast")!

    /// Coordinates rounded to two decimal places (about 1 km), the only location data that leaves the Mac.
    public static func approximate(_ degrees: Double) -> Double { (degrees * 100).rounded() / 100 + 0 }

    /// The forecast request: current temperature, weather code and day or night, and today's high, low, highest
    /// precipitation chance, sunrise and sunset, in the location's time zone. Always Celsius; display converts.
    public static func request(latitude: Double, longitude: Double) -> URL? {
        guard latitude.isFinite, longitude.isFinite, (-90...90).contains(latitude), (-180...180).contains(longitude),
              var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return nil }
        let format = FloatingPointFormatStyle<Double>(locale: Locale(identifier: "en_US_POSIX"))
            .precision(.fractionLength(2)).grouping(.never)
        parts.queryItems = [
            URLQueryItem(name: "latitude", value: approximate(latitude).formatted(format)),
            URLQueryItem(name: "longitude", value: approximate(longitude).formatted(format)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code,is_day"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min,precipitation_probability_max,sunrise,sunset"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "forecast_days", value: "1"),
        ]
        return parts.url
    }

    public enum Failure: Error, Equatable { case malformed }

    /// Decodes a forecast response. Times are local to the location and carry no offset, so they are placed with
    /// `utc_offset_seconds`. Coordinates in the response are ignored.
    public static func decode(_ data: Data, fetchedAt: Date) throws -> WeatherReport {
        let response: Response
        do { response = try JSONDecoder().decode(Response.self, from: data) } catch { throw Failure.malformed }
        guard response.current.temperature.isFinite else { throw Failure.malformed }
        let offset = response.offset ?? 0
        func instant(_ text: String?) -> Date? { text.flatMap { localTime($0, offset: offset) } }
        let daily = response.daily
        return WeatherReport(fetchedAt: fetchedAt, temperature: response.current.temperature, code: response.current.code,
                             isDay: (response.current.isDay ?? 1) != 0,
                             high: daily?.high?.first ?? nil, low: daily?.low?.first ?? nil,
                             precipitationChance: (daily?.precipitation?.first ?? nil).map { min(100, max(0, $0)) },
                             sunrise: instant(daily?.sunrise?.first ?? nil), sunset: instant(daily?.sunset?.first ?? nil),
                             timeZone: response.timeZone)
    }

    /// "2026-12-23T07:16" at a fixed UTC offset.
    static func localTime(_ text: String, offset: Int) -> Date? {
        let parts = text.split(separator: "T")
        guard parts.count == 2 else { return nil }
        let day = parts[0].split(separator: "-").compactMap { Int($0) }
        let time = parts[1].split(separator: ":").compactMap { Int($0) }
        guard day.count == 3, (2...3).contains(time.count), let zone = TimeZone(secondsFromGMT: offset) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: day[0], month: day[1], day: day[2], hour: time[0],
                                                  minute: time[1], second: time.count == 3 ? time[2] : 0))
    }

    private struct Response: Decodable {
        struct Current: Decodable {
            let temperature: Double
            let code: Int
            let isDay: Int?

            enum CodingKeys: String, CodingKey {
                case temperature = "temperature_2m", code = "weather_code", isDay = "is_day"
            }
        }

        struct Daily: Decodable {
            let high: [Double?]?
            let low: [Double?]?
            let precipitation: [Int?]?
            let sunrise: [String?]?
            let sunset: [String?]?

            enum CodingKeys: String, CodingKey {
                case high = "temperature_2m_max", low = "temperature_2m_min"
                case precipitation = "precipitation_probability_max", sunrise, sunset
            }
        }

        let current: Current
        let daily: Daily?
        let timeZone: String?
        let offset: Int?

        enum CodingKeys: String, CodingKey {
            case current, daily, timeZone = "timezone", offset = "utc_offset_seconds"
        }
    }
}

// MARK: Cadence

public enum WeatherCadence {
    /// At most one forecast request an hour, successful or not.
    public static let interval: TimeInterval = 3600
    /// Cached weather older than this is hidden rather than shown with its age.
    public static let maximumAge: TimeInterval = 6 * 3600
    /// Cached weather older than this shows when it was updated.
    public static let staleAge: TimeInterval = 75 * 60

    public static func isDue(lastAttempt: Date?, now: Date) -> Bool {
        guard let lastAttempt else { return true }
        // A clock set backwards doesn't block refresh until it catches up.
        return now.timeIntervalSince(lastAttempt) >= interval || lastAttempt > now.addingTimeInterval(60)
    }

    /// When the next request may go out.
    public static func nextAttempt(after lastAttempt: Date?, now: Date) -> Date {
        guard let lastAttempt, !isDue(lastAttempt: lastAttempt, now: now) else { return now }
        return lastAttempt.addingTimeInterval(interval)
    }

    public enum Freshness: Equatable, Sendable {
        case fresh
        /// Shown with "Updated 2 h ago".
        case stale(age: TimeInterval)
        /// Too old, or from a different day: hidden.
        case expired
    }

    /// Whether a cached report can be shown at `now`. A report from an earlier day in its own time zone is expired,
    /// since its high and low no longer describe today.
    public static func freshness(of report: WeatherReport, now: Date) -> Freshness {
        let age = now.timeIntervalSince(report.fetchedAt)
        guard age > -60, age < maximumAge else { return .expired }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = report.timeZone.flatMap(TimeZone.init(identifier:)) ?? .current
        guard calendar.isDate(report.fetchedAt, inSameDayAs: now) else { return .expired }
        return age >= staleAge ? .stale(age: age) : .fresh
    }

    /// "Updated 2 h ago" or "Updated 50 min ago".
    public static func ageLabel(_ age: TimeInterval) -> String {
        let minutes = max(1, Int(age / 60))
        return minutes < 60 ? "Updated \(minutes) min ago" : "Updated \(minutes / 60) h ago"
    }
}
