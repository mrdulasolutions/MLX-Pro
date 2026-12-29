import SwiftUI
import CryptoKit

@main @MainActor
struct DiscoveryProbe {
    static var dir: URL { Bundle.main.bundleURL }
    static func require(_ ok: Bool, _ label: String) throws {
        if !ok { throw PreviewError("Failed \(label)") }
    }
    static func capture<V: View>(_ v: V, name: String, size: CGSize = CGSize(width: 820, height: 582)) async throws {
        let win = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        let root = NSHostingView(rootView: v.frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)).tint(.brass))
        win.contentView = root
        win.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(450))
        root.layoutSubtreeIfNeeded()
        let pixels = root.bitmapImageRepForCachingDisplay(in: root.bounds)!
        root.cacheDisplay(in: root.bounds, to: pixels)
        try pixels.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name + ".png"))
    }
    static func main() async {
        do { try await run() }
        catch { print("FAIL", error.localizedDescription); exit(1) }
    }
    static func run() async throws {
        _ = NSApplication.shared
        let d = Workspace(historyFolder: dir.appendingPathComponent("QA"))
        let s = d.discovery
        try require(s.release?.sequence == 1 && s.curated == ModelCatalog.entries, "shipped catalog and key")
        let key = Curve25519.Signing.PrivateKey()
        let payload = try JSONEncoder().encode(s.release!)
        let sample = try JSONEncoder().encode(CatalogRelease.Envelope(payload: payload, signature: key.signature(for: payload)))
        _ = try CatalogRelease.verify(sample, key: key.publicKey.rawRepresentation, minimum: 1)
        try require((try? s.apply(sample)) == nil, "foreign key")
        try require((try? CatalogRelease.verify(sample, key: key.publicKey.rawRepresentation, minimum: 2)) == nil, "stale sequence")
        let altered = try JSONEncoder().encode(CatalogRelease.Envelope(payload: payload + Data([32]), signature: key.signature(for: payload)))
        try require((try? CatalogRelease.verify(altered, key: key.publicKey.rawRepresentation, minimum: 1)) == nil, "altered payload")
        try require(CatalogRelease.endpoint("https://example.org/models.json") != nil &&
                    CatalogRelease.endpoint("http://example.org/models.json") == nil &&
                    CatalogRelease.endpoint("https://user:password@example.org") == nil, "feed URLs")
        let now = Date()
        try require(s.due(at: now), "first launch")
        let fixture = DiscoverySnapshot(checked: now, newest: [s.curated[0]], trending: [s.curated[1]])
        try s.saveSnapshot(fixture)
        let restored = CatalogStore(directory: s.directory)
        try require(restored.snapshot.all.count == 2 && !restored.due(at: now.addingTimeInterval(86399)) && restored.due(at: now.addingTimeInterval(86401)), "offline cache and daily interval")
        restored.daily(false)
        try require(!CatalogStore(directory: s.directory).due(at: now.addingTimeInterval(86401)), "opt out")
        try require((try? s.saveSnapshot(DiscoverySnapshot())) == nil && s.snapshot.all.count == 2, "invalid refresh discarded")
        if let index = CommandLine.arguments.firstIndex(of: "--signed") {
            let bytes = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
            let target = CatalogStore(directory: dir.appendingPathComponent("publisher-test"))
            try require(try target.apply(bytes), "publisher update")
            let next = CatalogStore(directory: target.directory)
            try require(next.release?.sequence == 2, "publisher update persisted")
            let bundled = try Data(contentsOf: Workspace.runtime.appendingPathComponent("curated.json"))
            try require((try? next.apply(bundled)) == nil && next.release?.sequence == 2, "publisher rollback protection")
            print("PASS trusted upgrade, cache restore and rejected downgrade")
        }
        print("PASS signature, stale sequence, altered payload, opt-out, daily refresh and cached fallback")
        if CommandLine.arguments.contains("--live") {
            await s.refresh()
            if let message = s.message { throw PreviewError(message) }
            print("Live metadata", s.snapshot.newest.count, "new", s.snapshot.trending.count, "trending", s.all.count, "unique")
            try require(s.snapshot.all.count > 2 && s.all.count > 17, "discovery results")
            s.search("Qwen3-4B")
            while s.searching { try await Task.sleep(for: .milliseconds(100)) }
            try require(!s.searchResults.isEmpty, s.searchMessage ?? "search returned no results")
            print("PASS live search", s.searchResults.count)
            let starters = d.models.filter { ["mlx-community--Qwen3-0.6B-4bit", "mlx-community--SmolVLM-256M-Instruct-4bit","mlx-community--gemma-4-e2b-it-4bit"].contains($0.key) }
            await s.checkModels(starters)
            print("PASS model IDs only", s.modelMessage ?? "")
            try require(s.modelMessage?.contains("0 unavailable") == true || s.modelMessage?.contains("unavailable") == false, "starter revision checks")
        }
        let capacity = MacCapacity.read(d)
        let ranked = s.ranked(mac: capacity, models: d.models)
        try require(!ranked.isEmpty && ranked.allSatisfy { $0.fit.grade == .fits }, "ranked fit")
        if s.snapshot.all.contains(where: { entry in
            !s.curated.contains { $0.id == entry.id } && ranked.contains { $0.id == entry.id && !$0.installed && $0.fit.knownEngine }
        }) {
            try require(ranked.prefix(3).contains { s.sourceLabel($0.manifest) != nil }, "visible live recommendation")
        }
        print("Ranked", ranked.prefix(6).map(\.manifest.title))
        try await capture(AddModel().environmentObject(d), name: "Recommended")
        try await capture(AddModel(source: .live).environmentObject(d), name: "Live")
        try await capture(AddModel(source: .catalog).environmentObject(d), name: "Explore")
        try await capture(UpdatesView().environmentObject(d), name: "Updates", size: .init(width: 610, height: 492))
        print("PASS native model browser and update views")
    }
}
