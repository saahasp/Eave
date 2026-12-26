import AppKit
import Darwin
import Foundation
import IOKit
import IOKit.ps
import EaveDomain
import Observation
import SwiftUI

// Owner: media and system stream (Eave 2.6 · Notch Platform). System readings for the System module and the
// compact-stats activity, the stream's preferences and settings section, and the closed-tab media activity provider.
// The math is in EaveDomain/SystemReadings.swift.

/// One set of raw readings. Every source is public and needs no permission.
protocol SystemProbe: Sendable {
    /// `host_processor_info(PROCESSOR_CPU_LOAD_INFO)`, one entry per processor.
    func cpuTicks() -> [CPUTicks]
    /// App, wired and compressed memory in bytes, as Activity Monitor's "Memory Used" counts it (`host_statistics64`).
    func memoryUsed() -> Double?
    func memoryTotal() -> Double
    /// `kern.memorystatus_vm_pressure_level`, when readable.
    func memoryPressure() -> MemoryPressure?
    /// `getifaddrs` link-layer byte counters for interfaces that are up, excluding loopback and tunnels.
    func interfaces() -> [String: InterfaceBytes]
    /// The startup volume's free space for important use, and its size, in bytes.
    func disk() -> (free: Double, total: Double)?
    /// The internal battery from IOPowerSources. Nil on a Mac without one.
    func battery() -> BatteryReading?
    /// `ProcessInfo.thermalState`'s raw value.
    func thermalState() -> Int
    /// The person's processes: `sysctl(KERN_PROC_ALL)` for the list and `proc_pidinfo(PROC_PIDTASKINFO)` for each.
    /// Other users' and system processes are left out, as the App Sandbox and permissions require.
    func processes() -> [ProcessReading]
}

struct LiveSystemProbe: SystemProbe {
    private let host = mach_host_self()

    func cpuTicks() -> [CPUTicks] {
        var processors: natural_t = 0
        var info: processor_info_array_t?
        var count: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &processors, &info, &count) == KERN_SUCCESS,
              let info else { return [] }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                          vm_size_t(Int(count) * MemoryLayout<integer_t>.stride))
        }
        let states = Int(CPU_STATE_MAX)
        return (0..<Int(processors)).map { index in
            let base = index * states
            func ticks(_ state: Int32) -> UInt32 { UInt32(bitPattern: info[base + Int(state)]) }
            return CPUTicks(user: ticks(CPU_STATE_USER), system: ticks(CPU_STATE_SYSTEM), idle: ticks(CPU_STATE_IDLE),
                            nice: ticks(CPU_STATE_NICE))
        }
    }

    func memoryUsed() -> Double? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        var pageSize: vm_size_t = 0
        guard result == KERN_SUCCESS, host_page_size(host, &pageSize) == KERN_SUCCESS else { return nil }
        let app = UInt64(stats.internal_page_count) - min(UInt64(stats.internal_page_count), UInt64(stats.purgeable_count))
        let pages = app + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
        return Double(pages) * Double(pageSize)
    }

    func memoryTotal() -> Double { Double(ProcessInfo.processInfo.physicalMemory) }

    func memoryPressure() -> MemoryPressure? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return nil }
        return MemoryPressure(sysctlLevel: level)
    }

    func interfaces() -> [String: InterfaceBytes] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [:] }
        defer { freeifaddrs(head) }
        var result: [String: InterfaceBytes] = [:]
        var cursor = head
        while let entry = cursor?.pointee {
            cursor = entry.ifa_next
            let flags = Int32(entry.ifa_flags)
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let data = entry.ifa_data else { continue }
            let name = String(cString: entry.ifa_name)
            // A VPN tunnel carries the same bytes as the physical interface under it; count them once.
            guard !name.hasPrefix("utun"), !name.hasPrefix("ipsec") else { continue }
            let counters = data.assumingMemoryBound(to: if_data.self).pointee
            result[name] = InterfaceBytes(received: counters.ifi_ibytes, sent: counters.ifi_obytes)
        }
        return result
    }

    func disk() -> (free: Double, total: Double)? {
        var root = URL(filePath: "/")
        root.removeAllCachedResourceValues()
        guard let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                              .volumeTotalCapacityKey]),
              let free = values.volumeAvailableCapacityForImportantUsage, let total = values.volumeTotalCapacity,
              total > 0 else { return nil }
        return (Double(free), Double(total))
    }

    func battery() -> BatteryReading? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            return BatteryReading(
                current: description[kIOPSCurrentCapacityKey] as? Int,
                maximum: description[kIOPSMaxCapacityKey] as? Int,
                charging: description[kIOPSIsChargingKey] as? Bool ?? false,
                onBattery: description[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue,
                timeToEmpty: description[kIOPSTimeToEmptyKey] as? Int,
                timeToFull: description[kIOPSTimeToFullChargeKey] as? Int,
                health: description[kIOPSBatteryHealthKey] as? String,
                condition: description[kIOPSBatteryHealthConditionKey] as? String,
                power: BatteryPowerProbe.read(description: description)
            )
        }
        return nil
    }

    func thermalState() -> Int { ProcessInfo.processInfo.thermalState.rawValue }

    func processes() -> [ProcessReading] { ProcessProbe.read() }
}

/// Charging power, from public IOPowerSources keys first and the `AppleSmartBattery` registry entry second. The
/// registry keys are undocumented, so each is optional and a Mac that lacks them just shows less (BatteryPower.swift).
enum BatteryPowerProbe {
    static func read(description: [String: Any]) -> BatteryPower? {
        let adapter = (IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any])?[kIOPSPowerAdapterWattsKey]
        let adapterWatts = (adapter as? NSNumber)?.intValue
        // Public, documented keys; macOS often leaves Current at 0.
        var amperage = (description[kIOPSCurrentKey] as? NSNumber)?.int64Value
        var voltage = (description[kIOPSVoltageKey] as? NSNumber)?.int64Value
        var systemPowerIn: Int64?
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != IO_OBJECT_NULL {
            defer { IOObjectRelease(service) }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            /// Some Macs report signed values as unsigned 64-bit; the bit pattern recovers the sign.
            func signed(_ value: Any?) -> Int64? {
                guard let number = value as? NSNumber else { return nil }
                return Int64(bitPattern: number.uint64Value)
            }
            if amperage == nil || amperage == 0, let registry = signed(property("Amperage")) { amperage = registry }
            if voltage == nil || voltage == 0, let registry = signed(property("Voltage")) { voltage = registry }
            if let telemetry = property("PowerTelemetryData") as? [String: Any] {
                systemPowerIn = signed(telemetry["SystemPowerIn"])
            }
        }
        return BatteryPower(amperage: amperage, voltage: voltage, systemPowerIn: systemPowerIn, adapterWatts: adapterWatts)
    }
}

/// The person's processes with their CPU time and resident memory. `proc_listpids` is denied in the App Sandbox, so
/// the list comes from `sysctl(KERN_PROC_ALL)`; `proc_pidinfo` answers only for processes this user may inspect.
enum ProcessProbe {
    private static let timebase: (numer: UInt32, denom: UInt32) = {
        var info = mach_timebase_info()
        guard mach_timebase_info(&info) == KERN_SUCCESS, info.denom > 0 else { return (1, 1) }
        return (info.numer, info.denom)
    }()

    static func read() -> [ProcessReading] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        let stride = MemoryLayout<kinfo_proc>.stride
        // Room for processes that start between the two calls.
        let capacity = size / stride + 64
        var list = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
        size = capacity * stride
        guard sysctl(&mib, 3, &list, &size, nil, 0) == 0 else { return [] }
        let count = min(capacity, size / stride)
        let infoSize = Int32(MemoryLayout<proc_taskinfo>.size)
        let (numer, denom) = timebase
        var name = [CChar](repeating: 0, count: 256)
        var result: [ProcessReading] = []
        result.reserveCapacity(count)
        for entry in list.prefix(count) {
            let pid = entry.kp_proc.p_pid
            guard pid > 0 else { continue }
            var info = proc_taskinfo()
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, infoSize) == infoSize else { continue }
            let start = entry.kp_proc.p_un.__p_starttime
            let started = UInt64(max(0, start.tv_sec)) * 1_000_000 + UInt64(max(0, start.tv_usec))
            let label: String
            let length = proc_name(pid, &name, UInt32(name.count))
            if length > 0 {
                label = String(decoding: name.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            } else {
                label = withUnsafeBytes(of: entry.kp_proc.p_comm) { bytes in
                    String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
                }
            }
            let ticks = info.pti_total_user &+ info.pti_total_system
            result.append(ProcessReading(pid: pid, started: started, name: label,
                                        cpuNanoseconds: TopProcesses.nanoseconds(ticks, numer: numer, denom: denom),
                                        residentBytes: info.pti_resident_size))
        }
        return result
    }
}

/// The reading the optional compact-stats activity shows on the closed tab.
enum NotchCompactStat: String, CaseIterable, Identifiable {
    case off, cpu, network
    var id: Self { self }

    var title: String {
        switch self {
        case .off: "Off"
        case .cpu: "CPU use"
        case .network: "Network speed"
        }
    }
}

/// System readings for the System module and the compact-stats activity. Created by `NotchController`; reach it as
/// `controller.systemStats`. It samples every 2 s only while the System module is on screen, every 5 s while the
/// compact-stats activity is enabled, and not at all otherwise or while the displays sleep. It also turns the music
/// service's now-playing reads on and off with the activity setting, since this is the stream's one service.
@Observable @MainActor
final class SystemStats: NotchService {
    static let historyLength = 60
    static let moduleInterval: Duration = .seconds(2)
    static let compactInterval: Duration = .seconds(5)

    private(set) var cpu: Double?
    private(set) var memoryUsed: Double?
    private(set) var memoryTotal: Double?
    private(set) var pressure: MemoryPressure = .normal
    private(set) var network: NetworkRate?
    private(set) var disk: (free: Double, total: Double)?
    private(set) var battery: BatteryReading?
    private(set) var thermal = 0
    private(set) var cpuHistory = SampleRing<Double>(capacity: historyLength)
    private(set) var memoryHistory = SampleRing<Double>(capacity: historyLength)
    private(set) var downHistory = SampleRing<Double>(capacity: historyLength)
    private(set) var upHistory = SampleRing<Double>(capacity: historyLength)
    /// The five busiest and five largest processes, read only while the module's Processes view is on screen.
    private(set) var topCPU: [ProcessUsage] = []
    private(set) var topMemory: [ProcessUsage] = []
    /// False until the second process reading, which the CPU ranking needs.
    private(set) var processesMeasured = false
    /// A coarse description of the compact reading for VoiceOver and the activity, changed only when it moves a
    /// step, so the closed tab doesn't rebuild on every sample. The digits themselves are live content.
    private(set) var compactLabel: String?
    /// When the compact reading was turned on: the activity's stable `updated` date.
    private(set) var compactSince = Date.distantPast

    @ObservationIgnored private let probe: any SystemProbe
    @ObservationIgnored private let settings: NotchPreferences
    @ObservationIgnored private let music: NotchMusic
    @ObservationIgnored private let presentation: NotchPresentation
    @ObservationIgnored private var running = false
    @ObservationIgnored private var asleep = false
    @ObservationIgnored private var moduleViews = 0
    @ObservationIgnored private var processViews = 0
    /// Render gallery only: open the module on its Processes view.
    @ObservationIgnored var galleryShowsProcesses = false
    @ObservationIgnored private var previousProcesses: [ProcessReading.Key: UInt64] = [:]
    @ObservationIgnored private var previousProcessReading: ContinuousClock.Instant?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var interval: Duration?
    @ObservationIgnored private var samples = 0
    @ObservationIgnored private var previousTicks: [CPUTicks] = []
    @ObservationIgnored private var previousInterfaces: [String: InterfaceBytes] = [:]
    @ObservationIgnored private var previousSample: ContinuousClock.Instant?
    @ObservationIgnored private var pressureSource: (any DispatchSourceMemoryPressure)?
    @ObservationIgnored private var workspaceObservers: [any NSObjectProtocol] = []

    /// No side effects: the notch may never start (gallery renders). Tests inject `probe`.
    init(context: NotchContext, probe: any SystemProbe = LiveSystemProbe()) {
        settings = context.settings
        music = context.music
        presentation = context.presentation
        self.probe = probe
    }

    var preferences: NotchMediaSystemPreferences { settings.mediaSystem }
    /// Settings → Notch → Animate changes, which the playing bars also follow.
    var animatesChanges: Bool { settings.animated }

    // MARK: Lifecycle

    func notchDidStart() {
        guard !running else { return }
        running = true
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            (NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.willSleepNotification, true),
            (NSWorkspace.screensDidWakeNotification, false), (NSWorkspace.didWakeNotification, false),
        ].map { name, sleeping in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.running else { return }
                    self.asleep = sleeping
                    self.update()
                }
            }
        }
        observePreferences()
        update()
    }

    func notchDidStop() {
        running = false
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        workspaceObservers.removeAll()
        update()
    }

    /// The System module's view calls these as it appears and disappears.
    func moduleAppeared() {
        moduleViews += 1
        if !running, cpu == nil { fillPreview() }
        update()
    }

    func moduleDisappeared() {
        moduleViews = max(0, moduleViews - 1)
        update()
    }

    /// The module's Processes view calls these. Processes are read at the module's 2-second cadence, only while
    /// that view is on screen.
    func processesAppeared() {
        processViews += 1
        if !running, topMemory.isEmpty { fillProcessPreview() }
    }

    func processesDisappeared() {
        processViews = max(0, processViews - 1)
        if processViews == 0 {
            previousProcesses = [:]
            previousProcessReading = nil
            processesMeasured = false
        }
    }

    private func observePreferences() {
        withObservationTracking {
            _ = (settings.enabled, preferences.nowPlaying, preferences.compactStat, settings.player, settings.modules,
                 presentation.compactTabVisible)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.running else { return }
                self.update()
                self.observePreferences()
            }
        }
    }

    private func update() {
        // The notch controller always starts; with the notch turned off nothing here should run.
        let awake = running && !asleep && settings.enabled
        // The tab's now-playing and stat readouts poll only while the tab can be seen; an open module keeps its own.
        let tabVisible = presentation.compactTabVisible
        music.setAmbient(awake && tabVisible && preferences.nowPlaying && settings.modules.contains(.music), preferred: settings.player)
        let compact = preferences.compactStat != .off
        if compact, compactSince == .distantPast { compactSince = .now }
        if !compact, compactSince != .distantPast { compactSince = .distantPast }
        refreshCompactLabel()
        let wanted: Duration? = !awake ? nil
            : moduleViews > 0 ? Self.moduleInterval
            : compact && tabVisible ? Self.compactInterval : nil
        guard wanted != interval else { return }
        interval = wanted
        loop?.cancel()
        loop = nil
        guard let wanted else {
            stopPressureSource()
            previousProcesses = [:]
            previousProcessReading = nil
            previousTicks = []
            previousInterfaces = [:]
            previousSample = nil
            return
        }
        startPressureSource()
        // A quick second reading after a fresh baseline, so rates appear within a second of opening.
        let first: Duration = previousSample == nil ? .seconds(1) : wanted
        loop = Task { [weak self] in
            var next = first
            while !Task.isCancelled {
                await self?.sample()
                do { try await Task.sleep(for: next, tolerance: wanted / 4) } catch { return }
                next = wanted
            }
        }
    }

    // MARK: Sampling

    /// One probe pass, gathered off the main actor.
    private struct RawSample: Sendable {
        var at: ContinuousClock.Instant
        var ticks: [CPUTicks]?
        var interfaces: [String: InterfaceBytes]?
        var memoryUsed: Double?
        var memoryTotal: Double?
        var pressure: MemoryPressure?
        var disk: (free: Double, total: Double)?
        var battery: BatteryReading?
        var thermal: Int?
        var processes: [ProcessReading]?
    }

    /// Takes one reading. CPU and network need a previous reading, so the first one only sets the baseline. With only
    /// the compact activity on, it reads just the one counter the activity shows.
    func sample() async {
        let full = moduleViews > 0
        let wantsCPU = full || preferences.compactStat == .cpu
        let wantsNetwork = full || preferences.compactStat == .network
        let wantsDisk = full && (samples % 15 == 0 || disk == nil)
        let needsTotal = memoryTotal == nil
        let wantsProcesses = full && processViews > 0
        let probe = probe
        let raw = await Task.detached(priority: .utility) {
            RawSample(at: .now, ticks: wantsCPU ? probe.cpuTicks() : nil,
                      interfaces: wantsNetwork ? probe.interfaces() : nil,
                      memoryUsed: full ? probe.memoryUsed() : nil,
                      memoryTotal: full && needsTotal ? probe.memoryTotal() : nil,
                      pressure: full ? probe.memoryPressure() : nil,
                      // The volume changes slowly; read it every 30 s rather than every sample.
                      disk: wantsDisk ? probe.disk() : nil,
                      battery: full ? probe.battery() : nil,
                      thermal: full ? probe.thermalState() : nil,
                      processes: wantsProcesses ? probe.processes() : nil)
        }.value
        guard !Task.isCancelled, interval != nil else { return }
        apply(raw, full: full, disk: wantsDisk)
    }

    private func apply(_ raw: RawSample, full: Bool, disk readDisk: Bool) {
        if let ticks = raw.ticks {
            if let usage = CPUUsage.usage(from: previousTicks, to: ticks) {
                cpu = usage
                cpuHistory.append(usage)
            }
            previousTicks = ticks
        } else {
            previousTicks = []
        }
        if let interfaces = raw.interfaces {
            if let previousSample {
                let elapsed = raw.at - previousSample
                let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                if let rate = NetworkRate.rate(from: previousInterfaces, to: interfaces, interval: seconds) {
                    network = rate
                    downHistory.append(rate.down)
                    upHistory.append(rate.up)
                }
            }
            previousInterfaces = interfaces
        } else {
            previousInterfaces = [:]
        }
        previousSample = raw.at
        if full {
            if let total = raw.memoryTotal { memoryTotal = total }
            if let used = raw.memoryUsed {
                memoryUsed = used
                if let memoryTotal, memoryTotal > 0 { memoryHistory.append(min(1, used / memoryTotal)) }
            }
            if let level = raw.pressure, level != pressure { pressure = level }
            if readDisk { disk = raw.disk }
            if raw.battery != battery { battery = raw.battery }
            if let state = raw.thermal, state != thermal { thermal = state }
            if let processes = raw.processes { applyProcesses(processes, at: raw.at) }
            samples += 1
        }
        refreshCompactLabel()
    }

    private func applyProcesses(_ processes: [ProcessReading], at instant: ContinuousClock.Instant) {
        guard processViews > 0 else { return }
        if let previousProcessReading {
            let elapsed = instant - previousProcessReading
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            let busiest = Self.named(TopProcesses.byCPU(previous: previousProcesses, current: processes, interval: seconds))
            if busiest != topCPU { topCPU = busiest }
            processesMeasured = true
        }
        let largest = Self.named(TopProcesses.byMemory(processes))
        if largest != topMemory { topMemory = largest }
        previousProcesses = TopProcesses.baseline(processes)
        previousProcessReading = instant
    }

    /// An app's own name ("Google Chrome") instead of its truncated process name, for the ten rows shown.
    private static func named(_ rows: [ProcessUsage]) -> [ProcessUsage] {
        rows.map { row in
            var row = row
            if let app = NSRunningApplication(processIdentifier: row.id.pid), let name = app.localizedName, !name.isEmpty {
                row.name = name
            }
            return row
        }
    }

    private func refreshCompactLabel() {
        let label: String? = switch preferences.compactStat {
        case .off: nil
        case .cpu: cpu.map { "CPU use about \(Int(($0 * 10).rounded()) * 10) percent" }
        case .network: network.map { "Network about \(SystemFormat.rate(Self.roughly($0.down))) down" }
        }
        if label != compactLabel { compactLabel = label }
    }

    /// One significant figure, so the label changes in steps rather than on every sample.
    static func roughly(_ value: Double) -> Double {
        guard value >= 1 else { return 0 }
        let scale = pow(10, floor(log10(value)))
        return (value / scale).rounded() * scale
    }

    private func startPressureSource() {
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let source = self.pressureSource else { return }
                let event = source.data
                self.pressure = event.contains(.critical) ? .critical : event.contains(.warning) ? .warning : .normal
            }
        }
        pressureSource = source
        source.activate()
    }

    private func stopPressureSource() {
        pressureSource?.cancel()
        pressureSource = nil
    }

    /// Synthetic readings for gallery renders, which never start the notch. Never used once the notch runs.
    private func fillPreview() {
        let wave = (0..<Self.historyLength).map { Double($0) }
        for step in wave {
            cpuHistory.append(0.18 + 0.12 * sin(step / 5) + (step.truncatingRemainder(dividingBy: 7) == 0 ? 0.2 : 0))
            memoryHistory.append(0.55 + 0.03 * sin(step / 11))
            downHistory.append(max(0, 1_200_000 + 900_000 * sin(step / 4)))
            upHistory.append(max(0, 90_000 + 60_000 * cos(step / 6)))
        }
        cpu = cpuHistory.last
        memoryTotal = 16_000_000_000
        memoryUsed = 9_100_000_000
        network = NetworkRate(down: downHistory.last ?? 0, up: upHistory.last ?? 0)
        disk = (free: 245_300_000_000, total: 494_400_000_000)
        battery = BatteryReading(percent: 82, charging: false, source: .battery, minutesRemaining: 320, health: "Good",
                                 power: BatteryPower(batteryWatts: -9.4))
    }

    /// Synthetic processes for gallery renders.
    private func fillProcessPreview() {
        func row(_ pid: Int32, _ name: String, cpu: Double, memory: UInt64) -> ProcessUsage {
            ProcessUsage(id: .init(pid: pid, started: 0), name: name, cpu: cpu, residentBytes: memory)
        }
        topCPU = [row(101, "Xcode", cpu: 0.62, memory: 0), row(102, "swift-frontend", cpu: 0.48, memory: 0),
                  row(103, "Safari", cpu: 0.21, memory: 0), row(104, "WindowServer", cpu: 0.12, memory: 0),
                  row(105, "Music", cpu: 0.03, memory: 0)]
        topMemory = [row(101, "Xcode", cpu: 0, memory: 3_400_000_000), row(103, "Safari", cpu: 0, memory: 1_250_000_000),
                     row(106, "Mail", cpu: 0, memory: 640_000_000), row(102, "swift-frontend", cpu: 0, memory: 512_000_000),
                     row(107, "Eave", cpu: 0, memory: 180_000_000)]
        processesMeasured = true
    }
}

/// Media and system preferences, stored under "notch.mediaSystem.<name>" in UserDefaults.standard.
@Observable @MainActor
final class NotchMediaSystemPreferences {
    @ObservationIgnored private let defaults = UserDefaults.standard

    /// Album art and playing bars on the closed tab while Music or Spotify plays.
    var nowPlaying = UserDefaults.standard.object(forKey: "notch.mediaSystem.nowPlaying") as? Bool ?? true {
        didSet { defaults.set(nowPlaying, forKey: "notch.mediaSystem.nowPlaying") }
    }

    /// The optional compact-stats activity. Off by default: it samples every 5 s while on.
    var compactStat = UserDefaults.standard.string(forKey: "notch.mediaSystem.compactStat")
        .flatMap(NotchCompactStat.init(rawValue:)) ?? .off {
        didSet { defaults.set(compactStat.rawValue, forKey: "notch.mediaSystem.compactStat") }
    }

    init() {}
}

/// Settings → Notch: the media and system section.
struct NotchMediaSystemSettings: View {
    @Bindable var settings: NotchPreferences
    let controller: NotchController?

    var body: some View {
        @Bindable var media = settings.mediaSystem
        Section {
            Toggle("Show what’s playing on the closed notch", isOn: $media.nowPlaying)
            Picker("System reading on the closed notch", selection: $media.compactStat) {
                ForEach(NotchCompactStat.allCases) { Text($0.title).tag($0) }
            }
        } header: {
            Text("Media and system")
        } footer: {
            Text(media.compactStat == .off
                 ? "The System module reads CPU, memory, network, disk, battery and top processes only while it’s open."
                 : "The closed notch reads \(media.compactStat.title.lowercased()) every 5 seconds while this is on.")
        }
    }
}

// MARK: - Closed-tab activities

/// The now-playing activity (album art and a waveform while Music or Spotify plays) and the optional compact
/// system reading. Both are ambient, so a running timer or an alert always takes the tab.
@MainActor
final class MediaActivityProvider: NotchActivityProvider {
    let providerID = "eave.media"
    private let music: NotchMusic
    private let stats: SystemStats

    init(music: NotchMusic, stats: SystemStats) {
        self.music = music
        self.stats = stats
    }

    var activities: [NotchActivity] {
        var result: [NotchActivity] = []
        if stats.preferences.nowPlaying, let playing = music.nowPlaying {
            let artist = playing.artist.isEmpty ? "" : " by \(playing.artist)"
            let state = playing.playing ? "Now playing" : "Paused"
            // The waveform (NotchWaveform.swift) is the right ear; on the floating tab the title scrolls beside it,
            // and beside another activity the waveform shows alone. A paused track stays briefly with the waveform flat.
            result.append(NotchActivity(
                id: "nowPlaying", priority: .ambient, width: .short,
                leading: music.thumbnail.map { .image($0) } ?? .symbol("music.note"),
                trailing: .live(NotchLiveContent { [music, stats] in
                    NotchMusicActivityValue(music: music, animated: stats.animatesChanges)
                }),
                compactTrailing: .live(NotchLiveContent { [music, stats] in
                    NotchMusicActivityValue(music: music, animated: stats.animatesChanges, showsTitle: false)
                }),
                accessibilityLabel: "\(state) in \(playing.player.rawValue): \(playing.title)\(artist)",
                module: .music, updated: playing.since
            ))
        }
        let stat = stats.preferences.compactStat
        if stat != .off, let label = stats.compactLabel {
            result.append(NotchActivity(
                id: "stats", priority: .ambient, width: stat == .cpu ? .short : .standard,
                leading: .symbol(stat == .cpu ? "cpu" : "arrow.down.circle", tint: .secondary),
                trailing: .live(NotchLiveContent { [stats] in NotchCompactStatText(stats: stats, stat: stat) }),
                accessibilityLabel: label, module: .system, updated: stats.compactSince
            ))
        }
        return result
    }
}
