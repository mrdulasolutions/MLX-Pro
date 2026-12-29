import SwiftUI

struct TrainedModels: View {
    @EnvironmentObject private var d: Workspace

    var body: some View {
        if !d.savedAddOns.isEmpty || d.removedAddOnName != nil {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Trained models").font(.title3.bold())
                    Text(d.savedAddOns.count.formatted()).foregroundStyle(.secondary)
                }
                AddOnRemovalNotice()
                if !d.savedAddOns.isEmpty {
                    Panel {
                        ForEach(d.savedAddOns) { addOn in
                            if addOn.id != d.savedAddOns.first?.id { Divider() }
                            HStack(spacing: 12) {
                                Image(systemName: "graduationcap.fill").font(.title2).foregroundStyle(Color.brass)
                                    .frame(width: 40, height: 40).background(Color.brass.opacity(0.10), in: .rect(cornerRadius: 10))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: d.studio.versionTitle(addOn.url)).font(.headline)
                                    Text(verbatim: "\(d.addOnModelName(addOn))  ·  \(ModelCatalog.size(addOn.bytes)) add-on")
                                        .font(.caption).foregroundStyle(.secondary)
                                    if let reason = d.removalBlock(addOn) {
                                        Text(reason).font(.callout).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if d.adapter == addOn.id {
                                    Label("Selected", systemImage: "checkmark.circle.fill").foregroundStyle(Color.brass).font(.callout)
                                }
                                Button {
                                    NSWorkspace.shared.activateFileViewerSelecting([addOn.url])
                                } label: { Label("Show in Finder", systemImage: "folder").labelStyle(.iconOnly) }
                                    .help("Show in Finder")
                                DeleteAddOnButton(addOn: addOn)
                            }
                        }
                    }
                }
            }
        }
    }
}

struct DeleteAddOnButton: View {
    @EnvironmentObject private var d: Workspace
    let addOn: SavedAddOn
    @State private var pending: SavedAddOn?

    var body: some View {
        let blocked = d.removalBlock(addOn)
        let title = d.studio.versionTitle(addOn.url)
        Button(role: .destructive) {
            pending = addOn
        } label: {
            Label("Delete…", systemImage: "trash")
        }
        .disabled(blocked != nil)
        .help(blocked ?? "Move this add-on to the Trash")
        .accessibilityLabel("Delete \(title)")
        .alert("Move “\(title)” to the Trash?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { target in
            Button("Move to Trash", role: .destructive) {
                do { try d.removeAddOn(target) }
                catch { d.problem = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text(verbatim: details(target))
        }
    }

    private func details(_ target: SavedAddOn) -> String {
        var text = "This removes one add-on for \(d.addOnModelName(target)). Your original model, other runs, and training examples stay on this Mac."
        if d.adapter == target.id {
            text += "\n\nChat will switch to the original model and keep your draft."
        }
        if d.history.contains(where: { $0.adapter == target.id }) {
            text += "\n\nYou can still read chats that used this add-on, but you can’t continue them without it."
        }
        return text
    }
}

struct AddOnRemovalNotice: View {
    @EnvironmentObject private var d: Workspace

    var body: some View {
        if let name = d.removedAddOnName {
            HStack {
                Label("Moved “\(name)” to the Trash.", systemImage: "checkmark.circle")
                Spacer()
                Button { d.removedAddOnName = nil } label: {
                    Label("Dismiss", systemImage: "xmark").labelStyle(.iconOnly)
                }.buttonStyle(.plain).help("Dismiss")
            }.font(.callout).foregroundStyle(.secondary)
        }
    }
}
