import Foundation
import CryptoKit

/// Only signed publisher data may replace the curated list. Live Hub results stay separate.
struct CatalogRelease: Codable, Sendable {
    let schema: Int
    let sequence: Int
    let appVersion: String
    let appBuild: Int
    let mlx: String
    let mlxLM: String
    let mlxVLM: String
    let entries: [ModelManifest]

    struct Envelope: Codable {
        let payload: Data
        let signature: Data
    }

    static func verify(_ bytes: Data, key: Data, minimum: Int) throws -> CatalogRelease {
        guard bytes.count <= 2_097_152,
              let envelope = try? JSONDecoder().decode(Envelope.self, from: bytes),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
              publicKey.isValidSignature(envelope.signature, for: envelope.payload)
        else { throw PreviewError("The publisher signature is invalid. Keeping the existing catalog.") }
        let release = try JSONDecoder().decode(Self.self, from: envelope.payload)
        guard release.schema == 1, release.sequence >= minimum, release.appBuild > 0,
              [release.appVersion, release.mlx, release.mlxLM, release.mlxVLM].allSatisfy({
                  $0.range(of: #"^\d{1,6}\.\d{1,6}\.\d{1,6}$"#, options: .regularExpression) != nil
              }), (1...500).contains(release.entries.count),
              Set(release.entries.map(\.repo)).count == release.entries.count,
              release.entries.allSatisfy({ $0.validMetadata && $0.incompatible == nil && $0.hasTemplate })
        else { throw PreviewError("This catalog is older or incompatible. Keeping the existing catalog.") }
        return release
    }

    static func endpoint(_ string: String) -> URL? {
        guard let c = URLComponents(string: string), c.scheme == "https", c.host?.isEmpty == false,
              c.user == nil, c.password == nil, c.fragment == nil, c.query == nil else { return nil }
        return c.url
    }

    private final class NoForward: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }

    static func fetch(_ url: URL) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 25
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: NoForward(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw PreviewError("Catalog server unavailable.") }
        var bytes = Data()
        for try await byte in stream {
            guard bytes.count < 2_097_152 else { throw PreviewError("The catalog exceeds 2 MB.") }
            bytes.append(byte)
        }
        return bytes
    }
}
