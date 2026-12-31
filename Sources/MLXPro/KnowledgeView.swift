import SwiftUI
import UniformTypeIdentifiers

struct KnowledgeView: View {
    @EnvironmentObject private var d: Workspace
    @State private var selected = ""
    @State private var name = ""
    @State private var query = ""
    @State private var results: [KnowledgeHit]?
    @State private var preview: ChatAttachment?
    @State private var batch: ImportBatch?
    @State private var removal: Removal?
    @State private var status = ""

    private struct Removal: Identifiable {
        let group: KnowledgeCollection
        var file: KnowledgeCollection.File?
        var id: String { file?.id ?? group.id }
    }
    private struct ImportBatch: Identifiable {
        let group: KnowledgeCollection
        var files: [ChatAttachment]
        var id: String { group.id }
    }

    private var group: KnowledgeCollection? {
        d.collections.first { $0.id == selected } ?? d.collections.first
    }

    var body: some View {
        PageBody {
            Blurb("Knowledge", "Save files once. Search them here or ask questions in Chat. Your Mac keeps the text.")
            if d.knowledgeBusy {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(status.isEmpty ? "Opening search…" : status).foregroundStyle(.secondary)
                }
            }
            if !d.installed {
                Panel {
                    Text("Set up MLX in Models first.")
                    Button("Open Models") { d.page = .models }
                }
            } else if !d.knowledge.ready {
                Panel {
                    Label("Set up local search", systemImage: "magnifyingglass").font(.headline)
                    Text("Download two search models and their software (about 170 MB). Search works offline after setup. It works best in English.")
                    Button("Set Up Search") {
                        work("Setting up search…") { _ = try await d.knowledge.run(.init(op: "setup")) }
                    }.buttonStyle(.borderedProminent).disabled(d.knowledgeBusy)
                }
            } else {
                VStack(alignment: .leading, spacing: 20) {
                    Panel {
                        Text("Create a collection").font(.headline)
                        HStack {
                            TextField("Collection name", text: $name).textFieldStyle(.roundedBorder)
                            Button("Create") {
                                let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                                work("Creating collection…") {
                                    try await change(.init(op: "create", name: title))
                                    selected = d.collections.first { $0.name == title }?.id ?? ""
                                    name = ""
                                }
                            }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        Label("Only you can search a new collection. To share it, open API Access.", systemImage: "lock")
                            .foregroundStyle(.secondary)
                    }
                    if let group {
                        files(group)
                        search(group)
                    }
                }.disabled(d.knowledgeBusy)
            }
        }
        .onChange(of: group?.id) { _, _ in query = ""; results = nil }
        .sheet(item: $preview) { DocumentPreview(name: $0.name, text: $0.text, pdf: $0.pdf) }
        .sheet(item: $batch) { item in
            CheckImport(group: item.group, files: item.files) { files in
                batch = nil
                work("Saving and indexing files…") {
                    let reply = try await d.knowledge.add(files, to: item.id)
                    d.collections = reply.collections ?? d.collections
                    results = nil
                }
            }
        }
        .alert(item: $removal) { choice in
            Alert(title: Text(choice.file == nil ? "Delete “\(choice.group.name)” and all its files?" : "Remove “\(choice.file?.name ?? "")”?"),
                  message: Text("This removes the saved text from search. Original files, saved chat answers, sources and training copies stay."),
                  primaryButton: .destructive(Text(choice.file == nil ? "Delete" : "Remove")) { remove(choice) },
                  secondaryButton: .cancel())
        }
    }

    private func files(_ group: KnowledgeCollection) -> some View {
        let project = d.projects.first { $0.id == group.project }
        let readers = d.toolPolicy.users.filter { $0.knowledge?.contains(group.id) == true }.count
        let draft = !d.prompt.isEmpty || !d.filesToSend.isEmpty || d.saveFailed
        return Panel {
            HStack {
                Picker("Collection", selection: Binding(get: { group.id }, set: { selected = $0 })) {
                    ForEach(d.collections) { Text(verbatim: $0.name).tag($0.id) }
                }.frame(maxWidth: 340)
                Spacer()
                Button { pick(group) } label: { Label("Add Files…", systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
                Menu {
                    Button("Delete Collection…", role: .destructive) { removal = Removal(group: group) }
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                    .accessibilityLabel("Collection options")
            }
            if readers > 0 {
                Label("Shared with \(readers) API \(readers == 1 ? "user" : "users"). They can read new files too.", systemImage: "person.2")
                    .foregroundStyle(.secondary)
            }
            if group.files.isEmpty {
                Text("Add a PDF or text file to start. You can check the text before you save it.").foregroundStyle(.secondary)
            }
            ForEach(group.files) { file in
                Divider()
                HStack {
                    Image(systemName: "doc.text").foregroundStyle(.tint)
                    Text(verbatim: file.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text("\(file.passages) \(file.passages == 1 ? "passage" : "passages")").foregroundStyle(.secondary)
                    Button("View") {
                        work("Opening file…") {
                            preview = try await d.knowledge.run(.init(op: "read", collection: group.id, file: file.id)).attachment
                        }
                    }
                    Button("Remove…", role: .destructive) { removal = Removal(group: group, file: file) }
                }
            }
            Divider()
            HStack {
                Menu("Project · \(project?.name ?? "None")") {
                    Button("None") { link(group, nil) }
                    ForEach(d.projects) { p in
                        Button(p.name) { link(group, p.id) }
                            .disabled(d.collections.contains { $0.project == p.id && $0.id != group.id })
                    }
                }.fixedSize()
                Spacer()
                Button("New Chat") {
                    d.newChat(in: project?.id)
                    d.collectionChoice = group.id
                    d.page = .chat
                }.disabled(d.chatBusy || draft || group.files.isEmpty)
            }
            Text(draft ? "Finish your open chat draft before starting a new chat." :
                "Pick a project to use these files in its chats by default. You can switch Knowledge off in Chat.")
                .foregroundStyle(.secondary)
        }
    }

    private func search(_ group: KnowledgeCollection) -> some View {
        Panel {
            Text("Find a passage").font(.headline)
            HStack {
                TextField("Ask a question or enter a few words", text: $query)
                    .textFieldStyle(.roundedBorder).onSubmit { find(group) }
                    .onChange(of: query) { _, _ in results = nil }
                Button("Search") { find(group) }
                    .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || group.files.isEmpty)
            }
            if let results {
                if results.isEmpty { Text("No matches. Try a different question.") }
                ForEach(Array(results.enumerated()), id: \.offset) { _, hit in
                    Divider()
                    Label(hit.label, systemImage: "text.quote").foregroundStyle(.secondary)
                    Text(verbatim: hit.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func find(_ group: KnowledgeCollection) {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !group.files.isEmpty else { return }
        results = nil
        work("Searching…") {
            results = try await d.knowledge.run(.init(op: "search", collection: group.id, query: query)).hits
        }
    }

    private func change(_ request: KnowledgeWorker.Request) async throws {
        let reply = try await d.knowledge.run(request)
        d.collections = reply.collections ?? d.collections
        results = nil
    }

    private func link(_ group: KnowledgeCollection, _ project: UUID?) {
        work("Saving project…") { try await change(.init(op: "link", collection: group.id, project: project)) }
    }

    private func remove(_ choice: Removal) {
        let id = choice.group.id
        work("Removing saved text…") {
            if let file = choice.file {
                try await change(.init(op: "remove", collection: id, file: file.id))
            } else {
                try await change(.init(op: "delete", collection: id))
                if d.collectionChoice == id { d.collectionChoice = nil }
                if d.toolPolicy.users.contains(where: { $0.knowledge?.contains(id) == true }) {
                    try d.commitTools { policy in
                        for i in policy.users.indices { policy.users[i].knowledge?.remove(id) }
                    }
                }
            }
        }
    }

    private func pick(_ group: KnowledgeCollection) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = FileKind.document.types
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        guard urls.count <= 12 else { d.problem = "Add up to 12 files at a time."; return }
        work("Reading files…") {
            var files = [ChatAttachment]()
            for url in urls {
                guard try FileKind.identify(url) == .document else { throw ChatFailure("Choose a text document.") }
                status = "Reading \(url.lastPathComponent)…"
                files.append(try await ChatAttachment.prepare(url, runtime: Workspace.runtime,
                                                              python: Workspace.python, textByteLimit: 240_000))
            }
            batch = ImportBatch(group: group, files: files)
        }
    }

    private func work(_ message: String, action: @escaping @MainActor () async throws -> Void) {
        guard !d.knowledgeBusy else { return }
        d.knowledgeBusy = true
        status = message
        Task {
            defer { d.knowledgeBusy = false; status = "" }
            do { try await action() }
            catch { d.problem = error.localizedDescription }
        }
    }
}

private struct CheckImport: View {
    let group: KnowledgeCollection
    @State var files: [ChatAttachment]
    let save: ([ChatAttachment]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var preview: ChatAttachment?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add to \(group.name)").font(.title2.bold())
            Text("Check names, numbers and tables. You can fix the text of a scan before saving.")
            ScrollView {
                VStack(spacing: 14) {
                    ForEach(files) { file in
                        HStack {
                            Text(verbatim: file.name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button(file.pdf?.needsReview == true ? "Check Text" : "View") { preview = file }
                            Button("Remove") { files.removeAll { $0.id == file.id } }
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Files") { save(files) }.buttonStyle(.borderedProminent)
                    .disabled(files.isEmpty || files.contains { $0.pdf?.needsReview == true })
            }
        }.padding(24).frame(width: 560, height: 360)
        .sheet(item: $preview) { file in
            if let report = file.pdf {
                PDFReview(name: file.name, text: file.text, report: report) { text in
                    guard let i = files.firstIndex(where: { $0.id == file.id }) else { return }
                    files[i].pdf = try report.checked(text, limit: 240_000)
                    files[i].text = text
                }
            } else {
                DocumentPreview(name: file.name, text: file.text, pdf: file.pdf)
            }
        }
    }
}
