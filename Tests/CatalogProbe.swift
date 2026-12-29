import SwiftUI

@main @MainActor
struct CatalogProbe {
    static var dir: URL { Bundle.main.bundleURL }
    static func require(_ check: Bool, _ message: String) throws {
        if !check { throw PreviewError(message) }
    }
    static func capture<V: View>(_ view: V, name: String, width: CGFloat = 800, height: CGFloat = 566, dark: Bool = false) async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let root = NSHostingView(rootView: view.frame(width: width, height: height)
            .background(Color(nsColor: .windowBackgroundColor)).tint(.brass))
        window.contentView = root
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(450))
        root.layoutSubtreeIfNeeded()
        guard let pixels = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { throw PreviewError("Snapshot failed") }
        root.cacheDisplay(in: root.bounds, to: pixels)
        try pixels.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name + ".png"))
    }

    static func main() async throws {
        _ = NSApplication.shared
        let d = Workspace(historyFolder: dir.appendingPathComponent("test"))
        let actual = MacCapacity.read(d)
        let catalog = ModelCatalog.entries
        try require(catalog.count == 17 && Set(catalog.map(\.repo)).count == 17, "Incomplete catalog")
        let available = catalog.map { ModelOption($0, mac: actual, models: d.models) }
        print(actual.chip, actual.physical, "Metal", actual.metal ?? -1, "budget", actual.budget, "disk", actual.free ?? -1)
        for option in available {
            let m = option.manifest
            print(m.title, option.fit.grade.rawValue, ModelCatalog.memory(option.fit.ram), option.fit.support, option.installed ? "installed" : "")
            try require(m.hasTemplate && m.hasTokenizer && m.incompatible == nil && m.cachePerToken != nil &&
                        m.cardURL != nil && m.weights > 0 && m.precision == "4-bit", "Invalid catalog entry \(m.repo)")
            if option.installed {
                try require(option.fit.disk == 0 && option.local != nil, "Double counting an installed model")
            }
        }
        let gib = MacCapacity.gib
        func computer(_ gb: Int64, storage: Int64 = 100_000_000_000, media: Bool = true, metal: Bool = true) -> MacCapacity {
            MacCapacity(chip: "Test", physical: gb * gib, metal: metal ? gb * gib * 3 / 4 : nil, free: storage,
                        textEngines: ["qwen3","qwen2","llama","lfm2","qwen3_moe"], mediaEngines: media ? ["idefics3","gemma4","qwen3_vl","qwen2_5_vl"] : nil)
        }
        let qwen = catalog[0], bigger = catalog[1], gemma = catalog[4], huge = catalog.last!
        try require(ModelFit(qwen, mac: computer(8), local: false).grade == .fits, "8 GB starter")
        try require(ModelFit(bigger, mac: computer(8), local: false).grade == .large, "8 GB heavy model")
        try require(ModelFit(huge, mac: computer(24), local: false).grade == .large, "24 GB model too large")
        try require(ModelFit(huge, mac: computer(128), local: false).grade == .fits, "128 GB large model")
        let tight = MacCapacity(chip: "Test", physical: 16*gib, metal: 4*gib, free: 200*gib, textEngines: ["qwen3"], mediaEngines: nil)
        try require(ModelFit(qwen, mac: tight, local: false).grade == .tight, "Tight metal budget")
        let disk = computer(24, storage: qwen.download + MacCapacity.diskReserve - 1)
        try require(ModelFit(qwen, mac: disk, local: false).grade == .disk, "Download safety reserve")
        try require(ModelFit(qwen, mac: disk, local: true).grade == .fits, "Import in place")
        try require(ModelFit(qwen, mac: disk, local: false, partial: 1).grade == .fits, "Resume bytes")
        try require(ModelFit(qwen, mac: computer(24,metal: false), local: false).blocked, "Missing Metal")
        try require(ModelFit(gemma, mac: computer(24,media: false), local: false).needsSetup, "Missing media setup")
        let low = catalog.map { ModelOption($0, mac: computer(8), models: []) }
        try require(CatalogFilter(fitsOnly: true).apply(low).allSatisfy { $0.fit.grade == .fits }, "Fit filter")
        try require(CatalogFilter(query: "Qwen 7B", use: .code).apply(low).count == 1, "Coding filter")
        try require(CatalogFilter(use: .audio).apply(low).count == 2, "Audio filter")
        try require(CatalogFilter(use: .image).apply(low).count == 5, "Image filter")
        try require(HubPreview.repoID(" https://huggingface.co/test/model/ ") == "test/model", "Repository URL")
        for invalid in ["/a/b","foo/../test","x/x--x","https://example.org/a/b","a/b?t=1","a/b/resolve/main"] {
            try require(HubPreview.repoID(invalid) == nil, "Invalid ID \(invalid)")
        }
        let broken = dir.appendingPathComponent("broken", isDirectory: true)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data(#"{"model_type":"qwen3"}"#.utf8).write(to: broken.appendingPathComponent("config.json"))
        try Data([1]).write(to: broken.appendingPathComponent("model.safetensors"))
        try Data(#"{"weight_map":{"x":"missing.safetensors"}}"#.utf8).write(to: broken.appendingPathComponent("model.safetensors.index.json"))
        try require(Model(broken)?.manifest.incompatible != nil, "Missing shards")
        try await capture(AddModel().environmentObject(d), name: "Browse")
        d.suggestedRepo = huge.repo
        try await capture(AddModel().environmentObject(d), name: "Large", dark: true)
        if CommandLine.arguments.contains("--test-starters") {
            let before = d.selected
            for item in available where [catalog[2].id, catalog[4].id, catalog[5].id].contains(item.id) {
                guard let model = item.local else { throw PreviewError("Missing test model \(item.id)") }
                d.checkChat(model)
                for _ in 0..<2000 {
                    if d.idle { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
                guard d.idle, d.chatChecks[model.id] == true else {
                    print("FAIL", item.id, d.problem ?? "missing result")
                    d.stop()
                    exit(1)
                }
                print("PASS local test reply", model.title)
            }
            try require(d.selected == before && d.history.isEmpty && d.turns.isEmpty && !d.online, "Test changed library or Chat")
            d.suggestedRepo = catalog[4].repo
            try await capture(AddModel().environmentObject(d), name: "Tested")
        }
        try await capture(LibraryView().environmentObject(d), name: "Library", width: 870, height: 900)
        print("PASS model catalog, local inspection, capabilities, filters, hardware limits, storage and native sheets")
    }
}
