import SwiftUI

struct ChatView: View {
    @EnvironmentObject var d: Workspace
    @Environment(\.openWindow) private var openWindow
    @FocusState var typing: Bool
    @State private var followReply = true
    @State private var dropping = false
    @State private var attachmentMenu = false
    @State private var toolMenu = false
    @State private var showContext = false
    @State private var confirmSetup = false

    var body: some View {
        HStack(spacing: 0) {
            if d.showHistory {
                ChatHistoryPane(filter: $d.historyFilter)
                Divider()
            }
            VStack(spacing: 0) {
                header
                Divider()
                if d.turns.isEmpty { welcome } else { transcript.id(d.draftID) }
                if d.viewOnly {
                    Label(d.missingChatAddOn
                          ? "This add-on is no longer here. You can read this chat or start a new one."
                          : "Read only. Stop any active job and reopen with the original model and add-on installed.", systemImage: "lock")
                        .font(.callout).foregroundStyle(.secondary).padding()
                } else {
                    composer
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if dropping {
                    RoundedRectangle(cornerRadius: 18).strokeBorder(Color.brass, style: StrokeStyle(lineWidth: 2, dash: [6]))
                        .background(.thinMaterial, in: .rect(cornerRadius: 18))
                        .overlay { Label("Drop files to attach", systemImage: "paperclip").font(.title2.bold()) }
                        .padding(10).allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard !d.chatBusy && !d.viewOnly else { return false }
                d.attach(urls)
                return true
            } isTargeted: { dropping = $0 && !d.chatBusy && !d.viewOnly }
        }
        .onAppear { typing = true }
        .onChange(of: d.draftID) { _, _ in typing = true; followReply = true }
        .alert("Set Up Local Media?", isPresented: $confirmSetup) {
            Button("Cancel", role: .cancel) {}
            Button("Download & Set Up") { d.run(.mediaSetup, ["setup-media.sh"], "Installing MLX-VLM…") }
        } message: { Text("Download the separate MLX-VLM engine for supported media models. Messages and attachments stay on this Mac.") }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { d.showHistory.toggle() } label: {
                Label(d.showHistory ? "Hide History" : "Show History", systemImage: "sidebar.left").labelStyle(.iconOnly)
            }.buttonStyle(.plain).help(d.showHistory ? "Hide history" : "Show history")
            if d.viewOnly {
                Text(d.current?.modelName ?? "Saved chat").font(.headline).lineLimit(1)
                Spacer()
            } else {
                ChooseModel(forChat: true)
            }
            if d.online {
                Button { d.stop() } label: {
                    Label(d.job == .cluster ? "Stop Cluster" : "Stop Server", systemImage: "stop.circle").labelStyle(.iconOnly)
                }.buttonStyle(.plain).help(d.sharing.active ? "Stop the model and end network sharing" : "Stop to switch models (⌘.)").disabled(d.chatBusy)
            }
            if d.exportingPDF {
                ProgressView().controlSize(.small).accessibilityLabel("Exporting chat as PDF")
            } else if !d.turns.isEmpty {
                Button { d.exportChatPDF() } label: {
                    Label("Export Chat as PDF…", systemImage: "square.and.arrow.up").labelStyle(.iconOnly)
                }.buttonStyle(.plain).disabled(d.chatBusy).help("Export Chat as PDF (⇧⌘E)")
            }
            Button {
                d.newChat(in: d.historyFilter)
                typing = true
            } label: {
                Label("New Chat", systemImage: "square.and.pencil")
            }.disabled(d.chatBusy).help("New chat (⌘N)").fixedSize()
        }.padding(.horizontal, 16).frame(height: 56)
    }

    private var welcome: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(nsImage: .mlxProMark).resizable().frame(width: 72, height: 72)
            Text(d.model.map { "Chat with " + $0.title } ?? "Choose a model").font(.title2.bold())
            if let project = d.projects.first(where: { $0.id == d.draftProject }) {
                Label(project.name, systemImage: "folder").font(.callout).foregroundStyle(Color.brass)
            }
            Text(d.model == nil ? "Add a model to start your first chat." :
                    d.job == .cluster ? "The Macs in your cluster work together to reply." :
                    d.online ? "This Mac is ready. Ask a question below." : "Send a message to run the model on this Mac.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            if d.model == nil {
                Button("Browse Models") { d.page = .models }.buttonStyle(.borderedProminent)
            } else {
                ViewThatFits {
                    HStack { starters }
                    VStack { starters }
                }.padding(.top, 8)
            }
            Spacer()
        }.padding(.horizontal, 14)
    }

    @ViewBuilder private var starters: some View {
        ForEach(["Write a haiku", "Explain neural networks", "Plan a trip"], id: \.self) { suggestion in
            Button(suggestion) { d.prompt = suggestion; typing = true }.controlSize(.large).fixedSize()
        }
    }

    private var transcript: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment:.leading, spacing:22) {
                    ForEach(d.turns) { turn in
                        let mine = turn.role == "user"
                        HStack(alignment:.top, spacing:14) {
                            Image(systemName: mine ? "person.fill" : "square.stack.3d.up.fill")
                                .foregroundStyle(mine ? Color.secondary : .brass).frame(width:25)
                            if mine {
                                VStack(alignment:.leading, spacing:7) {
                                    Text("You").font(.headline)
                                    if !turn.files.isEmpty { FileChips(files: turn.files) }
                                    Text(verbatim: turn.text).textSelection(.enabled).font(.system(size:15)).lineSpacing(3)
                                }.frame(maxWidth:.infinity, alignment:.leading)
                            } else {
                                VStack(alignment: .leading, spacing: 7) {
                                    let active = d.streaming && turn.id == d.turns.last?.id
                                    let clock = turn.toolActivity?.first?.localClock == true
                                    if let calls = turn.toolActivity, !calls.isEmpty {
                                        ForEach(calls) { call in ChatToolRow(call: call) }
                                    } else if let names = turn.toolUses, !names.isEmpty {
                                        Label(names.joined(separator: "  •  "), systemImage: "wrench.and.screwdriver")
                                            .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                                    } else if let connections = turn.offeredConnections, !connections.isEmpty {
                                        let waiting = active && turn.text.isEmpty
                                        Label((waiting ? "Available" : "No tools used") + " · " + connections.joined(separator: ", "),
                                              systemImage: waiting ? "wrench.and.screwdriver" : "minus.circle")
                                            .font(.callout).foregroundStyle(.secondary)
                                    }
                                    let failed = !active && turn.repeating
                                    if active && turn.firstAttempt != nil {
                                        Label("The answer repeated. Trying once more…", systemImage: "arrow.clockwise")
                                            .font(.callout).foregroundStyle(.secondary)
                                    }
                                    if active && turn.documentReply != nil && turn.documentReply?.method == nil {
                                        Label("Looking through your files…", systemImage: "doc.text.magnifyingglass")
                                            .font(.callout).foregroundStyle(.secondary)
                                    } else if failed {
                                        RepeatingReply(text: turn.text)
                                    } else if let document = turn.documentReply, document.isExcerpt {
                                        FileExcerptReply(text: turn.text, warning: document.warning, original: document.original)
                                    } else {
                                        ReplyView(name: clock ? "MLX Pro" : turn.replyModel ?? d.current?.modelName ?? d.model?.title ?? "Assistant", source: turn.text,
                                                  isStreaming: active, hitReplyLimit: turn.hitReplyLimit)
                                    }
                                    if !active, let original = turn.firstAttempt {
                                        DisclosureGroup("Tried again · Show first reply") {
                                            Text(verbatim: original).textSelection(.enabled)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }.font(.callout).foregroundStyle(.secondary)
                                    }
                                    if !active, let document = turn.documentReply {
                                        DocumentSourcesView(files: document.files(in: d.turns), document: document, answer: turn.text)
                                    }
                                    if !active && !clock && !failed && turn.documentReply?.isExcerpt != true && !turn.text.isEmpty && !turn.hitReplyLimit {
                                        Button { d.teach(turn) } label: {
                                            Label("Use as Training Example…", systemImage: "graduationcap")
                                        }.buttonStyle(.link).font(.callout)
                                            .disabled(d.chatBusy || d.trainingLocked)
                                            .help("Review just this question and reply before saving them.")
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    Color.clear.frame(height:2).id("bottom")
                }.padding(24).frame(maxWidth:880)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
                    if followReply { reader.scrollTo("bottom", anchor: .bottom) }
                }
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .onScrollPhaseChange { _, phase, context in
                if phase == .interacting || phase == .decelerating || phase == .idle {
                    let g = context.geometry
                    followReply = g.contentSize.height - g.visibleRect.maxY < 55
                }
            }
            .onChange(of: d.turns.last?.id) { _, _ in
                followReply = true
                reader.scrollTo("bottom", anchor: .bottom)
            }
        }
    }

    private var composer: some View {
        VStack(spacing: 9) {
            if d.studio.drafting {
                HStack {
                    Text("Your model is making training examples.")
                    Button("Show Progress") { d.page = .train }.buttonStyle(.link)
                }
            }
            if d.installed && !d.chatInstalled {
                HStack {
                    Label("Download local chat support. Your files stay on this Mac.", systemImage: "bubble.left")
                    Spacer()
                    Button("Set Up Chat") { d.install() }.disabled(!d.idle)
                }.font(.callout)
            } else if d.needsMediaSetup && d.installed {
                HStack {
                    Label("Set up this model to chat with media.", systemImage: "photo")
                    Spacer()
                    Button("Set Up Media…") { confirmSetup = true }.disabled(!d.idle)
                }.font(.callout)
            }
            if d.saveFailed {
                HStack {
                    Label("Changes haven’t been saved.", systemImage: "exclamationmark.triangle")
                    Button("Retry") { d.saveConversation() }
                }
            }
            if !d.chatBusy { ChatRecovery() }
            VStack(alignment: .leading, spacing: 6) {
                if let declined = d.declinedTool {
                    HStack {
                        Label("Declined · \(declined)", systemImage: "hand.raised").lineLimit(2)
                        Spacer()
                        Button("Dismiss") { d.declinedTool = nil }.buttonStyle(.link)
                    }.font(.callout).foregroundStyle(.secondary)
                }
                if !d.chosenConnections.isEmpty {
                    HStack {
                        Label("This reply · \(selectedConnectionNames)", systemImage: "wrench.and.screwdriver")
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(Color.brass)
                        Spacer()
                        Button("Clear") { d.chosenConnections.removeAll() }.buttonStyle(.link).disabled(d.chatBusy)
                    }.font(.callout)
                }
                if !d.collections.isEmpty && !d.hasMedia && d.filesToSend.isEmpty {
                    Picker("Knowledge", selection: Binding(get: { d.selectedCollection?.id ?? "" },
                                                          set: { d.collectionChoice = $0 })) {
                        Text("Off").tag("")
                        ForEach(d.collections) { collection in Text(verbatim: collection.name).tag(collection.id) }
                    }.frame(maxWidth: 340).disabled(d.chatBusy)
                    if d.selectedCollection != nil {
                        Text("Answers use this collection. Source text is saved with this chat.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if d.canChooseFiles && d.selectedCollection == nil {
                    Toggle("Use files from this chat", isOn: $d.useSavedFiles)
                        .toggleStyle(.checkbox).font(.callout).disabled(d.chatBusy)
                        .help("Turn off to start a new topic without the files or their answers.")
                }
                if !d.filesToSend.isEmpty {
                    FileChips(files: d.filesToSend, remove: { file in d.filesToSend.removeAll { $0.id == file.id } },
                              review: { try d.reviewPDF($0, text: $1) })
                        .disabled(d.pendingChat)
                    if d.needsPDFReview {
                        Label("Choose Check Text before you send. Some words may be wrong.", systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.orange)
                    }
                }
                if d.importing {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(d.importProgress).lineLimit(1).truncationMode(.middle).font(.caption)
                        Button("Stop") { d.fileImportTask?.cancel() }
                    }
                }
                HStack(alignment: .bottom, spacing: 12) {
                    Button { attachmentMenu.toggle() } label: {
                        Label("Attach files", systemImage: "paperclip").labelStyle(.iconOnly).font(.title3)
                    }.buttonStyle(.plain).padding(.bottom, 5).disabled(d.chatBusy)
                        .help("Attach files (⇧⌘A)").popover(isPresented: $attachmentMenu) { attachments }
                    Button { toolMenu.toggle() } label: {
                        Label("Choose MCP connections", systemImage: "wrench.and.screwdriver").labelStyle(.iconOnly).font(.title3)
                    }.buttonStyle(.plain).padding(.bottom, 5).disabled(d.chatBusy)
                        .help("Choose MCP connections for this reply")
                        .popover(isPresented: $toolMenu) { ChatConnectionPicker(isPresented: $toolMenu) }
                    TextField("Ask a question or write a message", text: $d.prompt, axis: .vertical)
                        .lineLimit(1...7).focused($typing).textFieldStyle(.plain)
                        .font(.system(size: 15)).padding(.vertical, 6)
                        .disabled(d.pendingChat)
                        .onSubmit { d.send() }
                    if d.streaming {
                        Button { d.cancelReply() } label: { Image(systemName: "stop.circle.fill").font(.title) }
                            .buttonStyle(.plain).keyboardShortcut(.cancelAction).help("Stop generating")
                    } else {
                        Button { d.send() } label: { Image(systemName: "arrow.up.circle.fill").font(.title) }
                            .buttonStyle(.plain).foregroundStyle(Color.brass).keyboardShortcut(.return, modifiers: .command)
                            .disabled(!d.canSend).help("Send (⌘Return)")
                    }
                }
            }.padding(12).background(.background, in: .rect(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(typing ? Color.brass.opacity(0.7) : Color.secondary.opacity(0.3)))
            HStack {
                if d.job == .media {
                    Text("Reading on this Mac…")
                } else if d.job == .cluster {
                    Label("Your cluster reads this chat", systemImage: "network")
                } else if d.rate > 0 && d.tokens > 0 && (d.online || d.usesMedia) {
                    Text("\(d.tokens) tokens  ·  \(d.rate, specifier:"%.1f") tok/s  ·  \(d.peak, specifier:"%.2f") GB peak")
                } else {
                    Text(d.archive == nil ? "History unavailable" : "Chats saved on this Mac")
                }
                Spacer(minLength: 0)
                if d.model != nil {
                    Button { showContext.toggle() } label: {
                        Text("Context \(d.chatWindow.formatted())").monospacedDigit()
                    }.buttonStyle(.link).fixedSize()
                        .help("See how much of this chat the model can read")
                        .popover(isPresented: $showContext) { ChatContextDetails() }
                }
                Picker("Reply limit", selection: $d.limit) {
                    ForEach([128,256,512,1024,2048,4096], id: \.self) { Text("\($0) tokens").tag($0) }
                }.fixedSize().controlSize(.small)
            }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }.frame(maxWidth: 880).padding(18)
    }

    private var selectedConnectionNames: String {
        d.toolPolicy.servers.filter { d.chosenConnections.contains($0.id) }.map(\.name).joined(separator: ", ")
    }

    private var attachments: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Attach to Chat").font(.headline)
            ForEach(FileKind.allCases, id: \.self) { kind in
                let reason = d.restriction(kind)
                Button {
                    attachmentMenu = false
                    d.pickFiles(kind)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: kind.symbol).frame(width: 22).font(.title3)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(kind.title).fontWeight(.medium)
                            Text(reason ?? hint(kind)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Image(systemName: reason == nil ? "chevron.right" : "lock").font(.caption)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(reason != nil)
            }
            Divider()
            Button("Files & Model Support") {
                attachmentMenu = false
                d.helpTopic = .files
                openWindow(id: "guide")
            }.buttonStyle(.link)
        }.padding(18).frame(width: 315)
    }

    func hint(_ kind: FileKind) -> String {
        switch kind {
        case .document: "PDF and scans, DOCX, RTF, text and code"
        case .image: "JPEG, PNG, HEIC, WebP or TIFF"
        case .audio: "One clip per chat · Up to 30 seconds"
        case .video: "MP4, MOV or M4V · Four stills without audio"
        }
    }
}

private struct ChatToolRow: View {
    let call: ChatToolUse

    private var status: (text: String, symbol: String, color: Color) {
        switch call.state {
        case .review: ("Awaiting approval", "hand.raised", .brass)
        case .approved: ("Approved", "checkmark.shield", .brass)
        case .running: ("Running", "arrow.triangle.2.circlepath", .brass)
        case .completed: ("Completed", "checkmark.circle.fill", .green)
        case .failed: ("Failed", "exclamationmark.circle.fill", .red)
        case .interrupted: ("Interrupted", "questionmark.circle", .secondary)
        case .declined: ("Declined", "hand.raised", .secondary)
        }
    }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: call.localClock ? "clock" : "wrench.and.screwdriver")
                .foregroundStyle(Color.brass)
            Text(verbatim: call.name).fontWeight(.medium).lineLimit(2).textSelection(.enabled)
            Spacer(minLength: 6)
            if call.state == .running {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: status.symbol).foregroundStyle(status.color)
            }
            Text(status.text).fixedSize()
            if let ms = call.milliseconds {
                Text(ms < 1000 ? "\(ms) ms" : String(format: "%.1f s", Double(ms) / 1000))
                    .monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .font(.callout).padding(.horizontal, 11).padding(.vertical, 8)
        .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 9))
        .accessibilityElement(children: .combine)
    }
}

struct ChatConnectionPicker: View {
    @EnvironmentObject var d: Workspace
    @Binding var isPresented: Bool
    @State private var search = ""

    var body: some View {
        let connections = d.chatConnections
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = connections.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Connections for this reply").font(.headline)
                Spacer()
                Button("Done") { isPresented = false }.buttonStyle(.link)
            }
            if d.usesMedia || (d.online && !d.supportsTools) {
                Text("This model session can’t call tools. Run a tool in MCP Servers and attach its result here.")
            } else if connections.isEmpty {
                Text(d.toolRestartNeeded ? "Restart the server to load your connections." : "Connect a service and approve its tools in MCP Servers.")
            } else {
                Text("Only approved tools are available. Review each call before it runs, up to three per reply.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if connections.count > 5 {
                    TextField("Search connections", text: $search).textFieldStyle(.roundedBorder)
                }
                if matches.isEmpty {
                    Text("No matching connections.").foregroundStyle(.secondary)
                } else if matches.count > 5 {
                    ScrollView { rows(matches) }.frame(height: 240)
                } else {
                    rows(matches)
                }
            }
            Divider()
            HStack {
                Button("Manage MCP Servers") { isPresented = false; d.page = .mcp }.buttonStyle(.link)
                Spacer()
                if !d.chosenConnections.isEmpty {
                    Button("Clear All") { d.chosenConnections.removeAll() }.buttonStyle(.link)
                }
            }
        }.padding(18).frame(width: 350).fixedSize(horizontal: false, vertical: true)
    }

    private func rows(_ connections: [MCPServer]) -> some View {
        VStack(spacing: 12) {
            ForEach(connections) { server in
                let count = server.approved.count
                Toggle(isOn: Binding(get: { d.chosenConnections.contains(server.id) }, set: { on in
                    if on { d.chosenConnections.insert(server.id) }
                    else { d.chosenConnections.remove(server.id) }
                })) {
                    HStack(spacing: 10) {
                        Image(systemName: server.displayService.symbol)
                            .foregroundStyle(Color.brass).frame(width: 30, height: 30)
                            .background(Color.brass.opacity(0.10), in: .rect(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: server.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                            Text(count == 1 ? "1 approved tool" : "\(count) approved tools")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                    }
                }.toggleStyle(.switch).help(server.name)
            }
        }
    }
}

struct FileChips: View {
    let files: [ChatAttachment]
    var remove: ((ChatAttachment) -> Void)? = nil
    var review: ((UUID, String) throws -> Void)? = nil
    @State private var preview: ChatAttachment?
    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 7) {
                ForEach(files) { file in
                    HStack(spacing: 8) {
                        if (file.kind == .image || file.kind == .video), let data = file.data.first, let image = NSImage(data: data) {
                            Image(nsImage: image).resizable().scaledToFill().frame(width: 32, height: 32).clipped().clipShape(.rect(cornerRadius: 5))
                        } else {
                            Image(systemName: file.kind.symbol).foregroundStyle(Color.brass).font(.title3)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                            Text(file.detail).font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: 180, alignment: .leading)
                        if let report = file.pdf {
                            Button { preview = file } label: {
                                Label(report.needsReview && review != nil ? "Check Text" : "View",
                                      systemImage: report.empty.isEmpty && report.unchecked.isEmpty && !report.needsReview
                                      ? "doc.text.magnifyingglass" : "exclamationmark.triangle")
                            }.buttonStyle(.link).help("Check the text and tables from this PDF")
                        }
                        if let remove {
                            Button { remove(file) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                                .buttonStyle(.plain).accessibilityLabel("Remove \(file.name)")
                        }
                    }.padding(8).background(.primary.opacity(0.05), in: .rect(cornerRadius: 9)).help(file.name)
                }
            }
        }.scrollIndicators(.automatic)
        .sheet(item: $preview) { file in
            if let review, let report = file.pdf {
                PDFReview(name: file.name, text: file.text, report: report) { try review(file.id, $0) }
            } else {
                DocumentPreview(name: file.name, text: file.text, pdf: file.pdf)
            }
        }
    }
}
