import Foundation

/// Compile with Sources/MLXPro/ModelManifest.swift. Only public metadata is fetched.
@main struct UpdateCatalog {
    static let choices = [
        ("Qwen3-4B-4bit", "Qwen3 4B", "Everyday writing and questions"),
        ("Qwen3-8B-4bit", "Qwen3 8B", "Longer answers and reasoning"),
        ("Qwen3-0.6B-4bit", "Qwen3 0.6B", "Quick replies and short documents"),
        ("Qwen2.5-Coder-7B-Instruct-4bit", "Qwen 2.5 Coder 7B", "Write, explain and debug code"),
        ("gemma-4-e2b-it-4bit", "Gemma 4 E2B", "Photos, video frames and audio"),
        ("SmolVLM-256M-Instruct-4bit", "SmolVLM 256M", "Quick image and video frame questions"),
        ("Llama-3.2-3B-Instruct-4bit", "Llama 3.2 3B", "Summaries and everyday conversation"),
        ("Qwen3-VL-2B-Instruct-4bit", "Qwen3 VL 2B", "Read charts and screenshots"),
        ("Qwen3-1.7B-4bit", "Qwen3 1.7B", "Lightweight writing and editing"),
        ("Qwen2.5-Coder-3B-Instruct-4bit", "Qwen 2.5 Coder 3B", "Quick coding questions"),
        ("gemma-4-e4b-it-4bit", "Gemma 4 E4B", "Images, audio and visual reasoning"),
        ("LFM2-350M-4bit", "LFM2 350M", "Fast short-form text"),
        ("Qwen3-14B-4bit", "Qwen3 14B", "Detailed drafting and analysis"),
        ("Qwen2.5-VL-7B-Instruct-4bit", "Qwen 2.5 VL 7B", "Detailed diagrams and visual analysis"),
        ("Qwen3-Coder-30B-A3B-Instruct-4bit", "Qwen3 Coder 30B", "Larger coding projects"),
        ("Qwen3-32B-4bit", "Qwen3 32B", "Complex text and reasoning"),
        ("Meta-Llama-3.1-70B-Instruct-4bit", "Llama 3.1 70B", "Large-scale writing and analysis")
    ]

    static func main() async throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Runtime")
        let media = try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: root.appendingPathComponent("media.json")))
        var models: [ModelManifest] = []
        for start in stride(from: 0, to: choices.count, by: 4) {
            let batch = choices.dropFirst(start).prefix(4)
            try await withThrowingTaskGroup(of: ModelManifest.self) { group in
                for (key, title, purpose) in batch {
                    group.addTask {
                        do {
                            var model = try await HubPreview.lookup("mlx-community/" + key, mediaMap: media)
                            model.title = title
                            model.purpose = purpose
                            return model
                        } catch {
                            print(key, error.localizedDescription)
                            throw error
                        }
                    }
                }
                for try await m in group {
                    print(m.title, m.family, m.download, m.bits ?? 0, m.vision, m.audio, m.hasTemplate, m.incompatible ?? "ok")
                    models.append(m)
                }
            }
        }
        let ordered = choices.compactMap { key, _, _ in models.first { $0.repo == "mlx-community/" + key } }
        guard ordered.count == choices.count, ordered.allSatisfy({ $0.incompatible == nil && $0.hasTemplate }) else { exit(1) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(ordered).write(to: root.appendingPathComponent("catalog.json"), options: .atomic)
    }
}
