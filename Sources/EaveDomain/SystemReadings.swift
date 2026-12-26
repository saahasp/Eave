import Foundation

// Media and system stream (Eave 2.6 · Notch Platform). The pure math behind the System module: counter deltas,
// rates, the sample history and the text it shows. The readings themselves come from SystemStats.swift.

/// A fixed-capacity history that keeps the newest `capacity` values, oldest first.
public struct SampleRing<Element: Sendable>: Sendable {
    public let capacity: Int
    private var storage: [Element] = []
    /// The index of the oldest value once the storage is full.
    private var head = 0

    public init(capacity: Int = 60) {
        precondition(capacity > 0, "A ring needs room for at least one value.")
        self.capacity = capacity
        storage.reserveCapacity(capacity)
    }

    public var count: Int { storage.count }
    public var isEmpty: Bool { storage.isEmpty }
    public var last: Element? { storage.isEmpty ? nil : storage[(head + storage.count - 1) % storage.count] }

    public mutating func append(_ value: Element) {
        if storage.count < capacity {
            storage.append(value)
        } else {
            storage[head] = value
            head = (head + 1) % capacity
        }
    }

    public mutating func removeAll() {
        storage.removeAll(keepingCapacity: true)
        head = 0
    }

    /// Oldest first.
    public var values: [Element] {
        guard head > 0 else { return storage }
        return Array(storage[head...] + storage[..<head])
    }
}

/// One processor's cumulative tick counters, as `host_processor_info` reports them. They are 32-bit and wrap.
public struct CPUTicks: Equatable, Sendable {
    public var user: UInt32
    public var system: UInt32
    public var idle: UInt32
    public var nice: UInt32

    public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }
}

public enum CPUUsage {
    /// The busy fraction (0...1) across every processor between two readings, or nil when there's nothing to compare:
    /// the first reading, a change in processor count, or no ticks elapsed. Each counter's delta is taken modulo 2³²,
    /// so a counter that wrapped between readings still counts correctly.
    public static func usage(from previous: [CPUTicks], to current: [CPUTicks]) -> Double? {
        guard !previous.isEmpty, previous.count == current.count else { return nil }
        var busy: UInt64 = 0
        var total: UInt64 = 0
        for (old, new) in zip(previous, current) {
            let used = UInt64(new.user &- old.user) + UInt64(new.system &- old.system) + UInt64(new.nice &- old.nice)
            busy += used
            total += used + UInt64(new.idle &- old.idle)
        }
        guard total > 0 else { return nil }
        return min(1, max(0, Double(busy) / Double(total)))
    }
}

/// One network interface's cumulative byte counters from `getifaddrs` (`if_data`), which are 32-bit and wrap.
public struct InterfaceBytes: Equatable, Sendable {
    public var received: UInt32
    public var sent: UInt32

    public init(received: UInt32, sent: UInt32) {
        self.received = received
        self.sent = sent
    }
}

public struct NetworkRate: Equatable, Sendable {
    /// Bytes per second.
    public var down: Double
    public var up: Double

    public init(down: Double, up: Double) {
        self.down = down
        self.up = up
    }

    public static let zero = NetworkRate(down: 0, up: 0)

    /// A delta this large in one interval is a counter reset (an interface that went down and came back), not a wrap.
    /// It would take more than 8 Gbit/s for two seconds to reach it legitimately.
    static let resetThreshold: UInt32 = 1 << 31

    /// The byte delta between two 32-bit counter readings, allowing one wrap. Nil for a reset.
    public static func delta(from old: UInt32, to new: UInt32) -> UInt32? {
        let delta = new &- old
        return delta >= resetThreshold ? nil : delta
    }

    /// The combined rate across interfaces present in both readings, keyed by interface name. Interfaces that
    /// appeared, disappeared or reset since the last reading contribute nothing this time. Nil when `interval` isn't
    /// positive or nothing can be compared.
    public static func rate(from previous: [String: InterfaceBytes], to current: [String: InterfaceBytes],
                            interval: TimeInterval) -> NetworkRate? {
        guard interval > 0, !previous.isEmpty else { return nil }
        var down: UInt64 = 0
        var up: UInt64 = 0
        var compared = false
        for (name, new) in current {
            guard let old = previous[name] else { continue }
            compared = true
            down += UInt64(delta(from: old.received, to: new.received) ?? 0)
            up += UInt64(delta(from: old.sent, to: new.sent) ?? 0)
        }
        guard compared else { return nil }
        return NetworkRate(down: Double(down) / interval, up: Double(up) / interval)
    }
}

/// The memory pressure levels `DISPATCH_SOURCE_TYPE_MEMORYPRESSURE` and `kern.memorystatus_vm_pressure_level` report.
public enum MemoryPressure: String, Sendable, CaseIterable {
    case normal = "Normal"
    case warning = "Elevated"
    case critical = "Critical"

    /// From `kern.memorystatus_vm_pressure_level`: 1 normal, 2 warning, 4 critical.
    public init?(sysctlLevel: Int32) {
        switch sysctlLevel {
        case 1: self = .normal
        case 2: self = .warning
        case 4: self = .critical
        default: return nil
        }
    }
}

/// The battery as IOPowerSources describes it.
public struct BatteryReading: Equatable, Sendable {
    public enum Source: Equatable, Sendable { case battery, power }

    /// 0...100.
    public var percent: Int
    public var charging: Bool
    public var source: Source
    /// Minutes, while discharging or charging. Nil while the system is still estimating.
    public var minutesRemaining: Int?
    /// IOPowerSources' public health summary ("Good", "Fair", "Poor"), when it provides one.
    public var health: String?
    /// IOPowerSources' public health condition ("Check Battery" and similar), when there is one.
    public var condition: String?
    /// Watts into or out of the battery and the charger's rating, as far as macOS reports them (BatteryPower.swift).
    public var power: BatteryPower?

    public init(percent: Int, charging: Bool, source: Source, minutesRemaining: Int? = nil, health: String? = nil,
                condition: String? = nil, power: BatteryPower? = nil) {
        self.percent = percent
        self.charging = charging
        self.source = source
        self.minutesRemaining = minutesRemaining
        self.health = health
        self.condition = condition
        self.power = power
    }

    /// "Charging at 42 W", "Using 9.5 W", "65 W charger", or nil when macOS reports no power figures.
    public var powerSummary: String? {
        power?.summary(charging: charging, onBattery: source == .battery)
    }

    /// Builds a reading from IOPowerSources values. `current` and `maximum` are capacities; time values are minutes,
    /// where IOPowerSources uses -1 for "still estimating".
    public init?(current: Int?, maximum: Int?, charging: Bool, onBattery: Bool, timeToEmpty: Int?, timeToFull: Int?,
                 health: String?, condition: String?, power: BatteryPower? = nil) {
        guard let current, let maximum, maximum > 0 else { return nil }
        self.power = power
        percent = min(100, max(0, Int((Double(current) / Double(maximum) * 100).rounded())))
        self.charging = charging
        source = onBattery ? .battery : .power
        let minutes = onBattery ? timeToEmpty : (charging ? timeToFull : nil)
        minutesRemaining = BatteryTime.minutes(minutes)
        self.health = health.flatMap { $0.isEmpty ? nil : $0 }
        self.condition = condition.flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// The text the System module and its compact activity show. Units are decimal, like Finder and Activity Monitor.
public enum SystemFormat {
    public static func percent(_ fraction: Double) -> String {
        "\(Int((min(1, max(0, fraction)) * 100).rounded()))%"
    }

    /// "0 KB/s", "850 KB/s", "1.2 MB/s", "12 MB/s", "1.1 GB/s".
    public static func rate(_ bytesPerSecond: Double) -> String {
        bytes(bytesPerSecond, minimumUnit: 1) + "/s"
    }

    /// A short rate for the closed tab: "850K", "1.2M".
    public static func compactRate(_ bytesPerSecond: Double) -> String {
        let (value, unit) = scaled(max(0, bytesPerSecond), minimumUnit: 1)
        return number(value) + String(unit.prefix(1))
    }

    /// "512 MB", "9.8 GB", "1.2 TB".
    public static func bytes(_ count: Double, minimumUnit: Int = 2) -> String {
        let (value, unit) = scaled(max(0, count), minimumUnit: minimumUnit)
        return "\(number(value)) \(unit)"
    }

    /// "9.8 of 16 GB" when both share a unit, otherwise "850 MB of 16 GB".
    public static func used(_ used: Double, of total: Double) -> String {
        let (totalValue, totalUnit) = scaled(total, minimumUnit: 2)
        let (usedValue, usedUnit) = scaled(used, minimumUnit: 2)
        if usedUnit == totalUnit { return "\(number(usedValue)) of \(number(totalValue)) \(totalUnit)" }
        return "\(number(usedValue)) \(usedUnit) of \(number(totalValue)) \(totalUnit)"
    }

    /// "45 min", "2 h 5 min", "2 h".
    public static func duration(minutes: Int) -> String {
        let hours = minutes / 60
        let rest = minutes % 60
        switch (hours, rest) {
        case (0, _): return "\(rest) min"
        case (_, 0): return "\(hours) h"
        default: return "\(hours) h \(rest) min"
        }
    }

    /// The System module's line under the battery percentage: "4 h 5 min left" on battery, "1 h 10 min to full" while
    /// charging, "Calculating…" while macOS is still estimating on battery, otherwise the state.
    public static func batteryTime(_ reading: BatteryReading) -> String {
        let phrase = BatteryTime.phrase(minutes: reading.minutesRemaining, charging: reading.charging,
                                        onBattery: reading.source == .battery)
        switch reading.source {
        case .battery: return phrase ?? "Calculating…"
        case .power where reading.charging: return phrase ?? "Charging"
        case .power: return reading.percent >= 99 ? "Charged" : "Not charging"
        }
    }

    /// The battery's status line: "Charging, 1 h 10 min to full", "On battery, 4 h 5 min left", "Charged".
    public static func battery(_ reading: BatteryReading) -> String {
        switch reading.source {
        case .battery:
            return reading.minutesRemaining.map { "On battery, \(duration(minutes: $0)) left" } ?? "On battery"
        case .power where reading.charging:
            return reading.minutesRemaining.map { "Charging, \(duration(minutes: $0)) to full" } ?? "Charging"
        case .power:
            return reading.percent >= 99 ? "Charged" : "On power, not charging"
        }
    }

    /// The thermal state names Apple uses in `ProcessInfo.ThermalState`, as plain words.
    public static func thermal(_ rawValue: Int) -> String {
        switch rawValue {
        case 0: "Normal"
        case 1: "Fair"
        case 2: "Serious"
        case 3: "Critical"
        default: "Unknown"
        }
    }

    private static let units = ["B", "KB", "MB", "GB", "TB", "PB"]

    /// Scales by 1000 until under 1000, never below `minimumUnit` (an index into `units`).
    private static func scaled(_ count: Double, minimumUnit: Int) -> (Double, String) {
        var value = count
        var index = 0
        while index < minimumUnit, index < units.count - 1 {
            value /= 1000
            index += 1
        }
        // Round first, so 999.96 KB reads 1 MB rather than "1000 KB".
        while (value * 10).rounded() / 10 >= 1000, index < units.count - 1 {
            value /= 1000
            index += 1
        }
        return (value, units[index])
    }

    /// One decimal below 10, whole numbers above: "1.2", "12", "850". "0.0" reads "0".
    private static func number(_ value: Double) -> String {
        if value < 9.95 {
            let tenths = Int((value * 10).rounded())
            return tenths % 10 == 0 ? "\(tenths / 10)" : "\(tenths / 10).\(tenths % 10)"
        }
        return "\(Int(value.rounded()))"
    }
}
