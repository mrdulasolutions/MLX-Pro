import SwiftUI

struct ConnectionDraft: Identifiable {
    let connection: MCPConnection
    var record: MCPServer?
    var id: String { connection.id }
}

struct MCPServersView: View {
    @EnvironmentObject private var d: Workspace
    @State private var editor: ConnectionDraft?
    @State private var run: MCPServer?
    @State private var removing: MCPServer?

    var body: some View {
        PageBody {
            HStack(alignment: .center) {
                Blurb("MCP servers", "Connect trusted tools to Chat and your private API.")
                Spacer()
                Button { editor = .init(connection: MCPConnection()) } label: {
                    Label("Add Server", systemImage: "plus")
                }.buttonStyle(.borderedProminent).controlSize(.large).disabled(!d.installed || d.toolConfigError)
            }
            if d.toolConfigError {
                Label("Check access.json in Application Support before changing tool access.", systemImage: "exclamationmark.triangle")
            }
            if d.toolRestartNeeded {
                Label("Some connections aren’t loaded. Check Keychain and restart the local or cluster server. Revocations apply immediately.", systemImage: "arrow.clockwise")
                    .foregroundStyle(.secondary)
            }
            if !d.toolPolicy.servers.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Your connections").font(.title3.bold())
                    ForEach(d.toolPolicy.servers) { server in row(server) }
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                Text("Connect a service").font(.title3.bold())
                Panel {
                    preset(.firecrawl, "Search and extract web pages")
                    Divider()
                    preset(.treg, "Live data and connected team actions")
                    Divider()
                    preset(.custom, "Streamable HTTP endpoint or local executable")
                }.disabled(!d.installed || d.toolConfigError)
            }
            VStack(alignment: .leading, spacing: 9) {
                Label("Only approved tools are available", systemImage: "checkmark.shield")
                    .font(.headline)
                Text("Choose connections for one Chat reply or run a tool manually. API users start with model access only. Tool calls can share data, change accounts or spend credits on the connected service.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Manage API Access") { d.page = .access }.buttonStyle(.link)
            }
        }
        .sheet(item: $editor) { ConnectionEditor(draft: $0) }
        .sheet(item: $run) { ToolRunner(server: $0) }
        .alert("Remove server?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { server in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { d.removeServer(server) }
        } message: { s in Text("Remove \(s.name), its Keychain entry and all associated tool grants? This won’t cancel a call already in progress.") }
    }

    private func manage(_ server: MCPServer) {
        do { editor = .init(connection: try d.toolSettings.connection(server), record: server) }
        catch { d.problem = error.localizedDescription }
    }

    private func preset(_ service: MCPService, _ detail: String) -> some View {
        let servers = d.toolPolicy.servers.filter { $0.displayService == service }
        return HStack(spacing: 14) {
            Image(systemName: service.symbol).font(.title2).foregroundStyle(Color.brass)
                .frame(width: 38, height: 38).background(Color.brass.opacity(0.10), in: .rect(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text(service.title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if servers.isEmpty {
                Button("Connect…") { editor = .init(connection: service.preset) }
                    .accessibilityLabel("Connect \(service.title)")
            } else {
                statusBadge(servers)
                if servers.count == 1 {
                    Button("Manage…") { manage(servers[0]) }
                        .accessibilityLabel("Manage \(servers[0].name)")
                } else {
                    Menu("Manage") {
                        ForEach(servers) { server in
                            Button("\(server.name) · \(d.connectionStatus(server).rawValue)…") { manage(server) }
                        }
                    }.fixedSize().accessibilityLabel("Manage \(service.title) connections")
                }
            }
        }
    }

    private func statusBadge(_ servers: [MCPServer]) -> some View {
        let states = servers.map { d.connectionStatus($0) }
        let connected = states.filter { $0 == .connected }.count
        let restart = states.contains(.restart)
        let label = if restart { Workspace.ConnectionStatus.restart.rawValue }
            else if connected == 0 { Workspace.ConnectionStatus.disabled.rawValue }
            else if servers.count == 1 { Workspace.ConnectionStatus.connected.rawValue }
            else { "\(connected) of \(servers.count) connected" }
        let color: Color = restart ? .orange : connected == 0 ? .secondary : .green
        return Label(label, systemImage: restart ? "arrow.clockwise" : connected == 0 ? "pause.circle" : "checkmark.circle.fill")
            .font(.callout.weight(.medium)).foregroundStyle(color).fixedSize()
            .help(restart ? "Check Keychain and restart the running model server to load this connection."
                : "Saved connections with approved tools are marked connected. No live request was sent.")
    }

    private func row(_ s: MCPServer) -> some View {
        Panel {
            HStack(spacing: 12) {
                Toggle("Enable \(s.name)", isOn: Binding(get: { s.enabled }, set: { enabled in
                    var copy = s
                    copy.enabled = enabled
                    do { try d.commitTools { $0.update(copy, resetGrants: false) } }
                    catch { d.problem = error.localizedDescription }
                })).labelsHidden().toggleStyle(.switch).disabled(s.allowed.isEmpty)
                VStack(alignment: .leading, spacing: 4) {
                    Text(s.name).font(.headline).lineLimit(1)
                    Text("\(s.transport == "http" ? "HTTP" : "Local process")  ·  \(s.allowed.count) of \(s.tools.count) approved")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Run Tool…") { run = s }.disabled(!s.enabled || s.allowed.isEmpty)
                Button("Manage…") { manage(s) }
                Menu {
                    Button("Remove Server…", role: .destructive) { removing = s }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize().help("Server actions")
            }
        }
    }
}

struct ToolFilter {
    let matches: [MCPTool]
    let names: Set<String>
    let filtered: Bool

    init(_ tools: [MCPTool], search: String) {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        filtered = !query.isEmpty
        matches = query.isEmpty ? tools : tools.filter { $0.name.localizedCaseInsensitiveContains(query) }
        names = Set(matches.map(\.name))
    }

    func select(in selection: inout Set<String>) { selection.formUnion(names) }
    func clear(in selection: inout Set<String>) { selection.subtract(names) }
}

struct ConnectionEditor: View {
    @EnvironmentObject private var d: Workspace
    @Environment(\.dismiss) private var dismiss
    let draft: ConnectionDraft
    @State private var settings: MCPConnection
    @State private var arguments: String
    @State private var environment: String
    @State private var tools: [MCPTool]
    @State private var allowed: Set<String>
    @State private var discovered: MCPConnection?
    @State private var working = false
    @State private var confirmProcess = false
    @State private var errorText = ""
    @State private var search = ""

    init(draft: ConnectionDraft) {
        self.draft = draft
        let c = draft.connection
        _settings = State(initialValue: c)
        _arguments = State(initialValue: String(decoding: (try? JSONEncoder().encode(c.args)) ?? Data(), as: UTF8.self))
        _environment = State(initialValue: c.env.isEmpty ? "" : String(decoding: (try? JSONEncoder().encode(c.env)) ?? Data(), as: UTF8.self))
        _tools = State(initialValue: draft.record?.tools ?? [])
        _allowed = State(initialValue: draft.record?.allowed ?? [])
        _discovered = State(initialValue: draft.record == nil ? nil : c)
    }

    private var connection: MCPConnection? {
        var c = settings
        c.name = c.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.name.isEmpty, c.name.count <= 70 else { return nil }
        if c.transport == "stdio" {
            guard c.command.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: c.command),
                  let args = try? JSONDecoder().decode([String].self, from: Data(arguments.utf8)),
                  let env = try? JSONDecoder().decode([String: String].self, from: Data((environment.isEmpty ? "{}" : environment).utf8)) else { return nil }
            c.url = ""; c.token = ""; c.args = args; c.env = env
        } else {
            c.url = c.url.trimmingCharacters(in: .whitespacesAndNewlines)
            c.token = c.token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URLComponents(string: c.url), let host = url.host, !host.isEmpty,
                  url.user == nil, url.password == nil, url.fragment == nil,
                  url.scheme == "https" || (url.scheme == "http" && ["localhost","127.0.0.1","[::1]"].contains(host)) else { return nil }
            c.command = ""; c.args = []; c.env = [:]
        }
        return c
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.record == nil ? "Connect an MCP server" : "Manage \(draft.connection.name)").font(.title2.bold())
            VStack(spacing: 10) {
                TextField("Server name", text: $settings.name)
                Picker("Transport", selection: $settings.transport) {
                    Text("Streamable HTTP").tag("http")
                    Text("Local process").tag("stdio")
                }.pickerStyle(.segmented).labelsHidden()
                if settings.transport == "http" {
                    TextField("https://example.com/mcp", text: $settings.url)
                        .onChange(of: settings.url) { _, _ in
                            if !settings.token.isEmpty {
                                settings.token = ""
                                errorText = "The endpoint changed. Re-enter its token if needed."
                            }
                        }
                    SecureField("Bearer token, if required", text: $settings.token)
                    if settings.service == .treg {
                        warning("Enter a Treg MCP bearer key. Treg’s call tool can perform many actions and spend credits. Limit the connected account’s permissions.")
                    } else if settings.service == .firecrawl {
                        warning("Discover public tools without a key, or enter a Firecrawl API key for your account. Calls can consume credits.")
                    } else {
                        warning("Use a trusted HTTPS endpoint or localhost. Put credentials in the token field. Discovery contacts the server.")
                    }
                } else {
                    HStack {
                        TextField("Absolute executable path", text: $settings.command)
                        Button("Choose…") {
                            let picker = NSOpenPanel()
                            if picker.runModal() == .OK, let url = picker.url { settings.command = url.path }
                        }
                    }
                    TextField("Arguments as a JSON array", text: $arguments)
                    SecureField("Environment as a JSON object, optional", text: $environment)
                    warning("Use an installed executable with a JSON string array for arguments. It runs with your Mac account’s permissions.")
                }
            }.textFieldStyle(.roundedBorder).disabled(working)
            HStack {
                Button(working ? "Discovering…" : "Discover Tools") {
                    if settings.transport == "stdio" { confirmProcess = true } else { discover() }
                }.disabled(connection == nil || working)
                if working { ProgressView().controlSize(.small) }
                Spacer()
                if connection == discovered && discovered != nil {
                    Text("\(tools.count) discovered · \(allowed.count) selected").foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if let c = connection, c == discovered {
                if tools.isEmpty { Text("This server returned no tools.").foregroundStyle(.secondary) }
                else {
                    let visible = ToolFilter(tools, search: search)
                    HStack {
                        TextField("Search tools", text: $search).textFieldStyle(.roundedBorder)
                        Button(visible.filtered ? "Select Matches" : "Select All") {
                            visible.select(in: &allowed)
                        }.disabled(visible.names.isSubset(of: allowed))
                        Button(visible.filtered ? "Clear Matches" : "Clear All") {
                            visible.clear(in: &allowed)
                        }.disabled(visible.names.isDisjoint(with: allowed))
                    }.disabled(working)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if visible.matches.isEmpty { Text("No matching tools.").foregroundStyle(.secondary) }
                            ForEach(visible.matches) { tool in
                                ToolGrantRow(tool: tool, selection: $allowed, key: tool.name)
                            }
                        }
                    }.disabled(working)
                }
                if draft.record != nil && c != draft.connection {
                    warning("Changing connection details resets user grants. Restart any active server to load the replacement.")
                }
            } else {
                Text("Discover tools, then choose which ones to approve. Connection details are stored in Keychain.").foregroundStyle(.secondary)
                Spacer()
            }
            if !errorText.isEmpty { Text(errorText).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            Divider()
            HStack {
                Text("Unapproved tools stay blocked.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(allowed.isEmpty ? "Save Disabled" : "Save & Enable") { save() }
                    .buttonStyle(.borderedProminent).disabled(working || connection == nil || discovered != connection || d.toolConfigError)
            }
        }
        .padding(24).frame(width: 566, height: 590)
        .alert("Run local executable?", isPresented: $confirmProcess) {
            Button("Cancel", role: .cancel) {}
            Button("Run & Discover") { discover() }
        } message: { Text("\(settings.command) will run on this Mac with the arguments above. Only continue if you trust the executable, any scripts and all arguments.") }
    }

    private func warning(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    func discover() {
        guard let c = connection else { return }
        working = true
        errorText = ""
        Task {
            defer { working = false }
            do {
                let fresh = try await d.toolClient.discover(c)
                if c != discovered { allowed = [] }
                else { allowed.formIntersection(fresh.filter { tools.contains($0) }.map(\.name)) }
                discovered = c
                tools = fresh
                search = ""
            } catch { errorText = error.localizedDescription }
        }
    }

    func save() {
        guard let c = connection, discovered == c else { return }
        guard !d.toolPolicy.servers.contains(where: { $0.name.localizedCaseInsensitiveCompare(c.name) == .orderedSame && $0.id != c.id }) else {
            errorText = "Use a unique server name."
            return
        }
        do {
            try d.toolSettings.save(c, tools: tools, approved: allowed, enabled: !allowed.isEmpty, policy: &d.toolPolicy)
            d.chosenConnections.removeAll()
            dismiss()
        } catch { errorText = error.localizedDescription }
    }
}

struct ToolGrantRow: View {
    let tool: MCPTool
    @Binding var selection: Set<String>
    let key: String
    var title: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(isOn: Binding(get: { selection.contains(key) }, set: { on in
                if on { selection.insert(key) } else { selection.remove(key) }
            })) { Text(verbatim: title ?? tool.name).fontWeight(.medium) }
            if let text = tool.description, !text.isEmpty {
                Text(verbatim: text).font(.callout).foregroundStyle(.secondary).lineLimit(3).padding(.leading, 21)
            }
            DisclosureGroup("Details and input schema") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: tool.description ?? "").textSelection(.enabled)
                    Text(verbatim: tool.schema).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }.font(.caption).padding(.leading, 21)
        }
    }
}

struct ToolReview: View {
    @EnvironmentObject private var d: Workspace
    let proposal: ToolProposal
    var body: some View {
        let entry = d.toolChoices.first { $0.id == proposal.tool }
        VStack(alignment: .leading, spacing: 14) {
            Label("Review tool call", systemImage: "hand.raised").font(.title2.bold())
            Text(verbatim: entry?.label ?? "Tool no longer available").font(.headline)
            Text("Check what the model wants to send. This call could share private data, change an account or spend credits. Approval expires after 90 seconds.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(verbatim: proposal.arguments).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }.background(.quaternary, in: .rect(cornerRadius: 10))
            HStack {
                Spacer()
                Button("Decline & Stop") { d.decide(proposal, allow: false) }.keyboardShortcut(.cancelAction)
                Button("Allow Once") { d.decide(proposal, allow: true) }.buttonStyle(.borderedProminent).disabled(entry == nil)
            }
        }.padding(24).frame(width: 540, height: 420)
    }
}
