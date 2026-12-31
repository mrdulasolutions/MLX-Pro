import SwiftUI

struct ChatHistoryPane: View {
    @EnvironmentObject private var d: Workspace
    @State private var query = ""
    @Binding var filter: UUID?
    @State private var name = ""
    @State private var editedProject: ChatProject?
    @State private var editedChat: ChatSummary?
    @State private var deletedChat: ChatSummary?
    @State private var deletedProject: ChatProject?
    @State private var moveToNew: ChatSummary?

    var matches: [ChatSummary] {
        d.history.filter {
            (filter == nil || $0.project == filter)
                && (query.isEmpty || ($0.title + " " + $0.modelName).localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("History").font(.headline)
                Spacer()
                Button { d.projectCreator = true } label: {
                    Label("New Project", systemImage: "folder.badge.plus").labelStyle(.iconOnly)
                }.help("New project (⇧⌘N)").disabled(d.chatBusy || d.archive == nil)
            }.buttonStyle(.borderless)
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                TextField("Search chats", text: $query).textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }.foregroundStyle(.secondary).padding(7).background(.quaternary.opacity(0.65), in: .rect(cornerRadius: 8))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    projectRow(nil)
                    ForEach(d.projects) { p in projectRow(p) }
                    Divider().padding(.vertical, 8)
                    Text(query.isEmpty ? "Recent" : "Results").font(.caption.bold()).foregroundStyle(.secondary).padding(.leading, 6)
                    if matches.isEmpty {
                        Text(query.isEmpty ? "New chats appear here after your first reply." : "No matching chats.")
                            .font(.callout).foregroundStyle(.secondary).padding(7).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(matches) { chat in
                        HStack(spacing: 2) {
                            Button { d.openChat(chat) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(chat.title).lineLimit(1).fontWeight(d.activeChat == chat.id ? .semibold : .regular)
                                    HStack(spacing: 4) {
                                        Text(chat.modelName).lineLimit(1)
                                        Spacer(minLength: 0)
                                        Text(chat.updated, format: .dateTime.month(.abbreviated).day()).fixedSize()
                                    }.font(.caption).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(chat.title)
                            Menu { chatMenu(chat) } label: { Image(systemName: "ellipsis") }
                                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Chat actions")
                        }
                        .padding(8)
                        .background(d.activeChat == chat.id ? Color.brass.opacity(0.14) : .clear, in: .rect(cornerRadius: 8))
                        .contextMenu { chatMenu(chat) }
                        .disabled(d.chatBusy)
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.top, 18)
        .frame(width: 217).background(.primary.opacity(0.018))
        .alert(editedProject == nil ? "New Project" : "Rename Project", isPresented: $d.projectCreator) {
            TextField("Project name", text: $name)
            Button("Cancel", role: .cancel) { resetEditor() }
            Button(editedProject == nil ? "Create" : "Save") {
                let before = Set(d.projects.map(\.id))
                d.addProject(name, editing: editedProject)
                if let created = d.projects.first(where: { !before.contains($0.id) }) {
                    filter = created.id
                    query = ""
                    if let chat = moveToNew { move(chat, to: created.id) }
                }
                resetEditor()
            }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("Rename Chat", isPresented: Binding(get: { editedChat != nil }, set: { if !$0 { editedChat = nil } }), presenting: editedChat) { chat in
            TextField("Chat title", text: $name)
            Button("Cancel", role: .cancel) { resetEditor() }
            Button("Save") {
                let title = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
                d.updateHistory { try $0.rename(chat.id, title: title) }
                resetEditor()
            }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("Delete Chat?", isPresented: Binding(get: { deletedChat != nil }, set: { if !$0 { deletedChat = nil } }), presenting: deletedChat) { chat in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { d.removeChat(chat) }
        } message: { chat in Text("“\(chat.title)” and its saved attachments will be removed from this Mac. This can’t be undone.") }
        .alert("Remove Project?", isPresented: Binding(get: { deletedProject != nil }, set: { if !$0 { deletedProject = nil } }), presenting: deletedProject) { p in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { d.removeProject(p); if filter == p.id { filter = nil } }
        } message: { p in Text("The conversations in “\(p.name)” will stay in All Chats.") }
        .onChange(of: d.activeChat) { _, id in
            if id != nil { query = ""; if filter != nil { filter = d.current?.project } }
        }
    }

    func resetEditor() { editedProject = nil; editedChat = nil; moveToNew = nil; name = "" }

    func move(_ chat: ChatSummary, to id: UUID?) {
        if d.updateHistory({ try $0.move(chat.id, to: id) }), chat.id == d.activeChat {
            d.draftProject = id
            filter = id
        }
    }

    func projectRow(_ p: ChatProject?) -> some View {
        HStack {
            Button {
                filter = p?.id
                if d.turns.isEmpty { d.draftProject = filter }
            } label: {
                HStack {
                    Image(systemName: p == nil ? "bubble.left.and.bubble.right" : "folder").frame(width: 17)
                    Text(p?.name ?? "All Chats").lineLimit(1)
                    Spacer(minLength: 0)
                    Text("\(p == nil ? d.history.count : d.history.filter { $0.project == p?.id }.count)").font(.caption).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if let p {
                Menu { projectMenu(p) } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Project actions")
            }
        }.padding(7).foregroundStyle(filter == p?.id ? Color.brass : .primary)
            .background(filter == p?.id ? Color.brass.opacity(0.085) : .clear, in: .rect(cornerRadius: 7))
            .contextMenu { if let p { projectMenu(p) } }
    }

    @ViewBuilder func projectMenu(_ p: ChatProject) -> some View {
        Button("New Chat in Project") { filter = p.id; d.newChat(in: p.id) }.disabled(d.chatBusy)
        Button("Rename…") { name = p.name; editedProject = p; d.projectCreator = true }
        Divider()
        Button("Remove Project…", role: .destructive) { deletedProject = p }.disabled(d.chatBusy)
    }

    @ViewBuilder func chatMenu(_ chat: ChatSummary) -> some View {
        Button("Export Chat as PDF…") { d.exportChatPDF(chat) }.disabled(d.chatBusy || d.exportingPDF)
        Button("Rename…") { name = chat.title; editedChat = chat }
        Menu("Move to Project") {
            Button("No Project") { move(chat, to: nil) }.disabled(chat.project == nil)
            ForEach(d.projects) { p in Button(p.name) { move(chat, to: p.id) }.disabled(chat.project == p.id) }
            Divider()
            Button("New Project…") { moveToNew = chat; d.projectCreator = true }
        }
        Divider()
        Button("Delete Chat…", role: .destructive) { deletedChat = chat }
    }
}
