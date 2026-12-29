import SwiftUI

struct UpdatesView: View {
    @EnvironmentObject private var d: Workspace
    private var store: CatalogStore { d.discovery }
    @State private var pane = 0
    @State private var url = ""
    @State private var reviewing: Model?
    @State private var capacity: MacCapacity?
    @State private var installing: TaskKind?

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("Updates").font(.title.bold())
                Spacer()
                Button("Done") { d.updatesOpen = false }.keyboardShortcut(.cancelAction)
            }
            Picker("Updates", selection: $pane) {
                Text("Catalog").tag(0)
                Text("Models").tag(1)
                Text("App & Engines").tag(2)
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch pane {
                    case 0: catalogPane
                    case 1: modelsPane
                    default: softwarePane
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(22).frame(width: 610, height: 492)
        .onAppear {
            capacity = MacCapacity.read(d)
            url = store.settings.endpoint
            if !store.available.isEmpty { pane = 1 }
        }
        .alert("Update installed model?", isPresented: Binding(get: { reviewing != nil }, set: { if !$0 { reviewing = nil } }), presenting: reviewing) { model in
            Button("Cancel", role: .cancel) {}
            Button("Update Model") {
                if let next = store.available[model.id] { d.update(model, to: next) }
            }
        } message: { model in
            if let next = store.available[model.id] {
                Text("Download \(ModelCatalog.size(next.download)) for \(model.title)? The original stays in a hidden backup folder. Existing chats and adapters will reference the new weights. Check adapter compatibility before use.")
            }
        }
        .alert("Install bundled engine packages?", isPresented: Binding(get: { installing != nil }, set: { if !$0 { installing = nil } }), presenting: installing) { kind in
            Button("Cancel", role: .cancel) {}
            Button("Install") {
                d.updatesOpen = false
                if kind == .mediaSetup { d.run(.mediaSetup, ["setup-media.sh"], "Installing MLX-VLM…") }
                else { d.install() }
            }
        } message: { _ in Text("This downloads the versions pinned by the installed MLX Pro build. Your model files stay in place.") }
    }

    @ViewBuilder private var catalogPane: some View {
        Panel {
            HStack {
                Label("Model discovery", systemImage: "sparkles").font(.headline)
                Spacer()
                if store.refreshInProgress { ProgressView().controlSize(.small) }
                Button(store.refreshInProgress ? "Checking…" : "Check for Updates") {
                    Task { await store.refresh() }
                }.disabled(store.refreshInProgress)
            }
            Text("Last Hub refresh · \(store.lastChecked)").foregroundStyle(.secondary)
            Toggle("Check for new models every 24 hours", isOn: Binding(get: { store.settings.daily }, set: store.daily))
            Text("While MLX Pro is active, check public Hugging Face listings and the optional publisher feed. Only metadata is fetched. Rankings and your Mac’s fit checks stay local.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let message = store.message { Text(message).foregroundStyle(.orange) }
        }
        Panel {
            HStack {
                Label("Signed catalog", systemImage: "checkmark.shield").font(.headline)
                Spacer()
                Text("Revision \(store.release?.sequence ?? 0) · \(store.curated.count) models").foregroundStyle(.secondary)
            }
            Text(store.settings.endpoint.isEmpty ? "Using the local publisher catalog. Live Hub discovery works independently." : "Only updates signed by this app’s publisher are accepted.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("Publisher source") {
                HStack {
                    TextField("Optional HTTPS feed URL", text: $url).textFieldStyle(.roundedBorder)
                    Button("Save") { store.setEndpoint(url) }.disabled(store.refreshInProgress)
                    Button("Import…") {
                        if let file = d.browse("Import signed catalog", folder: false) { store.importFeed(file) }
                    }
                }.padding(.top, 6)
            }
            if let text = store.feedMessage { Text(text).font(.callout).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private var modelsPane: some View {
        Panel {
            HStack {
                Label("Installed model revisions", systemImage: "shippingbox").font(.headline)
                Spacer()
                if store.modelCheckInProgress { ProgressView().controlSize(.small) }
                Button("Check Models") { Task { await store.checkModels(d.models) } }
                    .disabled(store.modelCheckInProgress || !d.idle || d.models.isEmpty)
            }
            Text("Checking sends the IDs of app-downloaded models to Hugging Face. Imported folders stay private. Select each update individually. Stop the server before updating.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let text = store.modelMessage { Text(text).foregroundStyle(.secondary) }
        }
        ForEach(d.models) { model in
            Panel {
                HStack {
                    Text(model.title).font(.headline).lineLimit(1)
                    Spacer()
                    if let sha = model.manifest.revision { Text(String(sha.prefix(10))).font(.system(.caption, design: .monospaced)) }
                    if CatalogStore.managedRepo(model) == nil { Text("Local folder").foregroundStyle(.secondary) }
                }
                if let next = store.available[model.id], let capacity {
                    let fit = ModelFit(next, mac: capacity, local: false)
                    HStack {
                        FitBadge(fit: fit)
                        Text("~\(ModelCatalog.memory(fit.ram)) memory · \(ModelCatalog.size(next.download)) download")
                        Spacer()
                        Button("Update…") { reviewing = model }
                            .disabled(fit.blocked || !d.idle || !d.installed || store.modelCheckInProgress)
                    }
                    Text(fit.reason).font(.callout).foregroundStyle(.secondary)
                    if let target = next.cardURL {
                        Link("Review revision " + String((next.revision ?? "").prefix(10)), destination: target)
                    }
                }
            }
        }
    }

    @ViewBuilder private var softwarePane: some View {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "Local"
        let build = Int(info?["CFBundleVersion"] as? String ?? "") ?? 0
        Panel {
            HStack {
                Label("MLX Pro", systemImage: "app").font(.headline)
                Spacer()
                Text("\(version) (\(build))")
            }
            if let latest = store.release, latest.appBuild > build {
                Text("Publisher lists MLX Pro \(latest.appVersion) (\(latest.appBuild)). Install a trusted app build separately.")
            } else {
                Text("This local build uses a separate app installer. Catalog updates cannot replace the app or install code.").foregroundStyle(.secondary)
            }
        }
        Panel {
            Label("Local engines", systemImage: "cpu").font(.headline)
            versionRow("MLX", "mlx", Workspace.python, store.release?.mlx)
            versionRow("MLX LM", "mlx_lm", Workspace.python, store.release?.mlxLM)
            versionRow("MLX-VLM", "mlx_vlm", Workspace.mediaRoot.appendingPathComponent("bin/python"), store.release?.mlxVLM)
            HStack {
                Button(d.installed ? "Repair MLX…" : "Set Up MLX…") { installing = .setup }.disabled(!d.idle)
                Button(d.mediaInstalled ? "Repair Media…" : "Set Up Media…") { installing = .mediaSetup }.disabled(!d.idle || !d.installed)
            }
            Text("Repair uses this build’s pinned packages. New engine versions require a compatible app build.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func versionRow(_ title: String, _ name: String, _ python: URL, _ advertised: String?) -> some View {
        let folder = python.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/python3.12/site-packages")
        let info = Workspace.files(folder).first { $0.lastPathComponent.hasPrefix(name + "-") && $0.pathExtension == "dist-info" }
        let version = info.map { String($0.deletingPathExtension().lastPathComponent.dropFirst(name.count + 1)) }
        return HStack {
            Text(title)
            Spacer()
            Text(version ?? "Not installed").foregroundStyle(.secondary)
            if let advertised, let version, advertised != version { Text("Publisher · \(advertised)").foregroundStyle(Color.brass) }
        }
    }
}
