import SwiftUI

struct APIAccessView: View {
    @EnvironmentObject private var d: Workspace
    @State private var editor: APIUser?
    @State private var deleting: APIUser?

    var body: some View {
        PageBody {
            HStack {
                Blurb("Who can use the server?", "Give each person or app a key. Pick where it works and which tools and files it can use.")
                Spacer()
                Button { editor = APIUser(name: "") } label: {
                    Label("Add User", systemImage: "person.badge.plus")
                }.buttonStyle(.borderedProminent).controlSize(.large).disabled(d.toolConfigError)
            }
            if d.toolConfigError {
                Label("Check the owner and permissions of Tools/access.json.", systemImage: "exclamationmark.triangle")
            }
            Panel {
                Label("Owner · This Mac", systemImage: "person.crop.circle.badge.checkmark").font(.headline)
                Text("Keep your owner key private. It can read every collection and use all the tools you turn on. It changes each time you start the server.").foregroundStyle(.secondary)
                Button("Open Server") { d.page = .server }.buttonStyle(.link)
            }
            VStack(alignment: .leading, spacing: 12) {
                Text("User keys").font(.title3.bold())
                if d.toolPolicy.users.isEmpty {
                    Panel {
                        Label("No user keys yet", systemImage: "key").font(.headline)
                        Text("Choose Add User. Turn on network access if they need to connect from another device.").foregroundStyle(.secondary)
                        Button("Manage MCP Servers") { d.page = .mcp }.buttonStyle(.link)
                    }
                }
                ForEach(d.toolPolicy.users) { user in
                    Panel {
                        HStack(spacing: 12) {
                            Toggle("Enable \(user.name)", isOn: Binding(get: { user.enabled }, set: { value in
                                do {
                                    try d.commitTools { policy in
                                        if let i = policy.users.firstIndex(where: { $0.id == user.id }) { policy.users[i].enabled = value }
                                    }
                                } catch { d.problem = error.localizedDescription }
                            })).labelsHidden().toggleStyle(.switch)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: user.name).font(.headline).lineLimit(1)
                                let count = d.toolPolicy.approved.filter { user.grants.contains($0.id) }.count
                                let scope = user.networkAllowed == true ? "Network allowed" : "This Mac only"
                                let files = user.knowledge?.count ?? 0
                                Text(user.enabled ? "\(scope) · \(count) tools · \(files) collections" : "Access off")
                                    .foregroundStyle(.secondary).font(.callout)
                            }
                            Spacer()
                            Button("Manage…") { editor = user }
                            Button { deleting = user } label: {
                                Label("Revoke and delete", systemImage: "trash").labelStyle(.iconOnly)
                            }.help("Revoke and delete user")
                        }
                    }
                }
            }
            Text("Keys stay valid when you restart. Changes take effect on the next request or tool call. Turn off the last network key to stop sharing.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .sheet(item: $editor) { UserEditor(user: $0) }
        .alert("Revoke this key?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { user in
            Button("Cancel", role: .cancel) {}
            Button("Revoke & Delete", role: .destructive) {
                do { try d.commitTools { $0.users.removeAll { $0.id == user.id } } }
                catch { d.problem = error.localizedDescription }
            }
        } message: { user in Text("Remove \(user.name) and all of their tool permissions?") }
    }
}

struct UserEditor: View {
    @EnvironmentObject private var d: Workspace
    @Environment(\.dismiss) private var dismiss
    @State var user: APIUser
    @State private var key = ""
    @State private var search = ""
    @State private var errorText = ""
    @State private var rotate = false
    @State private var copied = false
    private var newUser: Bool { user.tokenHash.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            if key.isEmpty {
                Text(newUser ? "New API user" : "Manage API access").font(.title2.bold())
                TextField("App or user name", text: $user.name).textFieldStyle(.roundedBorder)
                Toggle("Allow network access", isOn: Binding(
                    get: { user.networkAllowed == true }, set: { user.networkAllowed = $0 }
                )).toggleStyle(.switch)
                Text(user.networkAllowed == true
                     ? "This key also works on other devices while you share in Server."
                     : "This key works on this Mac only. It lets the user chat with the model.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !d.collections.isEmpty {
                    HStack {
                        Text("Knowledge").font(.headline)
                        Spacer()
                        Menu("Collections (\(user.knowledge?.count ?? 0))") {
                            ForEach(d.collections) { group in
                                Toggle(group.name, isOn: Binding(get: {
                                    user.knowledge?.contains(group.id) == true
                                }, set: { on in
                                    var ids = user.knowledge ?? []
                                    if on { ids.insert(group.id) } else { ids.remove(group.id) }
                                    user.knowledge = ids
                                }))
                            }
                            Divider()
                            Button("Clear Collections") { user.knowledge = [] }
                        }.fixedSize()
                    }
                    Text("This key can read all text in selected collections, including files you add later.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Text("Tool permissions").font(.headline)
                    Spacer()
                    Button("Clear All") { user.grants = [] }.disabled(user.grants.isEmpty)
                }
                Text("This user and the model can run any tool you select without asking you first. Some tools cost money.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if d.toolPolicy.servers.allSatisfy({ $0.allowed.isEmpty }) {
                    Text("Approve tools in MCP Servers to grant access here.").foregroundStyle(.secondary)
                    Spacer()
                } else {
                    TextField("Filter by server or tool", text: $search).textFieldStyle(.roundedBorder)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(d.toolPolicy.servers) { server in
                                ForEach(server.approved.filter { search.isEmpty || $0.label.localizedCaseInsensitiveContains(search) }) { entry in
                                    ToolGrantRow(tool: entry.tool, selection: $user.grants, key: entry.id,
                                                 title: entry.label + (server.enabled ? "" : " (server off)"))
                                }
                            }
                        }
                    }
                }
                if !errorText.isEmpty { Text(errorText).foregroundStyle(.red) }
                Divider()
                HStack {
                    if !newUser { Button("Replace Key…") { rotate = true } }
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(newUser ? "Create Key" : "Save") { save(replace: newUser) }.buttonStyle(.borderedProminent)
                }
            } else {
                Label("Key for \(user.name)", systemImage: "key.fill").font(.title2.bold())
                Text("Copy this key now. You won’t see it again. Send it only to the person who needs it.")
                if user.networkAllowed == true { Text("Open Server to start sharing and get the network address.").foregroundStyle(.secondary) }
                Text(verbatim: key).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    .padding().background(.quaternary, in: .rect(cornerRadius: 9))
                HStack {
                    Button(copied ? "Copied" : "Copy Key") {
                        let p = NSPasteboard.general
                        p.clearContents()
                        p.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
                        copied = p.setString(key, forType: .string)
                    }
                    Spacer()
                    Button("Done") { key = ""; dismiss() }.buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(24).frame(width: 520, height: key.isEmpty ? (d.collections.isEmpty ? 560 : 642) : 300)
        .interactiveDismissDisabled(!key.isEmpty)
        .alert("Replace this API key?", isPresented: $rotate) {
            Button("Cancel", role: .cancel) {}
            Button("Save & Replace", role: .destructive) { save(replace: true) }
        } message: { Text("This saves your edits and revokes the previous key immediately.") }
    }

    private func save(replace: Bool) {
        var next = user
        next.name = next.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...70).contains(next.name.count), !d.toolPolicy.users.contains(where: {
            $0.id != next.id && $0.name.localizedCaseInsensitiveCompare(next.name) == .orderedSame
        }) else { errorText = "Choose a unique name up to 70 characters."; return }
        do {
            let token = replace ? try next.issue() : ""
            try d.commitTools { p in
                if let i = p.users.firstIndex(where: { $0.id == next.id }) { p.users[i] = next }
                else { p.users.append(next) }
            }
            if !token.isEmpty { user = next; key = token }
            else { dismiss() }
        } catch { errorText = error.localizedDescription }
    }
}

struct ToolRunner: View {
    @EnvironmentObject private var d: Workspace
    @Environment(\.dismiss) private var dismiss
    let server: MCPServer
    @State private var selected = ""
    @State private var arguments = "{}"
    @State private var result = ""
    @State private var errorText = ""
    @State private var working = false
    @State private var confirm = false
    private var entry: ToolEntry? { server.approved.first(where: { $0.id == selected }) ?? server.approved.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Run a tool · \(server.name)").font(.title2.bold()).lineLimit(1)
            Picker("Tool", selection: Binding(get: { entry?.id ?? "" }, set: {
                selected = $0; result = ""; arguments = "{}"; errorText = ""
            })) {
                ForEach(server.approved) { Text(verbatim: $0.tool.name).tag($0.id) }
            }.disabled(working)
            if let entry {
                Text(verbatim: entry.tool.description ?? "").lineLimit(3).foregroundStyle(.secondary)
                DisclosureGroup("Input schema") {
                    ScrollView {
                        Text(verbatim: entry.tool.schema).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 115)
                }
                Text("JSON arguments").font(.headline)
                TextEditor(text: $arguments).font(.system(.callout, design: .monospaced))
                    .frame(minHeight: 65, maxHeight: 120).disabled(working)
                HStack {
                    Button("Run Tool…") { confirm = true }.buttonStyle(.borderedProminent).disabled(working)
                    if working { ProgressView().controlSize(.small) }
                    Spacer()
                }
                .alert("Run \(entry.tool.name)?", isPresented: $confirm) {
                    Button("Cancel", role: .cancel) {}
                    Button("Run Once") {
                        working = true; errorText = ""; result = ""
                        Task {
                            defer { working = false }
                            do { result = try await d.runTool(entry, arguments: arguments) }
                            catch { errorText = error.localizedDescription }
                        }
                    }
                } message: { Text("Send these arguments to \(server.name)? This can change data or spend credits. Review the result before adding it to Chat.") }
            }
            Divider()
            if !errorText.isEmpty { Text(errorText).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            ScrollView {
                Text(verbatim: result.isEmpty ? "The result will appear here." : result).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Copy Result") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(result, forType: .string)
                }.disabled(result.isEmpty)
                Button("Attach to Chat") {
                    guard let entry else { return }
                    let file = ChatAttachment(kind: .document, name: entry.tool.name + " result", text: result)
                    do {
                        try d.validateFiles(d.filesToSend + [file])
                        d.filesToSend.append(file)
                        d.page = .chat
                        dismiss()
                    } catch { errorText = error.localizedDescription }
                }.disabled(result.isEmpty || d.chatBusy || d.viewOnly)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
            }
        }.padding(24).frame(width: 555, height: 575).interactiveDismissDisabled(working)
    }
}
