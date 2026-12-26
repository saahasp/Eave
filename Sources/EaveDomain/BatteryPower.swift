import Foundation

// System and utilities pack (Eave 2.6). Charging power for the System module and the battery activity: the watts
// going into or out of the battery, the charger's rating, and the time to full or empty. The readings come from
// SystemStats.swift and NotchSystemActivities.swift; this is the math and the text.
//
// Sources, in order of preference:
// - `IOPSCopyExternalPowerAdapterDetails` → `kIOPSPowerAdapterWattsKey`: the charger's rating. Public and documented.
// - `IOPSGetPowerSourceDescription` → `kIOPSCurrentKey` (mA) and `kIOPSVoltageKey` (mV). Public and documented, but
//   macOS often leaves them at 0 or out.
// - The `AppleSmartBattery` IORegistry entry: `Amperage` (mA, signed) and `Voltage` (mV), and
//   `PowerTelemetryData.SystemPowerIn` (mW). Read with public IOKit calls, but the keys are undocumented, so every one is
//   optional: a missing, zero or implausible value is left out and the text falls back to what's known.

/// Power flowing through the battery and the charger, as far as macOS reports it.
public struct BatteryPower: Equatable, Sendable {
    /// Watts into the battery while charging (positive) or out of it while discharging (negative). Nil when unknown.
    public var batteryWatts: Double?
    /// Watts the Mac draws from the charger, when reported.
    public var systemInputWatts: Double?
    /// The connected charger's rating in watts.
    public var adapterWatts: Int?

    public init(batteryWatts: Double? = nil, systemInputWatts: Double? = nil, adapterWatts: Int? = nil) {
        self.batteryWatts = batteryWatts
        self.systemInputWatts = systemInputWatts
        self.adapterWatts = adapterWatts
    }

    /// No battery current or adapter is ever more than this. Anything larger is a misread or an unsigned wrap.
    static let maximumMilliamps: Int64 = 20_000
    static let maximumMillivolts: Int64 = 30_000
    static let maximumMilliwatts: Int64 = 300_000

    /// Builds a reading from raw values, any of which may be missing. `amperage` is signed milliamps (negative while
    /// discharging), `voltage` millivolts, `systemPowerIn` milliwatts and `adapterWatts` the charger's rating. Values
    /// that IOKit returns as unsigned 64-bit two's complement are accepted through `Int64(bitPattern:)` by the caller.
    /// Nil when nothing usable remains.
    public init?(amperage: Int64?, voltage: Int64?, systemPowerIn: Int64?, adapterWatts: Int?) {
        var battery: Double?
        if let amperage, let voltage, amperage != 0, abs(amperage) <= Self.maximumMilliamps,
           voltage > 0, voltage <= Self.maximumMillivolts {
            battery = Double(amperage) * Double(voltage) / 1_000_000
        }
        var input: Double?
        if let systemPowerIn, systemPowerIn > 0, systemPowerIn <= Self.maximumMilliwatts {
            input = Double(systemPowerIn) / 1_000
        }
        let adapter = adapterWatts.flatMap { $0 > 0 && $0 <= 300 ? $0 : nil }
        guard battery != nil || input != nil || adapter != nil else { return nil }
        batteryWatts = battery
        systemInputWatts = input
        self.adapterWatts = adapter
    }

    /// "42 W": whole watts at 10 and above, one decimal below. Nil under 0.05 W.
    public static func watts(_ value: Double) -> String? {
        let magnitude = abs(value)
        guard magnitude >= 0.05 else { return nil }
        if magnitude >= 9.95 { return "\(Int(magnitude.rounded())) W" }
        let tenths = Int((magnitude * 10).rounded())
        return tenths % 10 == 0 ? "\(tenths / 10) W" : "\(tenths / 10).\(tenths % 10) W"
    }

    /// The power line for a battery state: "Charging at 42 W", "Using 9.5 W", "65 W charger", or nil.
    public func summary(charging: Bool, onBattery: Bool) -> String? {
        if charging, let batteryWatts, batteryWatts > 0, let text = Self.watts(batteryWatts) {
            return "Charging at \(text)"
        }
        if onBattery, let batteryWatts, batteryWatts < 0, let text = Self.watts(batteryWatts) {
            return "Using \(text)"
        }
        if !onBattery {
            if let adapterWatts { return "\(adapterWatts) W charger" }
            if let systemInputWatts, let text = Self.watts(systemInputWatts) { return "Drawing \(text)" }
        }
        return nil
    }
}

/// The time to full or empty, as IOPowerSources reports it, in minutes. macOS uses -1 (and the smart battery 65535)
/// for "still estimating".
public enum BatteryTime {
    /// A plausible remaining time, or nil for "still estimating" and other sentinels. More than 24 hours is a sentinel.
    public static func minutes(_ raw: Int?) -> Int? {
        guard let raw, raw > 0, raw < 24 * 60 else { return nil }
        return raw
    }

    /// "1 h 10 min to full" or "4 h 5 min left", or nil.
    public static func phrase(minutes: Int?, charging: Bool, onBattery: Bool) -> String? {
        guard let minutes = Self.minutes(minutes) else { return nil }
        if charging { return "\(SystemFormat.duration(minutes: minutes)) to full" }
        if onBattery { return "\(SystemFormat.duration(minutes: minutes)) left" }
        return nil
    }
}
