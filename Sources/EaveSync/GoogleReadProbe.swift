import Foundation
import EaveDomain

/// Phase 0 checks connectivity only. The provider retains data ownership.
public enum GoogleReadProbe {
    public struct Rejected: Error {
        public let status: Int
    }

    public static func verify(
        source: GoogleSource, accessToken: String,
        send: @Sendable (URLRequest) async throws -> (Data, Int)
    ) async throws {
        var request = URLRequest(url: URL(string: source.readOnlyProbeURL)!, timeoutInterval: 15)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (_, status) = try await send(request)
        guard status == 200 else { throw Rejected(status: status) }
    }
}
