import Foundation
import CryptoKit

/// Publisher operation only. Neither the secret nor this tool belongs in the app.
@main struct SignCatalog {
    static func main() throws {
        let fm = FileManager.default
        let folder = fm.homeDirectoryForCurrentUser.appendingPathComponent(".config/MLXProPublisher")
        let secret = folder.appendingPathComponent("catalog.key")
        let pin = URL(fileURLWithPath: "Runtime/catalog-public-key.json")
        let args = CommandLine.arguments
        guard args.count == 3, let sequence = Int(args[1]), sequence >= 1 else {
            throw PreviewError("Usage: SignCatalog SEQUENCE OUTPUT_PATH")
        }
        let key: Curve25519.Signing.PrivateKey
        if fm.fileExists(atPath: secret.path) {
            let attrs = try fm.attributesOfItem(atPath: secret.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,
                  attrs[.posixPermissions] as? Int == 0o600,
                  attrs[.ownerAccountID] as? Int == Int(getuid()) else {
                throw PreviewError("Publisher key requires owner-only permissions.")
            }
            key = try .init(rawRepresentation: Data(contentsOf: secret))
        } else {
            guard !fm.fileExists(atPath: pin.path) else { throw PreviewError("Restore the original publisher key.") }
            key = .init()
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try key.rawRepresentation.write(to: secret, options: .withoutOverwriting)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: secret.path)
        }
        let pub = key.publicKey.rawRepresentation
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if fm.fileExists(atPath: pin.path) {
            guard try JSONDecoder().decode(Data.self, from: Data(contentsOf: pin)) == pub else {
                throw PreviewError("This key does not match the shipped public key.")
            }
        } else { try encoder.encode(pub).write(to: pin, options: .withoutOverwriting) }
        let entries = try JSONDecoder().decode([ModelManifest].self, from: Data(contentsOf: URL(fileURLWithPath: "Runtime/catalog.json")))
        func value(_ prefix: String, _ file: String) throws -> String {
            let text = try String(contentsOfFile: file, encoding: .utf8)
            guard let line = text.split(separator: "\n").first(where: { $0.hasPrefix(prefix) }) else { throw PreviewError("Missing \(prefix)") }
            return String(line.dropFirst(prefix.count).prefix(while: { !$0.isWhitespace }))
        }
        let release = try CatalogRelease(schema: 1, sequence: sequence, appVersion: value("MARKETING_VERSION = ", "MLX Pro.xcconfig"),
            appBuild: Int(value("CURRENT_PROJECT_VERSION = ", "MLX Pro.xcconfig")) ?? 0,
            mlx: value("mlx==", "Runtime/requirements.lock"), mlxLM: value("mlx-lm==", "Runtime/requirements.lock"),
            mlxVLM: value("mlx-vlm==", "Runtime/media.lock"), entries: entries)
        let payload = try encoder.encode(release)
        let bytes = try encoder.encode(CatalogRelease.Envelope(payload: payload, signature: key.signature(for: payload)))
        _ = try CatalogRelease.verify(bytes, key: pub, minimum: sequence)
        try bytes.write(to: URL(fileURLWithPath: args[2]), options: .atomic)
        print("Verified signed catalog \(sequence) with \(entries.count) models. Local file only.")
    }
}
