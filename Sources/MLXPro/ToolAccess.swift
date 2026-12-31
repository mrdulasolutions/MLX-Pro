import Foundation
import Security
import CryptoKit

/// Keep the original schema, including nested objects, arrays and numeric constraints.
enum MCPValue: Codable, Equatable, Sendable {
    case object([String: MCPValue]), array([MCPValue]), string(String), number(Decimal), bool(Bool), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Decimal.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([MCPValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: MCPValue].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .object(let o): try c.encode(o)
        case .array(let a): try c.encode(a)
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .null: try c.encodeNil()
        }
    }
}

struct MCPTool: Codable, Identifiable, Equatable, Sendable {
    var name: String
    var description: String?
    var inputSchema: [String: MCPValue]
    var id: String { name }
    var schema: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(inputSchema)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

struct ToolEntry: Identifiable {
    let serverID: String
    let server: String
    let tool: MCPTool
    var id: String { serverID + "/" + tool.name }
    var label: String { server + " · " + tool.name }
}

/// This object is private. Only Keychain, the discovery child and the coordinator receive it.
struct MCPConnection: Codable, Equatable, Identifiable, Sendable {
    var id = UUID().uuidString
    var name = ""
    var transport = "http"
    var url = ""
    var token = ""
    var command = ""
    var args: [String] = []
    var env: [String: String] = [:]

    var service: MCPService {
        guard transport == "http", let parts = URLComponents(string: url),
              parts.scheme?.lowercased() == "https" else { return .custom }
        switch parts.host?.lowercased() {
        case "mcp.firecrawl.dev": return .firecrawl
        case "treg.to": return .treg
        default: return .custom
        }
    }
}

/// Display metadata only. Credentials and endpoint details stay in Keychain.
enum MCPService: String, Codable, CaseIterable {
    case firecrawl, treg, custom

    var title: String {
        switch self {
        case .firecrawl: "Firecrawl"
        case .treg: "Treg"
        case .custom: "Custom MCP"
        }
    }

    var preset: MCPConnection {
        switch self {
        case .firecrawl: MCPConnection(name: title, url: "https://mcp.firecrawl.dev/v2/mcp")
        case .treg: MCPConnection(name: title, url: "https://treg.to/mcp/")
        case .custom: MCPConnection()
        }
    }

    var symbol: String {
        switch self {
        case .firecrawl: "flame"
        case .treg: "waveform.path.ecg"
        case .custom: "terminal"
        }
    }
}

struct MCPServer: Codable, Identifiable {
    var id: String
    var name: String
    var transport: String
    var credentialID: String
    var enabled: Bool
    var tools: [MCPTool]
    var allowed: Set<String>
    var service: MCPService?
    var displayService: MCPService {
        if let service { return service }
        // Older records have only a display name. Keep the original preset names
        // working without unlocking Keychain just to draw the service list.
        guard transport == "http" else { return .custom }
        return MCPService.allCases.first { name.caseInsensitiveCompare($0.title) == .orderedSame } ?? .custom
    }
    var approved: [ToolEntry] {
        tools.filter { allowed.contains($0.name) }.map { ToolEntry(serverID: id, server: name, tool: $0) }
    }
}

struct APIUser: Codable, Identifiable {
    var id = UUID().uuidString
    var name: String
    var enabled = true
    var tokenHash = ""
    var grants: Set<String> = []
    // Keys created before network sharing was added remain local.
    var networkAllowed: Bool?
    var knowledge: Set<String>?

    mutating func issue() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw ChatFailure("Couldn’t generate an API key.")
        }
        let key = "mlxp_" + bytes.map { String(format: "%02x", $0) }.joined()
        tokenHash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return key
    }
}

struct ToolPolicy: Codable {
    var servers: [MCPServer] = []
    var users: [APIUser] = []
    var approved: [ToolEntry] { servers.filter(\.enabled).flatMap(\.approved) }

    mutating func update(_ server: MCPServer, resetGrants: Bool) {
        let old = servers.first { $0.id == server.id }
        if let i = servers.firstIndex(where: { $0.id == server.id }) { servers[i] = server }
        else { servers.append(server) }
        // Removing an approval revokes matching grants. A new endpoint cannot inherit access.
        let kept = resetGrants ? Set<String>() : Set(server.approved.filter {
            old?.allowed.contains($0.tool.name) == true && old?.tools.contains($0.tool) == true
        }.map(\.id))
        for i in users.indices {
            users[i].grants = users[i].grants.filter { !$0.hasPrefix(server.id + "/") || kept.contains($0) }
        }
    }
}

protocol ConnectionVault {
    func save(_ data: Data, for id: String) throws
    func read(_ id: String) throws -> Data
    func remove(_ id: String) throws
}

struct KeychainVault: ConnectionVault {
    private func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.brasswing.mac.mcp", kSecAttrAccount as String: id,
         kSecAttrSynchronizable as String: false]
    }
    func save(_ data: Data, for id: String) throws {
        var item = query(id)
        item[kSecAttrLabel as String] = "MLX Pro MCP connection"
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            throw ChatFailure("Keychain couldn’t store the connection. Unlock your login keychain and try again.")
        }
    }
    func read(_ id: String) throws -> Data {
        var item = query(id)
        item[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            throw ChatFailure("The connection is unavailable in Keychain. Unlock it or reconnect in Tools.")
        }
        return data
    }
    func remove(_ id: String) throws {
        let result = SecItemDelete(query(id) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else {
            throw ChatFailure("Access was revoked, but Keychain couldn’t delete the old connection.")
        }
    }
}

struct ToolSettings {
    let directory: URL
    var vault: ConnectionVault = KeychainVault()
    var file: URL { directory.appendingPathComponent("access.json") }

    func read() throws -> ToolPolicy {
        guard FileManager.default.fileExists(atPath: file.path) else { return ToolPolicy() }
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              attributes[.posixPermissions] as? Int == 0o600,
              attributes[.ownerAccountID] as? Int == Int(getuid()) else {
            throw ChatFailure("Check owner-only permissions on Tools/access.json.")
        }
        let data = try Data(contentsOf: file)
        let root = try JSONDecoder().decode(ToolPolicy.self, from: data)
        guard Set(root.servers.map(\.id)).count == root.servers.count,
              Set(root.users.map(\.id)).count == root.users.count else {
            throw ChatFailure("Duplicate entries in access settings.")
        }
        return root
    }

    func write(_ policy: ToolPolicy) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoded = try JSONEncoder().encode(policy)
        guard encoded.count <= 16 * 1024 * 1024 else { throw ChatFailure("Tool definitions exceed 16 MB.") }
        let temp = directory.appendingPathComponent(UUID().uuidString)
        guard fm.createFile(atPath: temp.path, contents: encoded, attributes: [.posixPermissions: 0o600]) else {
            throw ChatFailure("Couldn’t save owner-only access settings.")
        }
        guard rename(temp.path, file.path) == 0 else {
            try? fm.removeItem(at: temp)
            throw ChatFailure("Couldn’t replace access settings.")
        }
    }

    func connection(_ record: MCPServer) throws -> MCPConnection {
        let c = try JSONDecoder().decode(MCPConnection.self, from: vault.read(record.credentialID))
        guard c.id == record.id, c.transport == record.transport else { throw ChatFailure("Connection ID mismatch.") }
        return c
    }

    /// No connection URL, command, environment or token is written to access.json.
    func save(_ connection: MCPConnection, tools: [MCPTool], approved: Set<String>, enabled: Bool,
              policy: inout ToolPolicy) throws {
        let old = policy.servers.first(where: { $0.id == connection.id })
        let changed = try old.map { try self.connection($0) != connection } ?? true
        let ref = changed ? UUID().uuidString : old!.credentialID
        guard Set(tools.map(\.name)).count == tools.count, !tools.contains(where: { $0.name.isEmpty }) else {
            throw ChatFailure("The server returned ambiguous tool names.")
        }
        var next = policy
        next.update(.init(id: connection.id, name: connection.name, transport: connection.transport, credentialID: ref,
                          enabled: enabled, tools: tools, allowed: approved.intersection(tools.map(\.name)),
                          service: connection.service),
                    resetGrants: changed)
        if changed { try vault.save(JSONEncoder().encode(connection), for: ref) }
        do { try write(next) }
        catch { if changed { try? vault.remove(ref) }; throw error }
        policy = next
        if let old, changed { try vault.remove(old.credentialID) }
    }

    func snapshot(_ policy: ToolPolicy) throws -> (data: Data?, loaded: Set<String>) {
        var connections: [String: MCPConnection] = [:]
        for server in policy.servers where server.enabled && !server.allowed.isEmpty {
            // One missing Keychain entry must not prevent other connections from loading.
            connections[server.credentialID] = try? connection(server)
        }
        if connections.isEmpty { return (nil, []) }
        let data = try JSONEncoder().encode(connections)
        guard data.count <= 1024 * 1024 else { throw ChatFailure("The MCP connections exceed 1 MB.") }
        return (data, Set(connections.keys))
    }
}
