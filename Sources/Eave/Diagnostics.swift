import AppKit
import Darwin
import Foundation
import EavePersistence
import EavePlatform
import SwiftUI

struct Diagnostics: View {
    let launchEvents: LaunchEvents
    @State private var report = ""
    @State private var testing = false

    var body: some View {
        Button("Run Phase 0 verification") {
            testing = true
            report = "Measuring idle for 30 seconds"
            Task { @MainActor in
                report = await verify()
                testing = false
            }
        }
        .disabled(testing)
        Text(report)
            .font(.caption.monospaced())
            .textSelection(.enabled)
            .frame(width: 490, alignment: .leading)
    }

    private func verify() async -> String {
        var lines: [String] = []
        if let launch = launchEvents.launchMilliseconds {
            lines.append(String(format: "Process start to visible window: %.1f ms", launch))
        }
        if let before = ProcessSample.read() {
            let clock = ContinuousClock()
            let start = clock.now
            try? await Task.sleep(for: .seconds(30))
            if let after = ProcessSample.read() {
                let elapsed = start.duration(to: clock.now).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                lines.append(after.summary(since: before, seconds: seconds))
            }
        }

        let fixture = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("phase0-sandbox-fixture")
        do {
            _ = try Data(contentsOf: fixture)
            lines.append("Sandbox outside-container read: unexpectedly readable")
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            lines.append("Sandbox outside-container read: denied")
        } catch {
            lines.append("Sandbox fixture: unavailable")
        }
        do {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            try SQLiteProbe.verify(at: file)
            lines.append("SQLite transaction and reopen: passed")
        } catch {
            lines.append("SQLite transaction and reopen: failed")
        }
        do {
            try await Entry.loopback()
            try await Entry.cancelledLoopback()
            lines.append("Loopback, invalid state, timeout and cancellation: passed")
        } catch {
            lines.append("Loopback OAuth: failed (\(error))")
        }
        do {
            let store = KeychainStore(service: AppIdentity.scoped("phase0.synthetic"))
            let account = "manual-relaunch"
            let marker = Data("synthetic-phase-zero:\(getpid())".utf8)
            if let saved = try store.get(account: account) {
                guard saved != marker else {
                    lines.append("Keychain fixture present. Quit the app before the next check.")
                    return lines.joined(separator: "\n")
                }
                guard String(decoding: saved, as: UTF8.self).hasPrefix("synthetic-phase-zero:") else {
                    throw Entry.ProbeError.mismatch
                }
                let updated = marker + Data(":updated".utf8)
                try store.set(updated, account: account)
                guard try store.get(account: account) == updated else { throw Entry.ProbeError.mismatch }
                try store.remove(account: account)
                guard try store.get(account: account) == nil else { throw Entry.ProbeError.mismatch }
                lines.append("Keychain persisted across processes. Update and deletion passed.")
            } else {
                try store.set(marker, account: account)
                guard try store.get(account: account) == marker else { throw Entry.ProbeError.mismatch }
                lines.append("Keychain create/read passed. Quit, optionally rebuild, and repeat.")
            }
        } catch let error as KeychainStore.Failure {
            lines.append("Keychain: OSStatus \(error.status)")
        } catch {
            lines.append("Keychain: fixture mismatch")
        }
        return lines.joined(separator: "\n")
    }
}

struct ProcessSample {
    private var usage: rusage_info_v6

    static func read() -> Self? {
        var usage = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { buffer in
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, buffer)
            }
        }
        guard result == 0 else { return nil }
        return Self(usage: usage)
    }

    static func launchMilliseconds() -> Double? {
        guard let start = read()?.usage.ri_proc_start_abstime, start > 0 else { return nil }
        let now = mach_absolute_time()
        guard now >= start else { return nil }
        var timebase = mach_timebase_info_data_t()
        guard mach_timebase_info(&timebase) == KERN_SUCCESS, timebase.denom != 0 else { return nil }
        return Double(now - start) * Double(timebase.numer) / Double(timebase.denom) / 1e6
    }

    func summary(since before: Self, seconds: Double) -> String {
        let cpu = Double(usage.ri_user_time - before.usage.ri_user_time
                         + usage.ri_system_time - before.usage.ri_system_time) / seconds / 1e7
        let energy = usage.ri_energy_nj - before.usage.ri_energy_nj
        let wakeups = usage.ri_pkg_idle_wkups - before.usage.ri_pkg_idle_wkups
        let interrupts = usage.ri_interrupt_wkups - before.usage.ri_interrupt_wkups
        return String(
            format: "Idle %.1f s, CPU %.4f%%, RSS %.2f MiB, footprint %.2f MiB\nEnergy %llu nJ, package wakeups %llu, interrupts %llu",
            seconds, cpu, Double(usage.ri_resident_size) / 1_048_576,
            Double(usage.ri_phys_footprint) / 1_048_576, energy, wakeups, interrupts
        )
    }
}
