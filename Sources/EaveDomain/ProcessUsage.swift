import Foundation

// System and utilities pack (Eave 2.6). The System module's top processes: which processes used the most CPU between
// two readings and which hold the most memory. The readings come from SystemStats.swift (`sysctl(KERN_PROC_ALL)` for
// the process list and `proc_pidinfo(PROC_PIDTASKINFO)` per process, both public and both allowed in the App Sandbox
// for the person's own processes); this is the ranking math.

/// One process at one moment.
public struct ProcessReading: Equatable, Sendable {
    /// The process ID with its start time, so a reused PID never compares against a different process.
    public struct Key: Hashable, Sendable {
        public var pid: Int32
        /// Microseconds since 1970 from `kp_proc.p_starttime`. Zero when unknown.
        public var started: UInt64

        public init(pid: Int32, started: UInt64) {
            self.pid = pid
            self.started = started
        }
    }

    public var key: Key
    public var name: String
    /// User plus system CPU time, in nanoseconds, since the process started.
    public var cpuNanoseconds: UInt64
    /// Resident memory in bytes.
    public var residentBytes: UInt64

    public init(pid: Int32, started: UInt64, name: String, cpuNanoseconds: UInt64, residentBytes: UInt64) {
        key = Key(pid: pid, started: started)
        self.name = name
        self.cpuNanoseconds = cpuNanoseconds
        self.residentBytes = residentBytes
    }
}

/// One row of the top-processes list.
public struct ProcessUsage: Equatable, Identifiable, Sendable {
    public var id: ProcessReading.Key
    public var name: String
    /// CPU time over wall time since the previous reading: 1 is one full core, as Activity Monitor counts it.
    public var cpu: Double
    public var residentBytes: UInt64

    public init(id: ProcessReading.Key, name: String, cpu: Double, residentBytes: UInt64) {
        self.id = id
        self.name = name
        self.cpu = cpu
        self.residentBytes = residentBytes
    }
}

public enum TopProcesses {
    public static let defaultLimit = 5

    /// The processes that used the most CPU between `previous` and `current`, `interval` seconds apart, busiest
    /// first. Processes that weren't in the previous reading (new, or a reused PID) are left out this time, as are
    /// those that used nothing. Empty when `interval` isn't positive or there is no previous reading.
    public static func byCPU(previous: [ProcessReading.Key: UInt64], current: [ProcessReading], interval: TimeInterval,
                             limit: Int = defaultLimit) -> [ProcessUsage] {
        guard interval > 0, !previous.isEmpty, limit > 0 else { return [] }
        let wall = interval * 1_000_000_000
        let rows = current.compactMap { sample -> ProcessUsage? in
            guard let before = previous[sample.key], sample.cpuNanoseconds > before else { return nil }
            let share = Double(sample.cpuNanoseconds - before) / wall
            guard share >= 0.001 else { return nil }
            return ProcessUsage(id: sample.key, name: sample.name, cpu: share, residentBytes: sample.residentBytes)
        }
        return Array(rows.sorted { lhs, rhs in
            lhs.cpu != rhs.cpu ? lhs.cpu > rhs.cpu : lhs.id.pid < rhs.id.pid
        }.prefix(limit))
    }

    /// The processes holding the most resident memory, largest first.
    public static func byMemory(_ current: [ProcessReading], limit: Int = defaultLimit) -> [ProcessUsage] {
        guard limit > 0 else { return [] }
        return current.filter { $0.residentBytes > 0 }
            .sorted { lhs, rhs in
                lhs.residentBytes != rhs.residentBytes ? lhs.residentBytes > rhs.residentBytes : lhs.key.pid < rhs.key.pid
            }
            .prefix(limit)
            .map { ProcessUsage(id: $0.key, name: $0.name, cpu: 0, residentBytes: $0.residentBytes) }
    }

    /// The CPU baseline for the next reading.
    public static func baseline(_ current: [ProcessReading]) -> [ProcessReading.Key: UInt64] {
        Dictionary(current.map { ($0.key, $0.cpuNanoseconds) }, uniquingKeysWith: { first, _ in first })
    }

    /// Mach absolute-time units to nanoseconds with a `mach_timebase_info` ratio, without overflowing for long-lived
    /// processes. Apple silicon reports `proc_taskinfo` CPU times in these units (125/3); Intel reports nanoseconds (1/1).
    public static func nanoseconds(_ ticks: UInt64, numer: UInt32, denom: UInt32) -> UInt64 {
        guard denom > 0, numer != denom else { return ticks }
        let (high, low) = ticks.multipliedFullWidth(by: UInt64(numer))
        guard high < UInt64(denom) else { return UInt64.max }
        return UInt64(denom).dividingFullWidth((high: high, low: low)).quotient
    }

    /// "23%" of one core, "140%" for more than one; "<1%" for a trace.
    public static func percent(_ cpu: Double) -> String {
        let value = Int((cpu * 100).rounded())
        return value < 1 ? "<1%" : "\(value)%"
    }
}
