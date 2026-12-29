import SwiftUI

struct ServerView: View {
    @EnvironmentObject private var d: Workspace
    @State private var copied = ""
    @State private var pending: ShareAddress?
    @State private var newUser: APIUser?
    @State private var details = false
    private var link: NetworkShare { d.sharing }
    private var names: String { d.networkUsers.map(\.name).joined(separator: ", ") }

    var body: some View {
        PageBody {
            Blurb("Share a model", "Let other apps send questions to your Mac or cluster. Your saved chats stay private.")
            Panel {
                HStack {
                    Label(d.online ? (d.job == .cluster ? "Running on your cluster" : "Running on this Mac") :
                            d.idle ? "Server is off" : d.status,
                          systemImage: d.online ? "checkmark.circle.fill" : "server.rack")
                        .font(.headline)
                    Spacer()
                    if d.online {
                        Button("Open Chat") { d.page = .chat }
                        Button(d.job == .cluster ? "Stop Cluster" : "Stop Server") { d.stop() }
                            .disabled(d.chatBusy)
                    } else {
                        Button("Start Server") { d.start() }.buttonStyle(.borderedProminent)
                            .controlSize(.large).disabled(!d.canServe)
                    }
                }
                if d.online {
                    copyRow("Model ID", d.servingName, "model")
                    if link.active { Text("Stopping the server ends network access too.").foregroundStyle(.secondary) }
                } else {
                    ChooseModel(forServer: true)
                    HStack {
                        if let hint = d.serverHint {
                            Text(hint).fixedSize(horizontal: false, vertical: true)
                            Button("Open Chat") { d.page = .chat }.buttonStyle(.link)
                        } else {
                            Text("Choose a text model to run on this Mac.").foregroundStyle(.secondary)
                            Button("Use a Cluster") { d.page = .cluster }.buttonStyle(.link)
                        }
                    }
                }
            }
            network
            Panel {
                HStack {
                    Label("Apps on this Mac", systemImage: "desktopcomputer").font(.headline)
                    Spacer()
                    Button("Add Local User…") { newUser = APIUser(name: "") }.disabled(d.toolConfigError)
                }
                Text("Use this address and a user key from API Access.").foregroundStyle(.secondary)
                copyRow("Local URL", d.endpoint, "local")
                DisclosureGroup("Port, owner key and API examples", isExpanded: $details) {
                    advanced.padding(.top, 10)
                }
            }
        }
        .onAppear { link.scan() }
        .sheet(item: $newUser) { UserEditor(user: $0) }
        .confirmationDialog("Share this model on your network?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { address in
            Button("Start Sharing") { d.share(address) }
            Button("Cancel", role: .cancel) {}
        } message: { address in
            Text("Anyone with a network key for \(names) can use this model and their allowed tools on \(address.name) at \(address.ip). Only share on a network you trust.")
        }
    }

    private var network: some View {
        Panel {
            HStack {
                Label("Share on My Network", systemImage: "network").font(.headline)
                Spacer()
                if link.running {
                    if !link.active { ProgressView().controlSize(.small) }
                    Button("Stop Sharing") { link.stop() }
                } else if d.online && !d.networkUsers.isEmpty && link.selected != nil {
                    Button("Start Sharing…") { pending = link.selected }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                } else {
                    Text("Off").foregroundStyle(.secondary)
                }
            }
            if link.active {
                Label("Sharing is on. You can stop sharing and keep chatting here.", systemImage: "lock.fill")
                    .foregroundStyle(.primary)
                copyRow("Network URL", link.url, "network")
                Text("Send the address, model ID and public certificate to each user. The certificate helps their app check it reached your Mac. Send the key in private.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Save Certificate…") { saveCertificate() }
                    DisclosureGroup("Check the certificate") {
                        Text("SHA-256  " + link.fingerprint).font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                DisclosureGroup("How to connect from another device") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("1. Join the same network. Use an app that lets you pick a trusted certificate.")
                        Text("2. Choose MLX Pro.crt in that app. Enter the network URL, model ID and your user key.")
                        Text("3. Send a test message. If the app can’t check the certificate, keep sharing off for that app.")
                        example("Test with curl", "curl --cacert \"MLX Pro.crt\" \(link.url)/models -H \"Authorization: Bearer $MLX_PRO_KEY\"", "test")
                    }.padding(.top, 8).fixedSize(horizontal: false, vertical: true)
                }
            } else if !link.running {
                Text(d.online ? "Let people on the same Wi-Fi or Ethernet network use this model. Each person needs a key." :
                        "Start the server or a cluster first. Sharing stays off until you turn it on.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if d.online {
                    HStack {
                        if link.addresses.isEmpty {
                            Text("Join a private Wi-Fi or Ethernet network.")
                        } else {
                            Picker("Network", selection: Binding(get: { link.selection }, set: { link.selection = $0 })) {
                                ForEach(link.addresses) { address in
                                    Text("\(address.name) · \(address.ip)").tag(address.id)
                                }
                            }.frame(maxWidth: 350, alignment: .leading)
                        }
                        Button("Refresh") { link.scan() }
                    }
                }
            } else {
                Text("Starting a secure connection…")
            }
            if let message = link.message { Label(message, systemImage: "exclamationmark.triangle") }
            Divider()
            HStack {
                Text(d.networkUsers.isEmpty ? "No one has network access." : "Allowed keys · \(names)")
                    .lineLimit(2).help(names)
                Spacer()
                if d.networkUsers.isEmpty {
                    Button("Add Network User…") { newUser = APIUser(name: "", networkAllowed: true) }.disabled(d.toolConfigError)
                }
                Button(d.toolPolicy.users.isEmpty ? "API Access" : "Manage Access") { d.page = .access }.buttonStyle(.link)
            }
        }
    }

    private var advanced: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Port")
                TextField("Port", value: $d.port, format: .number.grouping(.never)).frame(width: 76).disabled(!d.idle)
                Text("Stop the server to change the port.").foregroundStyle(.secondary)
                Spacer()
                Button(copied == "key" ? "Copied" : "Copy Owner Key") { copy(d.key, "key") }.disabled(!d.online)
            }
            Text("Keep the owner key on this Mac. It can run all approved tools. It changes each time the server starts.")
            Text("Text only · One request at a time · Streaming available · Temperature 0").foregroundStyle(.secondary)
            if d.online {
                Text(d.toolRestartNeeded ? "Restart to load new connections." : d.supportsTools ? "The model can call tools." : "Only apps can call tools with this model.")
                if d.tokens > 0 { Text("Last reply · \(d.tokens) tokens · \(d.rate,specifier:"%.1f") tok/s · \(d.peak,specifier:"%.2f") GB peak") }
            }
            let modelID = d.online ? d.servingName : (d.model?.key ?? "model-id").replacingOccurrences(of: "[^a-zA-Z0-9_.-]", with: "_", options: .regularExpression)
            let request = """
            curl \(d.endpoint)/chat/completions \\
              -H "Authorization: Bearer $MLX_PRO_KEY" \\
              -H "Content-Type: application/json" \\
              -d '{"model":"\(modelID)","messages":[{"role":"user","content":"Hello"}]}'
            """
            example("Send a message from this Mac", request, "example")
            example("List tools for this key", "curl \(d.endpoint)/tools -H \"Authorization: Bearer $MLX_PRO_KEY\"", "list")
        }
    }

    private func copyRow(_ title: String, _ value: String, _ id: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Text(verbatim: value).font(.system(.body, design: .monospaced)).textSelection(.enabled)
            Spacer()
            Button(copied == id ? "Copied" : "Copy") { copy(value, id) }.accessibilityLabel("Copy \(title)")
        }
    }

    private func example(_ title: String, _ value: String, _ id: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text(verbatim: value).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            Button(copied == id ? "Copied" : "Copy Command") { copy(value, id) }
        }
    }

    private func saveCertificate() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "MLX Pro.crt"
        let pem = link.certificate
        guard !pem.isEmpty, panel.runModal() == .OK, let file = panel.url else { return }
        do { try pem.write(to: file, atomically: true, encoding: .utf8) }
        catch { d.problem = error.localizedDescription }
    }

    private func copy(_ value: String, _ title: String) {
        NSPasteboard.general.clearContents()
        if title == "key" { NSPasteboard.general.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")) }
        NSPasteboard.general.setString(value, forType: .string)
        copied = title
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if copied == title { copied = "" } }
    }
}

struct ClusterPair {
    var localID = ""
    var port = ""
    var login = ""
    var remotePort = ""

    var validLogin: Bool {
        login != "127.0.0.1" && login.count <= 255 &&
        login.wholeMatch(of: #/(?:[a-zA-Z0-9_][a-zA-Z0-9_.-]*@)?[a-zA-Z0-9][a-zA-Z0-9.-]*/#) != nil
    }
    var validPort: Bool { remotePort.wholeMatch(of: #/rdma_en[0-9]+/#) != nil }

    func map(addresses: [ShareAddress], ports: [String]) -> Data? {
        guard let local = addresses.first(where: { $0.id == localID }), ports.contains(port),
              validLogin, validPort else { return nil }
        let hosts: [[String: Any]] = [
            ["ssh": "127.0.0.1", "ips": [local.ip], "rdma": [NSNull(), port] as [Any]],
            ["ssh": login, "rdma": [remotePort, NSNull()] as [Any]]
        ]
        return try? JSONSerialization.data(withJSONObject: ["backend": "jaccl", "hosts": hosts])
    }
}

struct ClusterView: View {
    @EnvironmentObject private var d: Workspace
    @State private var confirm = false
    @State private var help = false
    private var addresses: [ShareAddress] { d.sharing.addresses }
    private var others: String { d.useHostFile ? d.peers.dropFirst().joined(separator: ", ") : d.pair.login }
    private var ready: Bool {
        d.canServe && !d.rdma.isEmpty && downloaded &&
            (d.useHostFile ? d.hosts != nil : d.pair.map(addresses: addresses, ports: d.rdma) != nil)
    }
    private var downloaded: Bool {
        guard let model = d.model, model.manifest.revision != nil else { return false }
        return model.url.deletingLastPathComponent().standardizedFileURL.path == Workspace.root.appendingPathComponent("Models").standardizedFileURL.path
    }

    var body: some View {
        PageBody {
            Blurb("Use Macs together", "Run one large model across two or more Macs. Each Mac holds part of the model in memory.")
            if d.job == .cluster {
                Panel {
                    Label(d.online ? d.status : "Connecting your Macs…", systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.headline)
                    Text("This Mac and \(others) work together on each reply.")
                    if d.online {
                        HStack {
                            Button("Open Chat") { d.page = .chat }.buttonStyle(.borderedProminent)
                            Button("Open Server") { d.page = .server }
                            Spacer()
                            Button("Stop Cluster") { d.stop() }.disabled(d.chatBusy)
                        }
                        Text("Use Server to let other apps talk to this cluster.").foregroundStyle(.secondary)
                    }
                }
            } else {
                if d.online {
                    Panel {
                        Label("This Mac is running a model.", systemImage: "server.rack").font(.headline)
                        Text("Stop the server before you start a cluster. This also ends any network sharing.")
                        Button("Stop Server") { d.stop() }.disabled(d.chatBusy)
                    }
                }
                setup
                connections
                Panel {
                    Text("3. Choose a model").font(.headline)
                    ChooseModel(adapters: false, forServer: true)
                    if let hint = d.serverHint {
                        Text(hint).fixedSize(horizontal: false, vertical: true)
                    } else if !downloaded {
                        Text("Download the same model in MLX Pro on each Mac. A folder you added by hand won’t work.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    DisclosureGroup("How to split the work") {
                        VStack(alignment: .leading, spacing: 8) {
                            Picker("Split", selection: $d.split) {
                                Text("Tensor").tag("tensor")
                                Text("Pipeline").tag("pipeline")
                            }.pickerStyle(.segmented).frame(maxWidth: 320).disabled(!d.idle)
                            Text(d.split == "tensor" ? "Each Mac helps with each step. Try this first." :
                                    "Each Mac handles different steps. The model must support pipeline mode and have a weight index.")
                        }.padding(.top, 8)
                    }
                    HStack {
                        Text("This feature is in testing. Use Macs you trust.").foregroundStyle(.secondary)
                        Spacer()
                        Button("Start Cluster…") { confirm = true }.buttonStyle(.borderedProminent)
                            .controlSize(.large).disabled(!ready)
                    }
                }
            }
        }
        .onAppear { if d.job != .cluster { refresh() } }
        .confirmationDialog("Connect to these Macs?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Connect and Start") { d.start(cluster: true) }
        } message: {
            Text("MLX Pro will start the base model on this Mac and \(others) using SSH. These Macs can read your messages and tool results.")
        }
    }

    private var setup: some View {
        Panel {
            HStack {
                Text("1. Connect your Macs").font(.headline)
                Spacer()
                Button("Rescan") { refresh() }
            }
            Text("Use a Thunderbolt 5 cable between each pair of Macs. Use macOS 26.2 or later on each one.")
                .fixedSize(horizontal: false, vertical: true)
            if d.rdma.isEmpty {
                Label("No ports are ready. Check the cable and turn on RDMA on each Mac.", systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Label("Ports on this Mac · " + d.rdma.joined(separator: ", "), systemImage: "bolt.fill")
            }
            DisclosureGroup("How to set up each Mac", isExpanded: $help) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Install the same version of MLX Pro and choose Set Up on each Mac.")
                    Text("RDMA lets the Macs move data over the cable. Follow the MLX guide to turn it on.")
                    Text("Turn on Remote Login on the other Mac. Set up an SSH key and check that you can sign in without a password.")
                    Link("Read the MLX setup guide ↗", destination: URL(string: "https://ml-explore.github.io/mlx/build/html/usage/distributed.html")!)
                }.padding(.top, 8).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var connections: some View {
        Panel {
            HStack {
                Text("2. Add the other Macs").font(.headline)
                Spacer()
                Picker("Setup", selection: $d.useHostFile) {
                    Text("Two Macs").tag(false)
                    Text("Use a file").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 220)
            }
            if d.useHostFile {
                Text("For two or more Macs, save the sample file. Fill in the names, addresses and ports. Put this Mac first.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Save Template…") { saveTemplate() }
                    Button("Import JSON…") { d.openHosts() }
                    if let file = d.hosts { Text(file.lastPathComponent) }
                }
                if !d.peers.isEmpty { Text("This Mac → " + others) }
            } else {
                if !addresses.isEmpty && !d.rdma.isEmpty {
                    HStack {
                        Picker("This Mac", selection: $d.pair.localID) {
                            ForEach(addresses) { a in Text("\(a.name) · \(a.ip)").tag(a.id) }
                        }
                        Picker("Cable port", selection: $d.pair.port) {
                            ForEach(d.rdma, id: \.self) { Text($0).tag($0) }
                        }
                    }
                } else if addresses.isEmpty {
                    Text("Join a private network on both Macs, then click Rescan.").foregroundStyle(.secondary)
                }
                Text("Open Cluster on the other Mac to see its ports. Enter its login and the port for this cable.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    VStack(alignment: .leading) {
                        Text("Other Mac’s login").font(.callout)
                        TextField("Other Mac login", text: $d.pair.login, prompt: Text(verbatim: "name@mac.local"))
                    }
                    VStack(alignment: .leading) {
                        Text("Other Mac’s port").font(.callout)
                        TextField("Other Mac port", text: $d.pair.remotePort, prompt: Text("rdma_en3"))
                    }
                        .frame(maxWidth: 200)
                }.textFieldStyle(.roundedBorder)
                if !d.pair.login.isEmpty && !d.pair.validLogin {
                    Text("Use a Mac name, or a login like name@mac.local.").foregroundStyle(.secondary)
                }
                if !d.pair.remotePort.isEmpty && !d.pair.validPort {
                    Text("Enter a port name like rdma_en3.").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func refresh() {
        d.checkDevices()
        d.sharing.scan()
        if !addresses.contains(where: { $0.id == d.pair.localID }) { d.pair.localID = addresses.first?.id ?? "" }
        if !d.rdma.contains(d.pair.port) { d.pair.port = d.rdma.first ?? "" }
    }

    private func saveTemplate() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "MLX Pro Hosts.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try Data(contentsOf: Workspace.runtime.appendingPathComponent("hosts.json")).write(to: url, options: .atomic) }
        catch { d.problem = error.localizedDescription }
    }
}
