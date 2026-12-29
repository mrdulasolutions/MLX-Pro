import SwiftUI

@main @MainActor
struct ToolAccessProbe {
    static var dir: URL { Bundle.main.bundleURL }
    final class TestVault: ConnectionVault {
        var records: [String: Data] = [:]
        func save(_ data: Data, for id: String) throws { records[id] = data }
        func read(_ id: String) throws -> Data {
            guard let data = records[id] else { throw ChatFailure("No record") }
            return data
        }
        func remove(_ id: String) throws { records[id] = nil }
    }

    static func check(_ ok: Bool, _ label: String) throws {
        if !ok { throw ChatFailure("Failed \(label)") }
    }

    static func wait(_ d: Workspace, _ condition: () -> Bool) async throws {
        for _ in 0..<1200 {
            if let problem = d.problem { throw ChatFailure(problem) }
            if condition() { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw ChatFailure("Timed out waiting for the local model.")
    }

    static func capture<V: View>(_ view: V, _ name: String, _ width: CGFloat = 880, _ height: CGFloat = 660) async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let root = NSHostingView(rootView: view.frame(width: width, height: height).background(Color(nsColor: .textBackgroundColor)).tint(.brass))
        window.contentView = root
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(350))
        root.layoutSubtreeIfNeeded()
        let pixels = root.bitmapImageRepForCachingDisplay(in: root.bounds)!
        root.cacheDisplay(in: root.bounds, to: pixels)
        try pixels.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name + ".png"))
    }

    static func main() async {
        do { try await run() }
        catch { print("FAIL", error.localizedDescription); exit(1) }
    }

    static func checkMigration() throws {
        let source = UUID().uuidString, destination = UUID().uuidString
        let defaults = UserDefaults(suiteName: destination)!
        defer {
            defaults.removePersistentDomain(forName: source)
            defaults.removePersistentDomain(forName: destination)
        }
        defaults.setPersistentDomain(["selected": "prior", "imports": ["model"], "other": 1], forName: source)
        defaults.set("current", forKey: "selected")
        Workspace.migratePreferences(defaults, legacyDomain: source)
        try check(defaults.string(forKey: "selected") == "current" && defaults.stringArray(forKey: "imports") == ["model"]
                  && defaults.object(forKey: "other") == nil, "preferences migrated without overwriting")
        defaults.removeObject(forKey: "imports")
        Workspace.migratePreferences(defaults, legacyDomain: source)
        try check(defaults.object(forKey: "imports") == nil, "migration only once")
        print("PASS preference migration and existing preferences")
    }

    static func checkServices(_ d: Workspace) async throws {
        let tools = ["search_web", "search_news", "read_page", "list_pages"].map {
            MCPTool(name: $0, description: "Sample tool for testing approvals.", inputSchema: [:])
        }
        let all = ToolFilter(tools, search: "  "), search = ToolFilter(tools, search: "SEARCH ")
        var selected = Set(["read_page"])
        search.select(in: &selected)
        try check(selected == ["search_web", "search_news", "read_page"], "select matches only")
        search.clear(in: &selected)
        try check(selected == ["read_page"], "clear matches preserves hidden selection")
        all.select(in: &selected)
        ToolFilter(tools, search: "missing").clear(in: &selected)
        try check(selected.count == tools.count && !all.filtered, "select all and empty filter")
        all.clear(in: &selected)
        try check(selected.isEmpty, "clear all")
        var connection = MCPService.firecrawl.preset
        connection.name = "Research"
        let badHost = MCPConnection(name: "Firecrawl", url: "https://mcp.firecrawl.dev.example.org")
        try check(badHost.service == .custom && MCPService.treg.preset.service == .treg, "match exact provider")
        try d.toolSettings.save(connection, tools: tools, approved: ["read_page"], enabled: true, policy: &d.toolPolicy)
        let record = try d.toolSettings.read().servers[0]
        try check(record.displayService == .firecrawl && d.connectionStatus(record) == .connected, "renamed server")
        var legacy = record
        legacy.name = "Firecrawl"
        legacy.service = nil
        let decoded = try JSONDecoder().decode(MCPServer.self, from: JSONEncoder().encode(legacy))
        try check(decoded.displayService == .firecrawl, "pre-upgrade preset")
        legacy.enabled = false
        try check(d.connectionStatus(legacy) == .disabled, "disabled preset")
        d.key = "test-only"
        try check(d.connectionStatus(record) == .restart, "restart pending")
        d.loadedCredentials.insert(record.credentialID)
        try check(d.connectionStatus(record) == .connected, "loaded preset")
        d.loadedCredentials.removeAll()
        d.key = ""
        try await capture(MCPServersView().environmentObject(d), "Connected")
        try await capture(ConnectionEditor(draft: .init(connection: connection, record: record)).environmentObject(d),
                          "Approvals", 566, 590)
        var user = APIUser(name: "Fixture")
        user.grants = [record.id + "/read_page"]
        d.toolPolicy.users = [user]
        all.select(in: &selected)
        try d.toolSettings.save(connection, tools: tools, approved: selected, enabled: true, policy: &d.toolPolicy)
        try check(d.toolPolicy.approved.count == 4 && d.toolPolicy.users[0].grants == user.grants, "no new API grants")
        all.clear(in: &selected)
        try d.toolSettings.save(connection, tools: tools, approved: selected, enabled: false, policy: &d.toolPolicy)
        try check(d.toolPolicy.approved.isEmpty && d.toolPolicy.users[0].grants.isEmpty, "clear revokes grants")
        d.toolPolicy.users = []
        d.removeServer(record)
        try check(d.toolPolicy.servers.isEmpty, "removed preset")
        print("PASS select, clear, filtering, saved provider states, removal and API grants")
    }

    static func checkConnectionPicker(_ d: Workspace) async throws {
        let catalog = (0...41).map { MCPTool(name: "search_\($0)", inputSchema: [:]) }
        let first = MCPService.firecrawl.preset, second = MCPService.treg.preset
        let approved = Set(catalog.prefix(41).map(\.name))
        try d.toolSettings.save(first, tools: catalog, approved: approved, enabled: true, policy: &d.toolPolicy)
        try d.toolSettings.save(second, tools: catalog, approved: ["search_0"], enabled: true, policy: &d.toolPolicy)
        try d.toolSettings.save(MCPConnection(name: "Off"), tools: catalog, approved: approved, enabled: false, policy: &d.toolPolicy)
        try check(d.chatConnections.map(\.id) == [first.id, second.id], "one row per active connection")
        d.chosenConnections = [first.id]
        let ids = try d.selectedToolIDs()
        try check(ids == Set(approved.map { first.id + "/" + $0 }), "41 approvals, excluded disabled and unapproved tools")
        try await capture(ChatConnectionPicker(isPresented: .constant(true)).environmentObject(d), "Connections", 350, 245)
        d.chosenConnections.insert(second.id)
        try check(try d.selectedToolIDs() == ids.union([second.id + "/search_0"]), "same tool on separate connectors")
        try await capture(ChatView().environmentObject(d), "Composer", 960)
        d.key = "test-only"
        d.loadedCredentials = [d.toolPolicy.servers[0].credentialID]
        try check(d.chatConnections.count == 1 && (try? d.selectedToolIDs()) == nil, "unloaded selection rejected")
        d.key = ""
        d.loadedCredentials = []
        try d.commitTools { $0.servers[0].enabled = false }
        try check(d.chosenConnections == [second.id], "disabling deselects a connection")
        d.newChat()
        try check(d.chosenConnections.isEmpty, "new chat clears connections")
        for server in d.toolPolicy.servers { d.removeServer(server) }
        print("PASS connection picker, 41 approvals, overlapping names, disabled and unloaded connections")
    }

    static func checkClock(_ d: Workspace) async throws {
        for text in ["What day is it?", "what day it is", "what is todays date", "What’s today's date?", "What day of the week is it?",
                     "Tell me the current date.", "Can you tell me what day it is please?"] {
            try check(MacClock.request(text) == .date, "date request \(text)")
        }
        try check(MacClock.request("What's the time right now?") == .time, "time request")
        try check(MacClock.request("What is the current date and time?") == .both, "combined request")
        for text in ["What day is it in Tokyo?", "What day was it yesterday?", "What time is my flight?",
                     "Translate 'what day is it?'", "What day is it and what's the weather?", "Search for today's date"] {
            try check(MacClock.request(text) == nil, "keep a model request \(text)")
        }
        let midnight = Date(timeIntervalSince1970: 0)
        try check(MacClock.read(.date, now: midnight, zone: TimeZone(secondsFromGMT: -18000)!) ==
                  "Today is Wednesday, December 31, 1969.", "local date across midnight")
        try check(MacClock.read(.date, now: midnight, zone: TimeZone(secondsFromGMT: 3600)!) ==
                  "Today is Thursday, January 1, 1970.", "time zone east of UTC")
        d.prompt = "What day is it?"
        d.chosenConnections = [d.chatConnections[0].id]
        d.send()
        try check(d.idle && !d.streaming && d.chosenConnections.isEmpty && d.turns.last?.text == MacClock.read(.date),
                  "live local clock, no model or MCP dispatch")
        guard let id = d.activeChat else { throw ChatFailure("No clock chat") }
        let saved = try d.archive?.read(id).last
        try check(saved?.toolActivity?.first?.localClock == true && saved?.toolActivity?.first?.state == .completed,
                  "clock activity in history")
        try await capture(ChatView().environmentObject(d), "Clock", 900, 520)
        d.newChat()
        print("PASS Mac clock, zones, date intent, model fallback and saved activity")
    }

    static func checkPair() throws {
        let address = ShareAddress(device: "en0", name: "Ethernet", ip: "192.168.1.10", prefix: 24)
        var pair = ClusterPair(localID: address.id, port: "rdma_en2", login: "team@studio.local", remotePort: "rdma_en3")
        func map() -> Data? { pair.map(addresses: [address], ports: ["rdma_en2"]) }
        guard let data = map(), let config = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hosts = config["hosts"] as? [[String: Any]], hosts.count == 2 else { throw ChatFailure("Pair map") }
        try check(hosts[0]["ips"] as? [String] == [address.ip] && hosts[1]["ssh"] as? String == pair.login, "two Mac address")
        try check((hosts[1]["rdma"] as? [Any])?.first as? String == "rdma_en3", "two Mac remote port")
        try data.write(to: dir.appendingPathComponent("pair.json"))
        pair.login = "-bad"
        try check(map() == nil, "invalid login")
        pair.login = "studio.local"
        pair.port = "rdma_en7"
        try check(map() == nil, "missing local port")
        print("PASS two-Mac setup and input checks")
    }

    static func checkSharing(_ d: Workspace, token: String) async throws {
        try check(d.online && !d.sharing.running && d.networkUsers.isEmpty, "private by default")
        d.sharing.scan()
        try await capture(ServerView().environmentObject(d), "Server", 840, 710)
        guard CommandLine.arguments.contains("--check-network") else { return }
        guard let address = d.sharing.selected else { throw ChatFailure("No private address available") }
        d.share(address)
        try check(!d.sharing.running, "existing key stays local")
        try d.commitTools { $0.users[0].networkAllowed = true }
        try check(try d.toolSettings.read().users.first?.networkAllowed == true, "save network permission")
        d.share(address)
        defer { d.sharing.stop() }
        try await wait(d) { d.sharing.active || d.sharing.message != nil }
        if let issue = d.sharing.message { throw ChatFailure(issue) }
        let endpoint = d.sharing.url
        let cert = dir.appendingPathComponent("MLX Pro.crt")
        try d.sharing.certificate.write(to: cert, atomically: true, encoding: .utf8)
        try await capture(ServerView().environmentObject(d), "Sharing", 840, 755)
        let client = Process(), input = Pipe()
        client.executableURL = Workspace.python
        client.arguments = ["-IB", "-c", """
        import http.client, ssl, sys, json
        host, port, cert = sys.argv[1:]
        key = sys.stdin.read()
        ctx = ssl.create_default_context(cafile=cert)
        def send(method, path, body=None):
            con = http.client.HTTPSConnection(host, int(port), context=ctx, timeout=30)
            con.request(method, '/v1/' + path, body, {'Authorization': 'Bearer ' + key})
            r = con.getresponse()
            assert r.status == 200, r.status
            return json.loads(r.read())
        model = send('GET', 'models')['data'][0]['id']
        assert send('GET', 'tools')['data'] == []
        result = send('POST', 'chat/completions', json.dumps(dict(model=model, messages=[dict(role='user', content='Say hello')], max_tokens=24)))
        assert result['choices'][0]['message']['content']
        """, address.ip, String(d.port), cert.path]
        client.standardInput = input
        try client.run()
        try input.fileHandleForWriting.write(contentsOf: Data(token.utf8))
        try input.fileHandleForWriting.close()
        await Task.detached { client.waitUntilExit() }.value
        try check(client.terminationStatus == 0 && endpoint == d.sharing.url, "HTTPS model and text")
        try d.commitTools { $0.users[0].networkAllowed = false }
        try check(d.online && !d.sharing.running && !d.sharing.active, "last network key off keeps local chat running")
        print("PASS encrypted Qwen chat over this Mac’s private interface and live sharing controls")
    }

    static func run() async throws {
        _ = NSApplication.shared
        let icon = Workspace.home.appendingPathComponent("Applications/MLX Pro.app/Contents/Resources/MLXProAppleWhite.icns")
        if let image = NSImage(contentsOf: icon) { NSApp.applicationIconImage = image }
        let root = dir.appendingPathComponent("Library/Application Support/MLX Pro")
        let d = Workspace(historyFolder: root)
        defer { d.stop() }
        d.isolatedHome = dir
        let vault = TestVault()
        d.toolSettings.vault = vault
        try checkMigration()
        try await checkServices(d)
        guard let qwen = d.models.first(where: { $0.key == "mlx-community--Qwen3-0.6B-4bit" }) else {
            throw ChatFailure("Install the Qwen3 0.6B starter first.")
        }
        d.selected = qwen.id
        try check(d.canServe, "Qwen text server")
        if let vision = d.models.first(where: { $0.key.contains("SmolVLM-256M-Instruct-4bit") }) {
            try check(d.needsMediaChat(vision), "SmolVLM needs the media chat worker")
        }
        if let gemma = d.models.first(where: { $0.key.lowercased().contains("gemma-4-e2b-it-4bit") }) {
            try check(!d.needsMediaChat(gemma), "Gemma 4 E2B supports the text server")
        }
        try checkPair()
        try await capture(ClusterView().environmentObject(d), "Cluster", 840, 695)
        try await capture(ChatView().environmentObject(d), "Welcome", 940)
        d.page = .chat
        try await capture(Shell().environmentObject(d), "Workspace", 1160, 760)
        try await capture(ServerView().environmentObject(d), "Start", 840, 690)
        try await checkConnectionPicker(d)
        d.port = Int.random(in: 49152...61000)
        d.limit = 256
        var connection = MCPConnection(name: "Weather demo", transport: "stdio", command: Workspace.python.path,
                                       args: ["-IBu", CommandLine.arguments[1], "mcp"],
                                       env: ["TEST_ONLY_CREDENTIAL": "fixture-placeholder", "FIXTURE_DIR": dir.path])
        let tools = try await d.toolClient.discover(connection)
        try check(tools.map(\.name) == ["get_weather"], "MCP discovery")
        try d.toolSettings.save(connection, tools: tools, approved: [tools[0].name], enabled: true, policy: &d.toolPolicy)
        let entry = d.toolPolicy.approved[0]
        var user = APIUser(name: "Research team")
        let token = try user.issue()
        user.grants.insert(entry.id)
        try d.commitTools { $0.users.append(user) }
        let stored = try String(contentsOf: d.toolSettings.file, encoding: .utf8)
        try check(!stored.contains(token) && !stored.contains("fixture-placeholder") && !stored.contains(connection.command), "secret isolation")
        try check(try d.toolSettings.read().users.first?.grants == [entry.id], "saved grants")
        let answer = try await d.runTool(entry, arguments: #"{"city":"Oslo"}"#)
        try check(answer.contains("17") && answer.contains("Oslo"), "manual run")
        print("PASS Swift discovery, manual MCP, owner-only storage, user hash, server secret isolation")
        if CommandLine.arguments.contains("--check-firecrawl") {
            let publicServer = MCPConnection(name: "Firecrawl", url: "https://mcp.firecrawl.dev/v2/mcp")
            let catalog = try await d.toolClient.discover(publicServer)
            try check(catalog.contains { $0.name == "firecrawl_scrape" }, "Firecrawl discovery")
            print("PASS native public Firecrawl catalog, \(catalog.count) tools")
        }
        try await capture(MCPServersView().environmentObject(d), "Servers")
        try await capture(APIAccessView().environmentObject(d), "Users")
        try await checkClock(d)
        if CommandLine.arguments.contains("--test-keychain") {
            let temporary = UUID().uuidString
            let keychain = KeychainVault()
            let data = try JSONEncoder().encode(connection)
            try keychain.save(data, for: temporary)
            defer { try? keychain.remove(temporary) }
            try check(try keychain.read(temporary) == data, "Keychain round trip")
            try keychain.remove(temporary)
            print("PASS throwaway Keychain round trip and removal")
        }
        d.prompt = "What is the current weather in Paris? Call get_weather once for Paris, then report the temperature."
        d.chosenConnections = [entry.serverID]
        d.send()
        try await wait(d) { d.proposal != nil }
        let first = d.proposal!
        try check(first.tool == entry.id && first.arguments.contains("Paris") && d.chosenConnections.isEmpty, "native call proposal")
        try check(d.turns.last?.toolActivity?.last?.state == .review, "visible pending approval")
        try await capture(ToolReview(proposal: first).environmentObject(d), "Review", 540, 420)
        d.decide(first, allow: false)
        try check(!d.streaming && !d.prompt.isEmpty && d.declinedTool == entry.label, "decline restores composer")
        d.chosenConnections = [entry.serverID]
        d.send()
        try await wait(d) { d.proposal != nil }
        let next = d.proposal!
        try check(first.id != next.id, "fresh consent")
        d.decide(first, allow: true)
        try check(d.proposal?.id == next.id, "stale decision")
        d.decide(next, allow: true)
        try check(d.turns.last?.toolActivity?.last?.state == .approved, "approved before dispatch")
        try await wait(d) { !d.chatBusy }
        try check(d.turns.last?.toolActivity?.last?.state == .completed &&
                  d.turns.last?.toolActivity?.last?.milliseconds != nil, "confirmed success and duration")
        try check(d.turns.last?.toolUses == [entry.label] && d.turns.last?.text.contains("17") == true, "answer and tool activity")
        let calls = try String(contentsOf: dir.appendingPathComponent("calls"), encoding: .utf8)
        try check(calls.split(separator: "\n").count == 2, "exactly two calls including manual")
        let saved = try d.archive?.read(d.history[0].id).last
        try check(saved?.toolUses == [entry.label] && saved?.toolActivity?.last?.state == .completed, "saved activity")
        func list(_ key: String, _ status: Int, _ ids: [String]) async throws {
            var request = URLRequest(url: URL(string: d.endpoint + "/tools")!)
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            let config = URLSessionConfiguration.ephemeral
            config.connectionProxyDictionary = [:]
            let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let (bytes, response) = try await session.data(for: request)
            let body = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
            let tools = body["data"] as? [[String: Any]] ?? []
            try check((response as? HTTPURLResponse)?.statusCode == status && tools.compactMap { $0["id"] as? String } == ids, "client access")
        }
        try await list(token, 200, [entry.id])
        try d.commitTools { $0.users[0].grants = [] }
        try await list(token, 200, [])
        try await checkSharing(d, token: token)
        try await list(token, 200, [])
        let newKey = try user.issue()
        try d.commitTools { $0.users[0] = user }
        try await list(token, 401, [])
        try await list(newKey, 200, [entry.id])
        try d.commitTools { $0.users[0].enabled = false }
        try await list(newKey, 401, [])
        print("PASS live native grants, removal, key replacement and disabling")
        try await capture(ChatView().environmentObject(d), "Chat", 940)
        d.stop()
        try await wait(d) { d.idle }
        print("PASS real Qwen, review, decline, single-use approval, activity and history")
        var edited = tools
        edited[0].description = "Different action"
        try d.toolSettings.save(connection, tools: edited, approved: [entry.tool.name], enabled: true, policy: &d.toolPolicy)
        try check(d.toolPolicy.users[0].grants.isEmpty, "schema change must invalidate grant")
        try d.commitTools { $0.users[0].grants.insert(entry.id) }
        connection.env["TEST_ONLY_CREDENTIAL"] = "replacement"
        try d.toolSettings.save(connection, tools: tools, approved: [entry.tool.name], enabled: true, policy: &d.toolPolicy)
        try check(d.toolPolicy.users[0].grants.isEmpty && vault.records.count == 1, "connection change invalidation")
        d.removeServer(d.toolPolicy.servers[0])
        try check(vault.records.isEmpty && d.toolPolicy.approved.isEmpty, "removal")
        print("PASS definition and connection changes revoke access, removal clears vault")
    }
}
