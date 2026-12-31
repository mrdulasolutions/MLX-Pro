import SwiftUI

#if !CHAT_DISPLAY_TEST
@main
#endif
struct MLXProApp: App {
    @StateObject private var desk = Workspace()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        Window("MLX Pro", id: "main") {
            Shell().environmentObject(desk)
                .task(id: phase) {
                    guard phase == .active else { return }
                    while !Task.isCancelled {
                        await desk.discovery.refreshIfDue()
                        do { try await Task.sleep(for: .seconds(900)) } catch { return }
                    }
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
                    if desk.sharing.running {
                        desk.sharing.stop()
                        desk.sharing.message = "Sharing stopped when your Mac went to sleep. Check the network before you share again."
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    desk.endReply(restoreEmpty: true)
                    desk.stop()
                }
        }
        .defaultSize(width: 1160, height: 760)
        .commands {
            SidebarCommands()
            HelpCommands(desk: desk)
            CommandGroup(replacing: .appInfo) {
                Button("About MLX Pro") { GuideTopic.about() }
                Button("Check for Updates…") {
                    desk.updatesOpen = true
                    Task { await desk.discovery.refresh() }
                }.disabled(desk.adding || desk.proposal != nil)
            }
            CommandGroup(replacing: .newItem) {
                Button("Add Model…") { desk.adding = true }
                    .disabled(!desk.idle).keyboardShortcut("o")
                Button("New Chat") { desk.page = .chat; desk.newChat(in: desk.historyFilter) }
                    .keyboardShortcut("n").disabled(desk.chatBusy)
                Button("New Project…") { desk.page = .chat; desk.showHistory = true; desk.projectCreator = true }
                    .keyboardShortcut("n", modifiers: [.command, .shift]).disabled(desk.chatBusy || desk.archive == nil)
                Button("Attach Files…") { desk.pickFiles() }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                    .disabled(desk.page != .chat || desk.chatBusy || desk.restriction(.document) != nil)
                Divider()
                Button("Export Chat as PDF…") { desk.exportChatPDF() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(desk.page != .chat || desk.chatBusy || desk.exportingPDF || desk.turns.isEmpty)
            }
            CommandMenu("Workspace") {
                ForEach(Array(Page.allCases.enumerated()), id: \.offset) { i, item in
                    Button(item.rawValue) { desk.page = item }.keyboardShortcut(KeyEquivalent(Character("\(i+1)")))
                }
                Divider()
                Button("Start Server on This Mac") { desk.start() }.disabled(!desk.canServe)
                Button("Stop Sharing") { desk.sharing.stop() }.disabled(!desk.sharing.running)
                Button("Stop Current Task") { desk.stop() }.disabled(desk.idle)
                    .keyboardShortcut(".", modifiers: .command)
            }
        }
        Window("MLX Pro Help", id: "guide") {
            HelpGuide().environmentObject(desk)
        }.defaultSize(width: 760, height: 550)
    }
}

extension Color {
    static let brass = Color(red: 0.85, green: 0.345, blue: 0.105)
    static let ember = Color(red: 1, green: 0.66, blue: 0.32)
}

extension NSImage {
    static var mlxProMark: NSImage {
        if let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconName") as? String,
           let url = Bundle.main.url(forResource: name, withExtension: "icns"),
           let icon = NSImage(contentsOf: url) { return icon }
        return NSApp.applicationIconImage
    }
}

struct Shell: View {
    @EnvironmentObject var desk: Workspace
    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(nsImage: .mlxProMark).resizable().frame(width: 40,height: 40)
                    Text("MLX Pro").font(.system(size: 19, weight: .bold, design: .rounded))
                    Spacer()
                }.padding(.horizontal, 10).padding(.vertical, 12)
                List(selection: $desk.page) {
                    Section("Workspace") {
                        row(.chat, "Ask a question")
                        row(.cluster, "Connect Macs")
                        row(.server, desk.sharing.active ? "Sharing on network" : "Share a model")
                    }
                    Section("Library") { row(.models); row(.knowledge, "Search your files"); row(.train, "Teach a model") }
                    Section("Tools") { row(.mcp); row(.access) }
                }.listStyle(.sidebar)
                VStack(alignment: .leading, spacing: 7) {
                    Divider().padding(.bottom, 8)
                    Label(Workspace.machine, systemImage: "cpu").fontWeight(.medium)
                    Text("\(Workspace.memory) GB unified memory").foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Circle().fill(desk.online ? Color.green : desk.idle ? .secondary : .orange).frame(width: 7, height: 7)
                        Text(desk.sharing.active ? "Sharing on network" : desk.online ? desk.status : desk.idle ? (desk.installed ? "MLX ready" : "Setup needed") : "Working…")
                    }.font(.caption).foregroundStyle(.secondary)
                }.padding(18).font(.callout)
            }.navigationSplitViewColumnWidth(min: 186, ideal: 211, max: 265)
        } detail: {
            VStack(spacing: 0) {
                if !desk.idle && !desk.online && !(desk.job == .media && desk.page == .chat) {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(desk.status).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Stop") { desk.stop() }.disabled(desk.stopping)
                    }.padding(12).background(.bar)
                    if let f = desk.fraction { ProgressView(value: f).progressViewStyle(.linear) }
                }
                if !desk.installed && desk.idle {
                    HStack {
                        VStack(alignment: .leading) {
                            Text("Set up Apple MLX").font(.headline)
                            Text("Get the tools you need to run models on this Mac.").font(.callout)
                        }
                        Spacer()
                        if !FileManager.default.isExecutableFile(atPath: Bundle.main.bundlePath + "/Contents/Helpers/uv") { Link("Get uv", destination: URL(string: "https://docs.astral.sh/uv/getting-started/installation/")!) }
                        Button("Set Up") { desk.install() }.buttonStyle(.borderedProminent)
                    }.padding()
                }
                switch desk.page ?? .models {
                case .models: LibraryView()
                case .chat: ChatView()
                case .train: TrainingView()
                case .server: ServerView()
                case .cluster: ClusterView()
                case .mcp: MCPServersView()
                case .access: APIAccessView()
                case .knowledge: KnowledgeView()
                }
            }
            .navigationTitle((desk.page ?? .models).rawValue)
            .toolbar {
                if desk.online {
                    ToolbarItem {
                        Button { desk.page = .server } label: {
                            Label(desk.sharing.active ? "Sharing on network" : "Open Server",
                                  systemImage: desk.sharing.active ? "network" : "server.rack").foregroundStyle(.green)
                        }.help(desk.sharing.active ? "Manage network sharing" : "Open Server")
                    }
                }
                ToolbarItem {
                    Button { desk.adding = true } label: { Label("Add Model", systemImage: "plus") }
                        .disabled(!desk.idle).help("Add model (⌘O)")
                }
            }
        }
        .tint(.brass)
        .frame(minWidth: 900, minHeight: 630)
        .sheet(isPresented: $desk.adding) { AddModel() }
        .sheet(isPresented: $desk.updatesOpen) { UpdatesView() }
        .sheet(item: $desk.proposal) { proposal in
            ToolReview(proposal: proposal).interactiveDismissDisabled()
        }
        .alert("MLX Pro", isPresented: Binding(get: { desk.problem != nil }, set: { if !$0 { desk.problem = nil } })) {
            Button("OK") { desk.problem = nil }
        } message: { Text(desk.problem ?? "") }
    }
    func row(_ item: Page, _ hint: String? = nil) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.rawValue)
                if let hint { Text(hint).font(.caption).foregroundStyle(.secondary) }
            }
        } icon: { Image(systemName: item.symbol) }
        .tag(item).padding(.vertical, 3)
    }
}

struct Panel<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .frame(maxWidth: .infinity, alignment: .leading).padding(18)
            .background(.background.opacity(0.65), in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.primary.opacity(0.09)))
    }
}
struct PageBody<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) { content }
                .frame(maxWidth: 1024, alignment: .leading).padding(28).frame(maxWidth: .infinity)
        }
    }
}
struct Blurb: View {
    let title: String, subtitle: String
    init(_ title: String, _ subtitle: String) { self.title = title; self.subtitle = subtitle }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 26, weight: .semibold))
            Text(subtitle).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
struct ChooseModel: View {
    @EnvironmentObject var d: Workspace
    var adapters = true
    var forServer = false
    var forChat = false
    var body: some View {
        HStack {
            if d.models.isEmpty {
                Button("Add Model…") { d.adding = true }
            } else {
                Picker("Model", selection: forChat ? Binding(get: { d.selected }, set: { d.switchChatModel(to: $0) }) : $d.selected) {
                    ForEach(d.models) { m in
                        let chatOnly = forServer && d.needsMediaChat(m)
                        Text("\(m.title) · \(chatOnly ? "Chat only" : m.precision)").tag(m.id)
                            .disabled(chatOnly)
                    }
                }.frame(maxWidth: 280).disabled(!d.idle || d.chatBusy || (forChat && d.saveFailed))
                if adapters && !d.matchingAdapters.isEmpty {
                    Picker("Add-on", selection: $d.adapter) {
                        Text("Original model").tag("")
                        ForEach(d.matchingAdapters, id: \.path) { url in Text(verbatim: d.studio.versionTitle(url)).tag(url.path) }
                    }.frame(maxWidth: 280).disabled(!d.idle)
                }
            }
            Spacer()
        }
    }
}
