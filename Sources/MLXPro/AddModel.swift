import SwiftUI

struct FitBadge: View {
    let fit: ModelFit
    private var color: Color {
        switch fit.grade {
        case .fits: .green
        case .unknown: .secondary
        case .tight: .orange
        default: .red
        }
    }
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: fit.grade.icon).foregroundStyle(color)
            Text(fit.grade.rawValue)
        }.font(.caption.weight(.semibold)).fixedSize().accessibilityElement(children: .combine)
            .help(fit.reason + " Estimated memory " + ModelCatalog.memory(fit.ram) + ".")
    }
}

enum CatalogUse: String, CaseIterable {
    case all = "All uses", text = "Chat", code = "Coding", image = "Images", audio = "Audio"
    func includes(_ m: ModelManifest) -> Bool {
        switch self {
        case .all: true
        case .text: !m.media && !m.isCode
        case .code: m.isCode
        case .image: m.vision
        case .audio: m.audio
        }
    }
}

struct CatalogFilter: Equatable {
    var query = ""
    var use = CatalogUse.all
    var fitsOnly = false

    func apply(_ options: [ModelOption]) -> [ModelOption] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        return options.filter { item in
            let m = item.manifest
            let searchable = [m.title, m.repo, m.purpose, m.inputs, m.family, m.precision].joined(separator: " ")
            return (!fitsOnly || item.fit.grade == .fits) && use.includes(m) &&
                terms.allSatisfy { searchable.localizedCaseInsensitiveContains(String($0)) }
        }
    }
}

struct AddModel: View {
    enum Source: String, CaseIterable {
        case recommended = "Recommended", live = "New & Trending", catalog = "Explore All", hub = "Repository", folder = "Local Folder"
    }

    @EnvironmentObject private var d: Workspace
    @Environment(\.scenePhase) private var phase
    @State var source: Source = .recommended
    @State private var newest = false
    @State private var mac: MacCapacity?
    @State private var catalog: [ModelOption] = []
    @State private var selected: String?
    @State private var filter = CatalogFilter()
    @State private var repository = ""
    @State private var repositoryResult: ModelManifest?
    @State private var folder: Model?
    @State private var errorText = ""
    @State private var lookup: Task<Void, Never>?
    @State private var confirmation: ModelOption?
    @State private var showEstimate = false

    private var store: CatalogStore { d.discovery }
    private var showingSearch: Bool {
        source == .catalog && !store.searchTerm.isEmpty && filter.query.trimmingCharacters(in: .whitespacesAndNewlines) == store.searchTerm
    }
    private var results: [ModelOption] {
        let group: [ModelOption]
        switch source {
        case .recommended: group = catalog.filter { $0.fit.grade == .fits }
        case .live:
            let entries = newest ? store.snapshot.newest : store.snapshot.trending
            guard let mac else { return [] }
            group = entries.map { ModelOption($0, mac: mac, models: d.models) }
        case .catalog where showingSearch:
            guard let mac else { return [] }
            group = store.searchResults.map { ModelOption($0, mac: mac, models: d.models) }
            var applied = filter
            applied.query = ""
            return applied.apply(group)
        default: group = catalog
        }
        return filter.apply(group)
    }
    private var picked: ModelOption? {
        guard let mac else { return nil }
        switch source {
        case .recommended, .live, .catalog: return results.first { $0.id == selected } ?? results.first
        case .hub: return repositoryResult.map { ModelOption($0, mac: mac, models: d.models) }
        case .folder: return folder.map { ModelOption($0.manifest, mac: mac, models: d.models, folder: $0) }
        }
    }

    private func refresh() {
        let current = MacCapacity.read(d)
        mac = current
        let ranked = store.ranked(mac: current, models: d.models)
        let ids = Set(ranked.map(\.id))
        catalog = ranked + store.all.filter { !ids.contains($0.repo) }.map { ModelOption($0, mac: current, models: d.models) }
    }

    private func chooseFirst() {
        let items = results
        selected = (items.first { !$0.installed && $0.fit.grade == .fits } ??
                    items.first { $0.fit.grade == .fits } ?? items.first)?.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Add a model").font(.title.bold()).foregroundStyle(Color.primary)
                Spacer()
                if let mac {
                    Label(mac.chip, systemImage: "desktopcomputer")
                    Text("·  \(mac.physical / MacCapacity.gib) GB unified memory")
                    if let free = mac.free { Text("·  \(ModelCatalog.size(free)) disk free") }
                }
            }.font(.callout).foregroundStyle(.secondary)
                .padding(.horizontal, 22).padding(.top, 18)
            HStack {
                Picker("Source", selection: $source) {
                    ForEach(Source.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().accessibilityLabel("Model source")
                Spacer()
                if source == .catalog || source == .recommended {
                    let count = catalog.filter { $0.fit.grade == .fits }.count
                    Label("\(count) of \(catalog.count) fit this Mac", systemImage: "checkmark.circle")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 22).padding(.vertical, 14)
            Divider()
            HStack(spacing: 0) {
                Group {
                    switch source {
                    case .recommended, .catalog, .live: browse
                    case .hub: custom
                    case .folder: local
                    }
                }.frame(width: 430).frame(maxHeight: .infinity, alignment: .topLeading)
                Divider()
                if let item = picked, let mac {
                    ModelDetails(item: item, mac: mac).id(item.id)
                } else {
                    ContentUnavailableView(source == .catalog || source == .recommended ? "No matches" : "Model details",
                                           systemImage: "cpu",
                                           description: Text(source == .catalog || source == .recommended ? "Try another search or filter in Explore All." :
                                           "Check a model to see memory, storage and engine support."))
                }
            }.frame(maxHeight: .infinity)
            Divider()
            HStack(spacing: 12) {
                Button { showEstimate.toggle() } label: {
                    Label("How fit is estimated", systemImage: "questionmark.circle")
                }.buttonStyle(.link)
                    .popover(isPresented: $showEstimate) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Single-Mac chat").font(.headline)
                            Text("The estimate includes all model weights, the attention cache for up to 4,096 tokens and working memory. Media models get extra room for their encoders.")
                            Text("The memory budget uses Metal’s recommendation and leaves space for macOS. Tight fit means over 85% of that budget. Active apps, long chats, training and large attachments can require more memory.")
                            Text("Downloads leave 2 GB of disk space free. Engine setup uses additional space. Model family support alone can’t guarantee a working conversion.")
                        }.fixedSize(horizontal: false, vertical: true).frame(width: 335).padding(18)
                    }
                Spacer()
                Button("Cancel", role: .cancel) { d.adding = false }.keyboardShortcut(.cancelAction)
                if let item = picked {
                    Button(actionLabel(item)) { prepare(item) }
                        .buttonStyle(.borderedProminent).disabled(!d.idle || item.fit.blocked)
                }
            }.controlSize(.large).padding(.horizontal, 22).frame(height: 62)
        }
        .frame(width: 820, height: 582)
        .onAppear {
            refresh()
            if let repo = d.suggestedRepo {
                if repo == "*" || !results.contains(where: { $0.id == repo }) { source = .catalog }
                selected = repo == "*" ? nil : repo
                d.suggestedRepo = nil
            }
            else { chooseFirst() }
        }
        .onChange(of: phase) { _, new in if new == .active { refresh() } }
        .onChange(of: filter) { _, _ in chooseFirst() }
        .onChange(of: newest) { _, _ in chooseFirst() }
        .onChange(of: store.snapshot.checked) { _, _ in
            refresh()
            if !results.contains(where: { $0.id == selected }) { chooseFirst() }
        }
        .onChange(of: store.release?.sequence) { _, _ in refresh() }
        .onChange(of: store.searchResults) { _, _ in if showingSearch { chooseFirst() } }
        .onChange(of: source) { _, _ in
            resetLookup()
            filter = CatalogFilter()
            refresh()
            if !results.contains(where: { $0.id == selected }) { chooseFirst() }
        }
        .onDisappear { lookup?.cancel(); store.cancelSearch() }
        .alert("Review model compatibility", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), presenting: confirmation) { item in
            Button("Cancel", role: .cancel) {}
            Button(item.local == nil ? "Download Anyway" : "Continue") { complete(item) }
        } message: { item in Text(item.manifest.title + "\n\n" + item.fit.reason + "\n\n" + item.fit.support) }
    }

    private var browse: some View {
        VStack(spacing: 10) {
            if source == .live {
                HStack {
                    Picker("Sort", selection: $newest) {
                        Text("Trending").tag(false)
                        Text("Newest").tag(true)
                    }.pickerStyle(.segmented).labelsHidden()
                    Spacer()
                    if store.refreshInProgress { ProgressView().controlSize(.small) }
                    Button("Refresh") { Task { await store.refresh() } }.disabled(store.refreshInProgress)
                }.padding(.horizontal, 16)
                Text(store.message ?? (store.snapshot.checked == nil ? "Refresh to load public MLX Community models." : "MLX Community · \(store.lastChecked)"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if source == .recommended {
                HStack {
                    Text("Ranked for your Mac").font(.headline)
                    Spacer()
                    if store.refreshInProgress { ProgressView().controlSize(.small) }
                    Button("Explore All") { source = .catalog }.buttonStyle(.link)
                }.padding(.horizontal, 16)
            }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(source == .catalog ? "Search models or press Return for the Hub" : "Filter models or tasks", text: $filter.query)
                    .textFieldStyle(.plain)
                    .onSubmit { if source == .catalog { store.search(filter.query) } }
                if !filter.query.isEmpty {
                    Button { store.cancelSearch(); filter.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Clear search")
                }
                if source == .catalog && !filter.query.isEmpty {
                    Button("Search Hub") { store.search(filter.query) }.buttonStyle(.link).disabled(store.searching)
                }
            }.padding(.horizontal, 9).frame(height: 29)
                .background(.quaternary, in: .rect(cornerRadius: 7)).padding(.horizontal, 16)
            if showingSearch {
                HStack {
                    if store.searching { ProgressView().controlSize(.small) }
                    Text(store.searchMessage ?? (store.searching ? "Checking public model files…" : "Hugging Face · MLX models"))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    Spacer()
                    if store.canPage && !store.searching {
                        Button("Load More") { store.search(filter.query, more: true) }.buttonStyle(.link)
                    }
                }.padding(.horizontal, 16)
            }
            HStack(spacing: 14) {
                Picker("Use", selection: $filter.use) {
                    ForEach(CatalogUse.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().accessibilityLabel("Filter by task").frame(width: 115)
                if source != .recommended { Toggle("Fits this Mac", isOn: $filter.fitsOnly).toggleStyle(.checkbox) }
                Spacer()
                Text(results.count == 1 ? "1 model" : "\(results.count) models").foregroundStyle(.secondary).font(.caption)
            }.padding(.horizontal, 16)
            if results.isEmpty {
                if !filter.query.isEmpty || filter.fitsOnly || filter.use != .all {
                    Button("Clear Filters") { filter = CatalogFilter() }.buttonStyle(.link).padding()
                }
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    List(results, selection: $selected) { item in
                        ModelChoiceRow(item: item, selected: selected == item.id)
                            .tag(item.id).id(item.id).listRowSeparator(.hidden)
                    }.listStyle(.inset).scrollContentBackground(.hidden)
                        .environment(\.defaultMinListRowHeight, 54)
                        .task(id: results.map(\.id)) {
                            try? await Task.sleep(for: .milliseconds(80))
                            if !Task.isCancelled, let selected {
                                proxy.scrollTo(selected, anchor: .top)
                                try? await Task.sleep(for: .milliseconds(100))
                                if !Task.isCancelled && selected == self.selected { proxy.scrollTo(selected) }
                            }
                        }
                }
            }
        }.padding(.top, 14)
    }

    private var custom: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label("Check a public repository", systemImage: "globe").font(.headline)
            Text("Paste a Hugging Face model URL or an owner/model ID. MLX Pro reads the file list and configuration before you download weights.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("mlx-community/model-name", text: $repository).textFieldStyle(.roundedBorder)
                .onChange(of: repository) { _, _ in resetLookup() }.onSubmit { checkRepo() }
            HStack {
                Button("Check Model") { checkRepo() }.disabled(HubPreview.repoID(repository) == nil || lookup != nil)
                if lookup != nil { ProgressView().controlSize(.small); Text("Checking files…").foregroundStyle(.secondary) }
            }
            if !repository.isEmpty && HubPreview.repoID(repository) == nil {
                Text("Enter an owner and model, such as mlx-community/Qwen3-4B-4bit.").font(.callout).foregroundStyle(.secondary)
            }
            if !errorText.isEmpty { Text(verbatim: errorText).foregroundStyle(.red).textSelection(.enabled) }
            Spacer()
            Text("Choose public MLX models with safetensors weights and a chat template. Private and gated downloads aren’t supported.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(22)
    }

    private var local: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label("Use a model on disk", systemImage: "folder").font(.headline)
            Text("Choose a folder containing config.json, a tokenizer and MLX safetensors weights. Files stay in place.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Choose Folder…") {
                guard let url = d.browse("Choose an MLX model folder") else { return }
                folder = Model(url)
                errorText = folder == nil ? "This folder needs config.json and MLX safetensors weights." : ""
                refresh()
            }
            if let folder { Text(verbatim: folder.url.path).textSelection(.enabled).foregroundStyle(.secondary) }
            if !errorText.isEmpty { Text(verbatim: errorText).foregroundStyle(.red) }
            Spacer()
            Text("The folder is checked on this Mac. No files are uploaded.").foregroundStyle(.secondary).font(.callout)
        }.padding(22)
    }

    private func resetLookup() {
        lookup?.cancel()
        lookup = nil
        repositoryResult = nil
        errorText = ""
    }

    private func checkRepo() {
        guard lookup == nil, let name = HubPreview.repoID(repository) else { return }
        resetLookup()
        lookup = Task {
            do {
                let result = try await HubPreview.lookup(name, mediaMap: ModelCatalog.mediaMap)
                guard !Task.isCancelled else { return }
                repositoryResult = result
                refresh()
            } catch {
                guard !Task.isCancelled else { return }
                errorText = error.localizedDescription
            }
            lookup = nil
        }
    }

    private func actionLabel(_ item: ModelOption) -> String {
        if item.fit.blocked { return "Unavailable" }
        if item.installed { return d.selected == item.local?.id ? "Done" : "Use Model" }
        if item.local != nil { return "Add Folder" }
        if !d.installed { return "Set Up MLX…" }
        let size = ModelCatalog.size(item.fit.disk)
        if item.fit.needsReview { return "Review Download…" }
        return item.fit.disk < item.manifest.download ? "Resume · \(size)" : "Download · \(size)"
    }

    private func prepare(_ item: ModelOption) {
        refresh()
        guard let current = picked, current.id == item.id, current.manifest.revision == item.manifest.revision,
              !current.fit.blocked else { return }
        if current.installed && current.local?.id == d.selected { d.adding = false }
        else if current.fit.needsReview { confirmation = current }
        else { complete(current) }
    }

    private func complete(_ item: ModelOption) {
        guard d.idle else { return }
        if let model = item.local {
            if item.installed { d.selected = model.id; d.adding = false }
            else { d.addFolder(model) }
        } else if !d.installed {
            d.adding = false
            d.install()
        } else { d.download(item.manifest) }
    }
}

struct ModelChoiceRow: View {
    let item: ModelOption
    let selected: Bool
    var body: some View {
        let m = item.manifest
        HStack(spacing: 10) {
            Image(systemName: m.icon).font(.title3).foregroundStyle(selected ? Color.primary : Color.brass)
                .frame(width: 34, height: 34).background(.primary.opacity(0.06), in: .rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                Text(m.title).font(.headline).lineLimit(1)
                Text(m.purpose).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 4) {
                FitBadge(fit: item.fit)
                Text(item.installed ? "Installed" : ModelCatalog.size(item.fit.disk)).font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 6).contentShape(Rectangle())
    }
}

struct ModelDetails: View {
    @EnvironmentObject private var d: Workspace
    let item: ModelOption
    let mac: MacCapacity
    private var m: ModelManifest { item.manifest }
    private var fit: ModelFit { item.fit }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    FitBadge(fit: fit)
                    Spacer()
                    if item.installed { Label("Installed", systemImage: "internaldrive").font(.callout).foregroundStyle(.secondary) }
                    else if let label = d.discovery.sourceLabel(m) {
                        Label(label, systemImage: "chart.line.uptrend.xyaxis").font(.callout).foregroundStyle(Color.brass)
                    } else if m.repo == "mlx-community/Qwen3-4B-4bit" && fit.grade == .fits {
                        Label("Everyday pick", systemImage: "star.fill").font(.callout).foregroundStyle(Color.brass)
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: m.title).font(.title2.bold()).lineLimit(2).textSelection(.enabled)
                    Text(m.inputs).foregroundStyle(.secondary)
                }
                Divider()
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Label("Estimated memory", systemImage: "memorychip")
                        Spacer()
                        Text("~\(ModelCatalog.memory(fit.ram))").fontWeight(.semibold)
                    }
                    ProgressView(value: min(1, Double(fit.ram) / Double(max(1, mac.budget))))
                        .tint(fit.ram > mac.budget ? .red : fit.grade == .tight ? .orange : .brass)
                    Text("\(ModelCatalog.memory(mac.budget)) model budget  ·  \(fit.context.formatted()) tokens")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Label(item.local == nil ? "Download" : "Weights on disk", systemImage: "internaldrive")
                    Spacer()
                    Text(ModelCatalog.size(item.local == nil ? fit.disk : m.weights)).fontWeight(.medium)
                }
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    let check = item.local.flatMap { d.chatChecks[$0.id] }
                    Label(check == true ? "Verified on this Mac" : check == false ? "Chat test failed" : fit.compatibility(m),
                          systemImage: "cpu").fontWeight(.medium)
                    if check == nil || fit.grade != .fits {
                        Text(fit.reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if item.installed, let model = item.local, !fit.needsSetup, !fit.blocked, fit.grade != .large {
                        Button("Test on This Mac") { d.checkChat(model) }
                            .disabled(!d.idle).help("Generate a short local test reply without using your chat history.")
                    }
                    if m.media && mac.mediaEngines == nil {
                        Text("Choose Set Up Media in Chat after adding this model.").font(.callout).foregroundStyle(.secondary)
                    }
                }
                if let url = m.cardURL {
                    Link(destination: url) {
                        Label("Model files & license", systemImage: "arrow.up.right.square")
                    }
                }
                Text([m.precision, m.family, m.license].compactMap { $0 }.joined(separator: "  ·  "))
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                if m.cardURL != nil {
                    Text(verbatim: m.repo).font(.caption).lineLimit(2).textSelection(.enabled).foregroundStyle(.secondary)
                }
            }.padding(22).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary.opacity(0.4))
    }
}
