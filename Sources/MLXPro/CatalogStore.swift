import SwiftUI

@MainActor
final class CatalogStore: ObservableObject {
    struct Settings: Codable {
        var daily = true
        var endpoint = ""
        var attempted: Date?
    }

    let directory: URL
    let publicKey: Data
    @Published private(set) var release: CatalogRelease?
    @Published private(set) var snapshot = DiscoverySnapshot()
    @Published private(set) var settings = Settings()
    @Published private(set) var refreshInProgress = false
    @Published private(set) var modelCheckInProgress = false
    @Published private(set) var available: [String: ModelManifest] = [:]
    @Published var message: String?
    @Published var modelMessage: String?
    @Published var feedMessage: String?
    @Published var searchResults: [ModelManifest] = []
    @Published var searchMessage: String?
    @Published var searching = false
    @Published var searchTerm = ""
    @Published var canPage = false
    private var searchTask: Task<Void, Never>?
    private var page = 0

    var curated: [ModelManifest] { release?.entries ?? ModelCatalog.entries }
    var all: [ModelManifest] {
        var seen = Set<String>()
        return (curated + snapshot.all).filter { seen.insert($0.repo).inserted }
    }
    var lastChecked: String {
        snapshot.checked.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Never"
    }

    init(directory: URL) {
        self.directory = directory
        let decoder = JSONDecoder()
        let resource = Workspace.runtime
        publicKey = (try? decoder.decode(Data.self, from: Data(contentsOf: resource.appendingPathComponent("catalog-public-key.json")))) ?? Data()
        if let bundled = try? Data(contentsOf: resource.appendingPathComponent("curated.json")) {
            release = try? CatalogRelease.verify(bundled, key: publicKey, minimum: 1)
        }
        if let data = Self.read("publisher.json", directory),
           let verified = try? CatalogRelease.verify(data, key: publicKey, minimum: (release?.sequence ?? 0) + 1) {
            release = verified
        }
        if let data = Self.read("settings.json", directory),
           let preferences = try? decoder.decode(Settings.self, from: data) { settings = preferences }
        if let data = Self.read("discovery.json", directory),
           let cache = try? decoder.decode(DiscoverySnapshot.self, from: data), cache.valid {
            snapshot = cache
        }
    }

    private static func read(_ filename: String, _ dir: URL) -> Data? {
        let file = dir.appendingPathComponent(filename)
        guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, (info.fileSize ?? Int.max) <= 2_097_152 else { return nil }
        return try? Data(contentsOf: file)
    }

    private func write(_ data: Data, to filename: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: directory.appendingPathComponent(filename), options: .atomic)
    }

    private func saveSettings() {
        do { try write(JSONEncoder().encode(settings), to: "settings.json") }
        catch { message = "Couldn’t save catalog preferences." }
    }

    func daily(_ enabled: Bool) {
        settings.daily = enabled
        saveSettings()
        if enabled { Task { await refreshIfDue() } }
    }

    func setEndpoint(_ text: String) {
        let url = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard url.isEmpty || CatalogRelease.endpoint(url) != nil else {
            feedMessage = "Use a direct HTTPS URL without credentials or a query."
            return
        }
        settings.endpoint = url
        saveSettings()
        feedMessage = url.isEmpty ? "Publisher checks disabled." : "Publisher URL saved."
    }

    @discardableResult
    func apply(_ bytes: Data) throws -> Bool {
        let next = try CatalogRelease.verify(bytes, key: publicKey, minimum: release?.sequence ?? 1)
        if next.sequence == release?.sequence { return false }
        try write(bytes, to: "publisher.json")
        release = next
        return true
    }

    func importFeed(_ url: URL) {
        do {
            guard let bytes = Self.read(url.lastPathComponent, url.deletingLastPathComponent()) else { throw PreviewError("Choose a signed catalog file under 2 MB.") }
            feedMessage = try apply(bytes) ? "Signed catalog updated." : "Catalog is current."
        } catch { feedMessage = error.localizedDescription }
    }

    func due(at now: Date) -> Bool {
        guard settings.daily, !refreshInProgress else { return false }
        if let last = snapshot.checked, (0..<86400).contains(now.timeIntervalSince(last)) { return false }
        if let last = settings.attempted, (0..<3600).contains(now.timeIntervalSince(last)) { return false }
        return true
    }
    func refreshIfDue() async {
        if due(at: Date()) { await refresh() }
    }

    func refresh() async {
        guard !refreshInProgress else { return }
        refreshInProgress = true
        defer { refreshInProgress = false }
        settings.attempted = Date()
        saveSettings()
        message = nil
        if let url = CatalogRelease.endpoint(settings.endpoint) {
            do {
                let bytes = try await CatalogRelease.fetch(url)
                try Task.checkCancellation()
                feedMessage = try apply(bytes) ? "Signed catalog updated." : "Signed catalog is current."
            } catch { feedMessage = "Publisher check failed. " + error.localizedDescription }
        }
        do {
            let next = try await HubDiscovery.refresh(previous: snapshot, curated: curated, map: ModelCatalog.mediaMap)
            try Task.checkCancellation()
            try saveSnapshot(next)
        } catch {
            if !Task.isCancelled { message = "Keeping saved recommendations. " + error.localizedDescription }
        }
    }

    func saveSnapshot(_ value: DiscoverySnapshot) throws {
        guard value.valid, !value.newest.isEmpty, !value.trending.isEmpty else { throw PreviewError("Invalid discovery results.") }
        try write(JSONEncoder().encode(value), to: "discovery.json")
        snapshot = value
        message = nil
    }

    func search(_ text: String, more: Bool = false) {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        cancelSearch()
        if !more { searchResults = []; searchTerm = query; page = 0; canPage = false }
        searchMessage = nil
        searching = true
        searchTask = Task {
            do {
                let models = try await HubDiscovery.search(query, cached: all + searchResults, map: ModelCatalog.mediaMap, page: page)
                try Task.checkCancellation()
                var seen = Set(searchResults.map(\.repo))
                searchResults += models.filter { seen.insert($0.repo).inserted }
                canPage = !models.isEmpty && page < 82
                page += 1
                if models.isEmpty { searchMessage = more ? "No more results." : "No matching public MLX chat models." }
            } catch {
                guard !Task.isCancelled else { return }
                searchMessage = error.localizedDescription
            }
            searching = false
        }
    }
    func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        searching = false
    }

    static func managedRepo(_ model: Model) -> String? {
        let folder = Workspace.root.appendingPathComponent("Models")
        guard model.url.deletingLastPathComponent().path == folder.path, model.manifest.revision != nil else { return nil }
        return HubPreview.repoID(model.key.replacingOccurrences(of: "--", with: "/"))
    }
    func checkModels(_ models: [Model]) async {
        guard !modelCheckInProgress else { return }
        modelCheckInProgress = true
        defer { modelCheckInProgress = false }
        var results: [String: ModelManifest] = [:], skipped = 0, checked = 0
        for model in models {
            guard let repo = Self.managedRepo(model) else { continue }
            if Task.isCancelled { return }
            do {
                let preview = try await HubPreview.lookup(repo, mediaMap: ModelCatalog.mediaMap)
                guard preview.validMetadata, preview.incompatible == nil else { skipped += 1; continue }
                checked += 1
                if preview.revision != model.manifest.revision { results[model.id] = preview }
            } catch { skipped += 1 }
        }
        available = results
        modelMessage = "\(checked) checked · \(results.count) updates" + (skipped == 0 ? "" : " · \(skipped) unavailable")
    }
    func updated(_ path: String) { available.removeValue(forKey: path) }

    func ranked(mac: MacCapacity, models: [Model]) -> [ModelOption] {
        let source = all
        let popular = Set(snapshot.trending.map(\.repo))
        let new = Set(snapshot.newest.map(\.repo))
        let pinned = Set(curated.map(\.repo))
        func rank(_ option: ModelOption) -> Int {
            let m = option.manifest
            var score = pinned.contains(m.repo) ? 30 : 0
            if popular.contains(m.repo) { score += 32 }
            if new.contains(m.repo) { score += 12 }
            if ModelCatalog.tested.contains(m.revision ?? "") { score += 10 }
            if !option.fit.needsSetup { score += 6 }
            let target = min(Double(mac.budget) * 0.44, 7.0 * Double(MacCapacity.gib))
            score -= Int(abs(Double(option.fit.ram) - target) / Double(MacCapacity.gib) * 2)
            return score
        }
        let sorted = source.map { ModelOption($0, mac: mac, models: models) }
            .filter { $0.fit.grade == .fits }
            .enumerated().sorted {
                let a = rank($0.element), b = rank($1.element)
                return a == b ? $0.offset < $1.offset : a > b
            }.map(\.element)
        var first: [ModelOption] = [], rest: [ModelOption] = [], categories = Set<String>()
        for item in sorted {
            let m = item.manifest
            let category = m.audio ? "audio" : m.vision ? "vision" : m.isCode ? "code" : "text"
            if !item.installed && categories.insert(category).inserted { first.append(item) }
            else { rest.append(item) }
        }
        // Reserve a visible slot for an eligible new or trending conversion.
        var recommendations = first + rest
        if let featured = recommendations.firstIndex(where: {
            !$0.installed && $0.fit.knownEngine && !pinned.contains($0.id) &&
                (popular.contains($0.id) || new.contains($0.id))
        }), featured > 1 {
            let fresh = recommendations.remove(at: featured)
            recommendations.insert(fresh, at: 1)
        }
        return recommendations
    }

    func sourceLabel(_ model: ModelManifest) -> String? {
        if snapshot.trending.contains(where: { $0.repo == model.repo && $0.revision == model.revision }) { return "Trending" }
        if snapshot.newest.contains(where: { $0.repo == model.repo && $0.revision == model.revision }) { return "New release" }
        return nil
    }
}
