import Foundation

/// Immutable facts about one revision. The same checks feed catalog generation,
/// user-entered repositories and the local folder preview.
struct ModelManifest: Codable, Identifiable, Hashable, Sendable {
    var id: String { repo }
    var repo: String
    var revision: String?
    var title: String
    var purpose: String
    var license: String?
    let family: String
    let bits: Int?
    let download: Int64
    let weights: Int64
    let context: Int
    let cachePerToken: Int64?
    let vision: Bool
    let audio: Bool
    let hasTemplate: Bool
    let hasTokenizer: Bool
    let incompatible: String?
    var key: String { repo.replacingOccurrences(of: "/", with: "--") }
    var precision: String { bits.map { "\($0)-bit" } ?? "Original precision" }
    var media: Bool { vision || audio }
    var inputs: String {
        if audio { return "Text, images, video frames and audio" }
        if vision { return "Text, images and video frames" }
        return "Text, documents and code"
    }
    var icon: String { audio ? "waveform" : vision ? "photo" : isCode ? "chevron.left.forwardslash.chevron.right" : "text.bubble" }
    var isCode: Bool { repo.localizedCaseInsensitiveContains("coder") }
    var cardURL: URL? {
        guard let revision, HubPreview.repoID(repo) != nil else { return nil }
        return URL(string: "https://huggingface.co/\(repo)/tree/\(revision)")
    }

    init(repo: String, revision: String?, license: String?, weights: Int64, download: Int64,
         config: [String: Any], files: Set<String>, template: Bool, vision: Bool, audio: Bool,
         issue: String? = nil) {
        self.repo = repo
        self.revision = revision
        self.license = license
        title = repo.split(separator: "/").last.map(String.init) ?? repo
        purpose = audio ? "Images and speech" : vision ? "Visual questions" : "Chat and documents"
        self.weights = weights
        self.download = download
        family = config["model_type"] as? String ?? ""
        let quant = config["quantization"] as? [String: Any]
        bits = quant?["bits"] as? Int
        self.vision = vision
        self.audio = audio
        hasTemplate = template || files.contains("chat_template.jinja") || files.contains("chat_template.json")
        hasTokenizer = !files.isDisjoint(with: ["tokenizer.json","tokenizer.model","tokenizer.tiktoken","spiece.model"]) ||
                       (files.contains("vocab.json") && files.contains("merges.txt"))
        let nested = config["text_config"] as? [String: Any] ?? [:]
        let c = nested.isEmpty ? config : nested
        let lengths = [config, c].flatMap { source in
            ["max_position_embeddings", "n_positions", "max_seq_len"].compactMap { key -> Int? in
                guard let number = source[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      let n = number as? Int, (1...16_777_216).contains(n) else { return nil }
                return n
            }
        }
        let declared = lengths.min() ?? 8192
        let textFamily = c["model_type"] as? String ?? family
        context = declared == 40960 && ["qwen3", "qwen3_moe"].contains(textFamily) ? 32768 : declared
        func value(_ field: String) -> Int64? {
            guard let number = c[field] as? Int, (1...65536).contains(number) else { return nil }
            return Int64(number)
        }
        let heads = value("num_attention_heads")
        let width = value("head_dim") ?? heads.flatMap { count in
            value("hidden_size").flatMap { $0 % count == 0 ? $0 / count : nil }
        }
        if let layers = value("num_hidden_layers"), let kv = value("num_key_value_heads") ?? heads,
           let width, width > 0, layers <= 1024, kv <= 1024, width <= 4096 {
            // Match Runtime/context_window.py. Reserve full-length cache even for sliding layers.
            let kinds = c["layer_types"] as? [String]
            let full = kinds.flatMap { $0.count == layers ? Int64($0.filter { $0 == "full_attention" }.count) : nil } ?? layers
            let globalWidth = max(width, min(value("global_head_dim") ?? width, 4096))
            let globalKV = max(kv, min(value("num_global_key_value_heads") ?? kv, 1024))
            let cells = (layers - full) * width * kv + full * globalWidth * globalKV
            cachePerToken = 4 * cells + 2 * layers * (value("hidden_size_per_layer_input") ?? 0)
        } else { cachePerToken = nil }
        if let issue { incompatible = issue }
        else if weights <= 0 { incompatible = "No usable safetensors weights." }
        else if config["model_file"] != nil { incompatible = "Custom model code is disabled." }
        else if let method = (config["quantization_config"] as? [String: Any])?["quant_method"] as? String,
                ["gptq","awq","bitsandbytes"].contains(method.lowercased()), quant == nil {
            incompatible = "Choose an MLX conversion of these weights."
        } else if !hasTokenizer { incompatible = "This model has no supported tokenizer files." }
        else { incompatible = nil }
    }

    static func hasChatTemplate(_ data: Data?) -> Bool {
        guard let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        if let template = json["chat_template"] as? String { return !template.isEmpty }
        return (json["chat_template"] as? [Any])?.isEmpty == false || (json["chat_template"] as? [String: Any])?.isEmpty == false
    }

    static func indexIssue(_ data: Data?, files: Set<String>) -> String? {
        guard files.contains("model.safetensors.index.json") else { return nil }
        guard let data, let index = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let map = index["weight_map"] as? [String: String], !map.isEmpty,
              map.values.allSatisfy({ !$0.contains("/") && $0.hasSuffix(".safetensors") && files.contains($0) }) else {
            return "The weight index is invalid or a shard is missing."
        }
        return nil
    }
}

struct PreviewError: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

enum HubPreview {
    static func repoID(_ input: String) -> String? {
        var name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("https://huggingface.co/") {
            name = String(name.dropFirst("https://huggingface.co/".count))
            if name.hasSuffix("/") { name.removeLast() }
        }
        guard name.count <= 192, !name.contains("--"), !name.contains(".."),
              name.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*$"#, options: .regularExpression) != nil
        else { return nil }
        return name
    }

    private final class HubOnly: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url?.scheme == "https" && request.url?.host == "huggingface.co" ? request : nil)
        }
    }

    static func read(_ session: URLSession, _ path: String, limit: Int = 4_194_304) async throws -> Data {
        guard let url = URL(string: "https://huggingface.co/" + path) else { throw PreviewError("Invalid model address.") }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw PreviewError("Can’t read this public repository. Check the name or choose a model that doesn’t require sign-in.")
        }
        guard response.expectedContentLength <= limit else { throw PreviewError("Model metadata is too large to inspect.") }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw PreviewError("Model metadata is too large to inspect.") }
            data.append(byte)
        }
        return data
    }

    static func publicSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config, delegate: HubOnly(), delegateQueue: nil)
    }

    static func lookup(_ input: String, mediaMap: [String: [String]]) async throws -> ModelManifest {
        guard let repo = repoID(input) else { throw PreviewError("Use owner/model or a public Hugging Face model URL.") }
        let session = publicSession()
        defer { session.invalidateAndCancel() }
        let data = try await read(session, "api/models/\(repo)?blobs=true")
        guard let metadata = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sha = metadata["sha"] as? String, sha.range(of: "^[a-f0-9]{40,64}$", options: .regularExpression) != nil,
              let siblings = metadata["siblings"] as? [[String: Any]] else {
            throw PreviewError("Hugging Face didn’t return complete model metadata.")
        }
        guard metadata["gated"] as? Bool == false, metadata["private"] as? Bool != true else {
            throw PreviewError("This model requires sign-in. Choose a public model or import an authorized local copy.")
        }
        let suffixes = [".json", ".safetensors", ".txt", ".model", ".tiktoken", ".jinja", ".md", "LICENSE"]
        var files = Set<String>(), weights: Int64 = 0, download: Int64 = 0
        for item in siblings {
            guard let name = item["rfilename"] as? String, !name.contains("/"), suffixes.contains(where: { name.hasSuffix($0) }) else { continue }
            guard let size = item["size"] as? Int64, size >= 0, size <= 10_000_000_000_000 - download else {
                throw PreviewError("Couldn’t confirm the file sizes.")
            }
            files.insert(name)
            download += size
            if name.hasSuffix(".safetensors") { weights += size }
        }
        guard weights > 0, files.contains("config.json") else {
            throw PreviewError("Choose a model with config.json and top-level safetensors weights. GGUF files aren’t supported.")
        }
        let base = "\(repo)/resolve/\(sha)/"
        let raw = try await read(session, base + "config.json")
        guard let model = try JSONSerialization.jsonObject(with: raw) as? [String: Any] else { throw PreviewError("Invalid model configuration.") }
        let token = files.contains("tokenizer_config.json") ? try await read(session, base + "tokenizer_config.json") : nil
        let idx = files.contains("model.safetensors.index.json") ? try await read(session, base + "model.safetensors.index.json", limit: 16_777_216) : nil
        let map = try idx.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let names = (map?["weight_map"] as? [String: String])?.keys.map { $0 } ?? []
        let modes = mediaMap[model["model_type"] as? String ?? ""] ?? []
        let processor = files.contains("processor_config.json") || files.contains("preprocessor_config.json")
        let vision = processor && modes.contains("image") && model["vision_config"] is [String: Any]
            && names.contains { $0.contains("vision") || $0.contains("visual") }
        let audio = processor && modes.contains("audio") && model["audio_config"] is [String: Any]
            && names.contains { $0.contains("audio_tower") || $0.contains("audio_encoder") }
        return ModelManifest(repo: repo, revision: sha, license: (metadata["cardData"] as? [String: Any])?["license"] as? String,
                             weights: weights, download: download, config: model, files: files,
                             template: ModelManifest.hasChatTemplate(token), vision: vision, audio: audio,
                             issue: ModelManifest.indexIssue(idx, files: files))
    }
}
