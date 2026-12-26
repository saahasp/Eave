import AppKit
import AVFoundation
import EaveDomain
import SwiftUI

// Owner: media and system stream (Eave 2.6 · Notch Platform). The Camera module's mirror view and its pre-meeting
// footer. The capture service is NotchCamera.swift.

extension NotchModuleLayout {
    static let camera = NotchModuleLayout(naturalSize: CGSize(width: 512, height: 486), minimumHeight: 260,
                                          showsNowPlaying: false)
}

struct NotchCameraModule: View {
    let controller: NotchController

    var body: some View { NotchCameraView(camera: controller.camera, google: controller.context.google) }
}

struct NotchCameraView: View {
    @Bindable var camera: NotchCamera
    var google: GoogleConnections?

    var body: some View {
        VStack(spacing: JSpace.s) {
            mirror
            if let google { NotchMeetingFooter(google: google) }
        }
    }

    private var mirror: some View {
        Group {
            switch camera.state {
            case .closed:
                message("Camera is off", symbol: "video.slash") {
                    Button("Turn On Camera", systemImage: "video.fill", action: camera.open)
                        .buttonStyle(NotchPillButtonStyle(prominent: true))
                }
            case .starting:
                ProgressView("Starting camera…").controlSize(.small).foregroundStyle(.notchSecondary)
            case .permission:
                message("Camera access is needed for the live mirror.", symbol: "video") {
                    Button("Allow Camera Access…", action: camera.request)
                        .buttonStyle(NotchPillButtonStyle(prominent: true))
                }
            case .denied:
                message("Camera access is off for Eave.", symbol: "video.slash") {
                    Button("Open Privacy Settings…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(NotchPillButtonStyle())
                }
            case .unavailable:
                message("Camera unavailable or in use.", symbol: "exclamationmark.triangle") {
                    Button("Retry", action: camera.start).buttonStyle(NotchPillButtonStyle())
                }
            case .active:
                VStack(spacing: JSpace.s) {
                    CameraPreview(session: camera.session, mirrored: camera.mirrored, fit: camera.framing == .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.black)
                        .clipShape(.rect(cornerRadius: NotchStyle.cardRadius, style: .continuous))
                        .accessibilityElement()
                        .accessibilityLabel("Live camera preview")
                        .accessibilityValue(camera.mirrored ? "Mirrored" : "Not mirrored")
                        .overlay(alignment: .topLeading) { indicator.padding(JSpace.s) }
                    controls
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// A subtle in-panel echo of the system camera indicator. It is static: nothing animates while the mirror runs.
    private var indicator: some View {
        HStack(spacing: JSpace.xs) {
            Circle().fill(JColor.complete).frame(width: 6, height: 6)
            Text("Camera on")
        }
        .font(JFont.caption.weight(.medium))
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(.black.opacity(0.5), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Camera on")
    }

    private var controls: some View {
        HStack(spacing: JSpace.s) {
            Picker("Framing", selection: $camera.framing) {
                ForEach(NotchCamera.Framing.allCases) { Label($0.rawValue, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Fill crops to the panel. Fit shows the whole camera frame.")
            Toggle(isOn: $camera.mirrored) {
                Label("Mirror", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
            }
            .toggleStyle(.button)
            .help(camera.mirrored ? "Show the camera's view" : "Mirror the preview")
            if camera.devices.count > 1 {
                Picker("Camera", selection: Binding(get: { camera.selection }, set: { selection in
                    camera.selection = selection
                    camera.start()
                })) {
                    ForEach(camera.devices) { Text($0.name).tag(Optional($0.id)) }
                }
                .labelsHidden()
                .frame(maxWidth: 150)
                .accessibilityLabel("Camera")
            }
            Spacer(minLength: 0)
            Button("Turn Off", systemImage: "video.slash", action: camera.stop)
                .buttonStyle(NotchPillButtonStyle())
                .help("Turn off the camera")
        }
        .controlSize(.small)
    }

    private func message<Action: View>(_ text: String, symbol: String,
                                       @ViewBuilder action: () -> Action) -> some View {
        VStack(spacing: JSpace.s) {
            Image(systemName: symbol).font(.system(size: 26)).foregroundStyle(.notchTertiary).accessibilityHidden(true)
            Text(text).font(JFont.secondary).foregroundStyle(.notchSecondary).multilineTextAlignment(.center)
            action()
        }
        .padding(JSpace.m)
    }
}

/// "Next meeting in 6 min · Join" while a synced event with a meeting link starts within 15 minutes (or started in the
/// last five), so the mirror doubles as a pre-meeting appearance check. It reads the calendar projection already in
/// memory and re-evaluates once a minute while the Camera module is open.
private struct NotchMeetingFooter: View {
    let google: GoogleConnections

    var body: some View {
        TimelineView(.everyMinute) { context in
            if let meeting = meeting(at: context.date) {
                footer(meeting, now: context.date)
            }
        }
    }

    private func footer(_ meeting: MeetingSoon.Meeting, now: Date) -> some View {
        let title = meeting.title.isEmpty ? "Untitled event" : meeting.title
        let headline = meeting.headline(at: now)
        return HStack(spacing: JSpace.s) {
            Image(systemName: "calendar.badge.clock").foregroundStyle(JColor.accent).accessibilityHidden(true)
            HStack(spacing: JSpace.xs) {
                Text(headline).font(JFont.secondary.weight(.semibold)).foregroundStyle(.notchPrimary)
                Text("·").foregroundStyle(.notchSecondary).accessibilityHidden(true)
                Text(title).font(JFont.secondary).foregroundStyle(.notchSecondary)
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button("Join") { NSWorkspace.shared.open(meeting.link) }
                .buttonStyle(NotchPillButtonStyle(prominent: true))
                .accessibilityLabel("Join \(title)")
                .help("Join the meeting")
        }
        .padding(.horizontal, JSpace.m)
        .padding(.vertical, JSpace.s)
        .notchCard()
    }

    /// Today's projection, and tomorrow's when the window crosses midnight. Each day's projection is searched on its
    /// own, because merging them would de-duplicate the same calendar away.
    private func meeting(at now: Date) -> MeetingSoon.Meeting? {
        let calendar = Calendar.autoupdatingCurrent
        let days = Set([now, now.addingTimeInterval(MeetingSoon.lookAhead)].map { GoogleDay($0, in: calendar.timeZone) })
        return days.compactMap { MeetingSoon.next(in: google.calendarProjection(on: $0), now: now) }
            .min { ($0.start, $0.title) < ($1.start, $1.title) }
    }
}

private struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    let mirrored: Bool
    let fit: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer = layer
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let layer = view.layer as? AVCaptureVideoPreviewLayer else { return }
        layer.videoGravity = fit ? .resizeAspect : .resizeAspectFill
        if let connection = layer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: ()) {
        (view.layer as? AVCaptureVideoPreviewLayer)?.session = nil
    }
}
