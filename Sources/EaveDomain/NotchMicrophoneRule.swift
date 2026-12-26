import Foundation

/// Which recording processes the notch's microphone indicator ignores: macOS services such as `corespeechd`, which
/// keeps the microphone open for "Hey Siri". Apps in /System/Applications, such as FaceTime, still count.
public enum NotchMicrophoneRule {
    public static func isSystemService(executablePath path: String) -> Bool {
        ["/usr/", "/System/Library/", "/Library/Apple/"].contains { path.hasPrefix($0) }
    }
}
