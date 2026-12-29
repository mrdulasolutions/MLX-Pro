import Foundation

struct DiscoverySnapshot: Codable, Sendable {
    var checked: Date?
    var newest: [ModelManifest] = []
    var trending: [ModelManifest] = []
    var all: [ModelManifest] {
        var seen = Set<String>()
        return (trending + newest).filter { seen.insert($0.repo).inserted }
    }
    var valid: Bool {
        [newest, trending].allSatisfy { group in
            group.count <= 32 && group.allSatisfy { $0.validMetadata && $0.repo.hasPrefix("mlx-community/") }
        }
    }
}

extension ModelManifest {
    var validMetadata: Bool {
        guard HubPreview.repoID(repo) == repo, let revision,
              revision.range(of: "^[a-f0-9]{40,64}$", options: .regularExpression) != nil,
              (1...10_000_000_000_000).contains(download), weights > 0, weights <= download,
              (1...16_777_216).contains(context), (1...17_179_869_184).contains(cachePerToken ?? 1),
              !title.isEmpty, title.count <= 200, purpose.count <= 256, family.count <= 128,
              (license ?? "").count <= 128 else { return false }
        return true
    }

    var displayName: String {
        let name = repo.split(separator: "/").last.map(String.init) ?? repo
        return name.replacingOccurrences(of: #"(?i)(-mlx)?-[248]bit$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "-", with: " ")
    }
}

enum HubDiscovery {
    struct Listing: Decodable, Sendable {
        let id: String
        let sha: String?
        let pipeline_tag: String?
        let tags: [String]?
        var chat: Bool {
            guard HubPreview.repoID(id) == id, sha != nil else { return false }
            if let type = pipeline_tag {
                return ["text-generation","image-text-to-text","any-to-any","audio-text-to-text","video-text-to-text"].contains(type)
            }
            return (tags ?? []).contains("mlx") && id.lowercased().contains("bit")
        }
    }

    static func list(order: String, query: String? = nil, limit: Int = 64) async throws -> [Listing] {
        let session = HubPreview.publicSession()
        defer { session.invalidateAndCancel() }
        var url = URLComponents()
        var params = [URLQueryItem(name: "sort", value: order), URLQueryItem(name: "direction", value: "-1"),
                      URLQueryItem(name: "limit", value: String(limit))]
        if let query {
            params.append(URLQueryItem(name: "filter", value: "mlx"))
            params.append(URLQueryItem(name: "search", value: query))
        } else { params.append(URLQueryItem(name: "author", value: "mlx-community")) }
        params += ["sha", "tags", "pipeline_tag"].map { URLQueryItem(name: "expand", value: $0) }
        url.queryItems = params
        let bytes = try await HubPreview.read(session, "api/models?" + (url.percentEncodedQuery ?? ""))
        let items = try JSONDecoder().decode([Listing].self, from: bytes)
        return items.filter { $0.chat && (query != nil || $0.id.hasPrefix("mlx-community/")) }
    }

    /// Give different families a chance to appear even when many quantizations arrive at once.
    static func diverse(_ items: [Listing], maxCount: Int) -> [Listing] {
        var seen = Set<String>(), first: [Listing] = [], more: [Listing] = []
        for item in items {
            let key = item.id.lowercased().replacingOccurrences(of: #"-((mlx|optiq)-)?([0-9]+bit|oq[23468]\w*)(-mtp)?$"#,
                                                                  with: "", options: .regularExpression)
            if seen.insert(key).inserted { first.append(item) } else { more.append(item) }
        }
        return Array((first + more).prefix(maxCount))
    }

    static func inspect(_ items: [Listing], cached: [ModelManifest], map: [String: [String]]) async throws -> [ModelManifest] {
        var work: [Listing] = [], values: [String: ModelManifest] = [:], seen = Set<String>()
        for item in items where seen.insert(item.id).inserted {
            if let hit = cached.first(where: { $0.repo == item.id && $0.revision == item.sha && $0.validMetadata }) {
                values[item.id] = hit
            } else { work.append(item) }
        }
        // Limit concurrent metadata lookups, never fetch weights in discovery.
        for offset in stride(from: 0, to: work.count, by: 3) {
            try Task.checkCancellation()
            await withTaskGroup(of: ModelManifest?.self) { group in
                for entry in work.dropFirst(offset).prefix(3) {
                    group.addTask {
                        guard !Task.isCancelled, var m = try? await HubPreview.lookup(entry.id, mediaMap: map),
                              m.validMetadata, m.incompatible == nil else { return nil }
                        m.title = m.displayName
                        m.purpose = m.repo.split(separator: "/").first.map(String.init) ?? m.family
                        return m
                    }
                }
                for await value in group { if let value { values[value.repo] = value } }
            }
        }
        try Task.checkCancellation()
        if !items.isEmpty && values.isEmpty { throw PreviewError("No model files could be verified. Try a different search or check the connection.") }
        return items.compactMap { values[$0.id] }
    }

    static func refresh(previous: DiscoverySnapshot, curated: [ModelManifest], map: [String: [String]]) async throws -> DiscoverySnapshot {
        async let recent = list(order: "createdAt")
        async let popular = list(order: "trendingScore")
        let newest = diverse(try await recent, maxCount: 10)
        let trending = diverse(try await popular, maxCount: 14)
        let found = try await inspect(newest + trending, cached: previous.all + curated, map: map)
        let index = Dictionary(found.map { ($0.repo, $0) }, uniquingKeysWith: { a, _ in a })
        let fresh = newest.compactMap { index[$0.id] }
        let hot = trending.compactMap { index[$0.id] }
        guard !fresh.isEmpty && !hot.isEmpty else { throw PreviewError("No verified public listings were available. Keeping your previous catalog.") }
        return DiscoverySnapshot(checked: Date(), newest: fresh, trending: hot)
    }

    static func search(_ text: String, cached: [ModelManifest], map: [String: [String]], page: Int = 0) async throws -> [ModelManifest] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty && query.count <= 100 else { throw PreviewError("Use a search between 1 and 100 characters.") }
        let items = try await list(order: "downloads", query: query, limit: min(1000, 64 * (page + 1)))
        return try await inspect(Array(items.dropFirst(12 * page).prefix(12)), cached: cached, map: map)
    }
}
