import Foundation

/// Discovery and owner-initiated manual runs use the same MCP transport as the API.
struct ToolClient: Sendable {
    let python: URL
    let runtime: URL

    private struct Request: Encodable {
        let operation: String
        let server: MCPConnection
        let name: String?
        let arguments: [String: MCPValue]?
    }
    private struct Response: Decodable {
        let tools: [MCPTool]?
        let error: String?
        let result: MCPValue?
    }

    func discover(_ server: MCPConnection) async throws -> [MCPTool] {
        let response = try await execute(Request(operation: "list", server: server, name: nil, arguments: nil))
        guard let tools = response.tools else { throw ChatFailure("Missing MCP catalog.") }
        return tools.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func invoke(_ connection: MCPConnection, name: String, arguments: String) async throws -> String {
        guard let args = try? JSONDecoder().decode([String: MCPValue].self, from: Data(arguments.utf8)) else {
            throw ChatFailure("Enter arguments as a JSON object.")
        }
        let response = try await execute(Request(operation: "call", server: connection, name: name, arguments: args))
        guard let result = response.result else { throw ChatFailure("The server returned no result.") }
        if case let .object(fields) = result, fields["isError"] != .bool(true),
           fields["structuredContent"] == nil, case let .array(parts)? = fields["content"] {
            let text = parts.compactMap { item -> String? in
                if case let .object(part) = item, case let .string(value)? = part["text"] { return value }
                return nil
            }
            if !text.isEmpty && text.count == parts.count && !text.joined().isEmpty { return text.joined(separator: "\n") }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(result), as: UTF8.self)
    }

    private func execute(_ request: Request) async throws -> Response {
        let bytes = try JSONEncoder().encode(request)
        guard bytes.count < 2 * 1024 * 1024 else { throw ChatFailure("MCP input exceeds 2 MB.") }
        let p = Process(), input = Pipe(), output = Pipe()
        p.executableURL = python
        p.arguments = ["-IBu", runtime.appendingPathComponent("mcp_client.py").path]
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        p.environment = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                         "LANG": "en_US.UTF-8", "TMPDIR": NSTemporaryDirectory()]
        try p.run()
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        do {
            try writer.write(contentsOf: bytes)
            try writer.close()
        } catch {
            try? writer.close()
            if p.isRunning { p.terminate() }
            throw ChatFailure("Couldn’t send the request to the local MCP client.")
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let reply = try? JSONDecoder().decode(Response.self, from: data) else {
            throw ChatFailure("Couldn’t read the MCP response. Check the local runtime and server settings.")
        }
        if let error = reply.error { throw ChatFailure(error) }
        guard p.terminationStatus == 0 else { throw ChatFailure("The MCP client stopped unexpectedly.") }
        return reply
    }
}

extension Workspace {
    var toolClient: ToolClient { ToolClient(python: Self.python, runtime: Self.runtime) }
    var chatConnections: [MCPServer] {
        toolPolicy.servers.filter { connectionStatus($0) == .connected && !$0.approved.isEmpty }
    }
    var toolChoices: [ToolEntry] { chatConnections.flatMap(\.approved) }

    /// Expand the selected connections only at send time, with the current approvals.
    func selectedToolIDs() throws -> Set<String> {
        let selected = chatConnections.filter { chosenConnections.contains($0.id) }
        guard selected.count == chosenConnections.count else {
            throw ChatFailure("A selected connection is unavailable. Check MCP Servers or clear the selection.")
        }
        return Set(selected.flatMap(\.approved).map(\.id))
    }
    var toolRestartNeeded: Bool {
        toolPolicy.servers.contains { connectionStatus($0) == .restart }
    }

    enum ConnectionStatus: String {
        case connected = "Connected"
        case disabled = "Disabled"
        case restart = "Restart needed"
    }

    func connectionStatus(_ server: MCPServer) -> ConnectionStatus {
        guard server.enabled, !server.allowed.isEmpty else { return .disabled }
        return online && !loadedCredentials.contains(server.credentialID) ? .restart : .connected
    }

    func commitTools(_ change: (inout ToolPolicy) -> Void) throws {
        guard !toolConfigError else { throw ChatFailure("Check Tools/access.json before making changes.") }
        var next = toolPolicy
        change(&next)
        try toolSettings.write(next)
        toolPolicy = next
        chosenConnections.formIntersection(chatConnections.map(\.id))
    }

    func removeServer(_ server: MCPServer) {
        do {
            try commitTools { policy in
                policy.servers.removeAll { $0.id == server.id }
                for i in policy.users.indices {
                    policy.users[i].grants = policy.users[i].grants.filter { !$0.hasPrefix(server.id + "/") }
                }
            }
            try toolSettings.vault.remove(server.credentialID)
        } catch { problem = error.localizedDescription }
    }

    func runTool(_ entry: ToolEntry, arguments: String) async throws -> String {
        guard let server = toolPolicy.servers.first(where: { $0.id == entry.serverID && $0.enabled }),
              server.allowed.contains(entry.tool.name), server.tools.contains(entry.tool) else {
            throw ChatFailure("This tool is no longer enabled.")
        }
        return try await toolClient.invoke(toolSettings.connection(server), name: entry.tool.name, arguments: arguments)
    }
}
