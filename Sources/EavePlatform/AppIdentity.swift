import Foundation

/// The app's reverse-DNS identity, read from the running bundle so that Keychain services, Logger subsystems and
/// queue labels follow the bundle identifier the build was configured with (ADR 0026).
///
/// Public builds use `io.github.saahasp.eave`. A maintainer build can override the bundle identifier in the
/// ignored `config/Signing.local.xcconfig`, and its stored items keep their existing names because every name is
/// derived here. Outside an app bundle, such as under `swift test` or a bare `swift run`, the public default applies.
public enum AppIdentity {
    /// The public bundle identifier, used when the process is not running from an app bundle.
    public static let fallbackBundleIdentifier = "io.github.saahasp.eave"

    /// The running app's bundle identifier, or the public default outside an app bundle.
    public static let bundleIdentifier: String = resolve(bundle: .main)

    /// A name scoped under the bundle identifier, such as `<bundle id>.canvas`.
    public static func scoped(_ suffix: String) -> String { "\(bundleIdentifier).\(suffix)" }

    static func resolve(bundle: Bundle) -> String {
        guard bundle.bundleURL.pathExtension == "app",
              let identifier = bundle.bundleIdentifier?.trimmingCharacters(in: .whitespaces),
              !identifier.isEmpty, !identifier.contains("$(") else {
            return fallbackBundleIdentifier
        }
        return identifier
    }
}
