import Foundation
@testable import EavePlatform
import Testing

/// A synthetic app bundle with the given CFBundleIdentifier, in a fresh temporary folder.
private func syntheticBundle(extension pathExtension: String, identifier: String?) throws -> (Bundle, URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let bundleURL = root.appendingPathComponent("Synthetic.\(pathExtension)")
    let contents = bundleURL.appendingPathComponent("Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    var info: [String: Any] = ["CFBundleName": "Synthetic", "CFBundlePackageType": "APPL"]
    if let identifier { info["CFBundleIdentifier"] = identifier }
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))
    return (try #require(Bundle(url: bundleURL)), root)
}

@Test func appIdentityFollowsTheAppBundle() throws {
    let (bundle, root) = try syntheticBundle(extension: "app", identifier: "com.example.eave")
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(AppIdentity.resolve(bundle: bundle) == "com.example.eave")
}

@Test func appIdentityFallsBackOutsideAnApp() throws {
    let (bundle, root) = try syntheticBundle(extension: "xctest", identifier: "com.apple.dt.xctest.tool")
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(AppIdentity.resolve(bundle: bundle) == AppIdentity.fallbackBundleIdentifier)
}

@Test(arguments: [nil, "", "$(PRODUCT_BUNDLE_IDENTIFIER)"] as [String?])
func appIdentityRejectsAMissingOrUnexpandedIdentifier(identifier: String?) throws {
    let (bundle, root) = try syntheticBundle(extension: "app", identifier: identifier)
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(AppIdentity.resolve(bundle: bundle) == AppIdentity.fallbackBundleIdentifier)
}

@Test func appIdentityScopesNamesUnderTheIdentifier() {
    #expect(AppIdentity.fallbackBundleIdentifier == "io.github.saahasp.eave")
    #expect(AppIdentity.scoped("canvas") == "\(AppIdentity.bundleIdentifier).canvas")
    // SwiftPM tests run outside an app bundle, so stored names use the public identifier.
    #expect(AppIdentity.bundleIdentifier == AppIdentity.fallbackBundleIdentifier)
}
