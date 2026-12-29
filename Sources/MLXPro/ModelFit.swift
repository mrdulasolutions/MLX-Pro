import Foundation
import Metal

enum ModelCatalog {
    @MainActor static let entries: [ModelManifest] = {
        guard let data = try? Data(contentsOf: Workspace.runtime.appendingPathComponent("catalog.json")) else { return [] }
        return (try? JSONDecoder().decode([ModelManifest].self, from: data)) ?? []
    }()
    @MainActor static let mediaMap: [String: [String]] = {
        guard let data = try? Data(contentsOf: Workspace.runtime.appendingPathComponent("media.json")) else { return [:] }
        return (try? JSONDecoder().decode([String: [String]].self, from: data)) ?? [:]
    }()

    // These exact conversions have completed local Chat integration tests.
    static let tested: Set<String> = [
        "73e3e38d981303bc594367cd910ea6eb48349da8", "69cb5195f414ceb6398c5581254673d2c6c8d0d8",
        "238767527555cb75a05732a84dff5d6ba0dd6809", "18dc72abf3b2337f9123cfd6eeeb58dfa7947066"
    ]
    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
    static func memory(_ bytes: Int64) -> String {
        String(format: "%.1f GB", Double(bytes) / Double(MacCapacity.gib))
    }
}

struct MacCapacity {
    // Keep the pinned MLX LM aliases shared by catalog checks and the text server.
    static func textEngine(_ family: String) -> String {
        let aliases = ["mistral": "llama", "qwen2_5_vl": "qwen2_vl", "phi-msft": "phixtral",
                       "falcon_mamba": "mamba", "minimax_m2": "minimax", "llava": "mistral3",
                       "joyai_llm_flash": "deepseek_v3", "kimi_k2": "deepseek_v3", "iquestcoder": "llama",
                       "xverse": "llama", "gemma4_unified": "gemma4", "deepseek_v41_text": "deepseek_v41"]
        return aliases[family] ?? family
    }
    static let gib: Int64 = 1 << 30
    static let diskReserve: Int64 = 2_000_000_000
    let chip: String
    let physical: Int64
    let metal: Int64?
    let free: Int64?
    let textEngines: Set<String>?
    let mediaEngines: Set<String>?
    var budget: Int64 {
        // Leave headroom for macOS and other apps. Metal reports a recommendation, not free RAM.
        max(0, min(physical - 3 * Self.gib, physical / 5 * 4, metal ?? physical))
    }

    static let chatBudget: Int64 = {
        guard let device = MTLCreateSystemDefaultDevice() else { return 0 }
        let memory = Int64(ProcessInfo.processInfo.physicalMemory)
        return min(memory - 3 * gib, memory / 5 * 4, Int64(clamping: device.recommendedMaxWorkingSetSize))
    }()

    static func chatWindow(_ model: ModelManifest, hasEncoders: Bool, budget: Int64 = chatBudget) -> Int {
        guard let cost = model.cachePerToken, cost > 0, model.weights > 0 else { return min(model.context, 8192) }
        let scratch = max(gib, model.weights / 8) + (hasEncoders ? 3 * gib / 2 : 0)
        let room = budget * 85 / 100 - model.weights - scratch
        return min(model.context, max(8192, Int(room / cost / 1024) * 1024))
    }

    @MainActor static func read(_ d: Workspace) -> Self {
        let path = Workspace.root.appendingPathComponent("Models")
        let attrs = try? FileManager.default.attributesOfFileSystem(forPath: path.path)
        let device = MTLCreateSystemDefaultDevice()
        func engines(_ root: URL, _ package: String) -> Set<String> {
            let folder = root.appendingPathComponent("lib/python3.12/site-packages/\(package)/models")
            return Set(Workspace.files(folder).compactMap {
                if $0.pathExtension == "py" { return $0.deletingPathExtension().lastPathComponent }
                if $0.hasDirectoryPath { return $0.lastPathComponent }
                return nil
            })
        }
        return MacCapacity(chip: Workspace.machine, physical: Int64(ProcessInfo.processInfo.physicalMemory),
                           metal: device.map { Int64(clamping: $0.recommendedMaxWorkingSetSize) },
                           free: (attrs?[.systemFreeSize] as? NSNumber)?.int64Value,
                           textEngines: d.installed ? engines(Workspace.root.appendingPathComponent("Engine-0.33"), "mlx_lm") : nil,
                           mediaEngines: d.mediaInstalled ? engines(Workspace.mediaRoot, "mlx_vlm") : nil)
    }
}

enum FitGrade: String {
    case fits = "Fits", tight = "Tight fit", large = "Too large", disk = "Low storage"
    case incompatible = "Unsupported", unknown = "Unverified", noGPU = "No Metal"
    var icon: String {
        switch self {
        case .fits: "checkmark.circle.fill"
        case .unknown: "questionmark.circle"
        case .tight: "exclamationmark.triangle.fill"
        default: "xmark.circle"
        }
    }
}

struct ModelFit {
    let grade: FitGrade
    let support: String
    let reason: String
    let ram: Int64
    let context: Int
    let disk: Int64
    let needsSetup: Bool
    let knownEngine: Bool
    var blocked: Bool { [.disk, .incompatible, .noGPU].contains(grade) }
    var needsReview: Bool { !blocked && grade != .fits }

    func compatibility(_ m: ModelManifest) -> String {
        if grade == .incompatible || grade == .noGPU { return "Incompatible · \(support)" }
        if needsSetup { return support }
        if !knownEngine || !m.hasTemplate || grade == .unknown { return "Experimental · \(support)" }
        if ModelCatalog.tested.contains(m.revision ?? "") { return "Verified in MLX Pro" }
        if m.bits == nil && !m.repo.hasPrefix("mlx-community/") { return "Experimental · Check weight format" }
        return "Compatible · \(m.media ? "MLX-VLM" : "MLX LM")"
    }

    init(_ model: ModelManifest, mac: MacCapacity, local: Bool, partial: Int64 = 0) {
        context = min(4096, model.context)
        let cache = (model.cachePerToken ?? 262144) * Int64(context)
        let scratch = max(MacCapacity.gib, model.weights / 8)
        ram = model.weights + cache + scratch + (model.media ? 3 * MacCapacity.gib / 2 : 0)
        disk = local ? 0 : max(0, model.download - partial)
        let engine = model.media ? mac.mediaEngines : mac.textEngines
        let type = model.media ? model.family : MacCapacity.textEngine(model.family)
        let label = model.media ? "MLX-VLM" : "MLX LM"
        needsSetup = mac.textEngines == nil || engine == nil
        let tested = ModelCatalog.tested.contains(model.revision ?? "")
        knownEngine = engine?.contains(type) == true
        if let issue = model.incompatible {
            grade = .incompatible; support = "Can’t open in MLX Pro"; reason = issue
            return
        }
        if mac.metal == nil {
            grade = .noGPU; support = "Metal unavailable"; reason = "MLX Pro needs an Apple silicon Mac with a Metal device."
            return
        }
        if !model.hasTemplate { support = "Chat template missing" }
        else if needsSetup { support = "\(label) setup needed" }
        else if !knownEngine { support = "Unknown \(label) family" }
        else if tested { support = "Tested in MLX Pro" }
        else { support = "\(label) family supported" }
        if !local, let free = mac.free, free < disk + MacCapacity.diskReserve {
            grade = .disk
            reason = "Free \(ModelCatalog.size(disk + MacCapacity.diskReserve - free)) more. Downloads leave 2 GB of free space."
        } else if ram > mac.budget {
            grade = .large
            reason = "Exceeds this Mac’s estimated model budget. Try a smaller model or use a compatible cluster."
        } else if !model.hasTemplate || (engine != nil && !knownEngine) || model.cachePerToken == nil || (!local && mac.free == nil) {
            grade = .unknown
            if !model.hasTemplate { reason = "No chat template found. Chat may fail even if the weights fit." }
            else if !local && mac.free == nil { reason = "Free disk space couldn’t be measured. The downloader will check again." }
            else if model.cachePerToken == nil { reason = "Incomplete attention settings. Memory use is uncertain." }
            else { reason = "Couldn’t match this architecture to the installed engine. Loading may fail." }
        } else if ram > mac.budget * 85 / 100 {
            grade = .tight
            reason = "Near the memory budget. Close other apps and keep chats short."
        } else {
            grade = .fits
            if needsSetup { reason = "Estimated to fit after installing the required engine." }
            else if tested { reason = "This model revision has completed a Chat test in MLX Pro." }
            else { reason = "The engine supports this model family. This revision hasn’t been run in MLX Pro." }
        }
    }
}

struct ModelOption: Identifiable {
    let manifest: ModelManifest
    let local: Model?
    let installed: Bool
    let fit: ModelFit
    var id: String { manifest.id }
    @MainActor init(_ item: ModelManifest, mac: MacCapacity, models: [Model], folder: Model? = nil) {
        let dir = Workspace.root.appendingPathComponent("Models")
        let match = models.first { m in
            if let folder { return m.id == folder.id }
            return m.id == dir.appendingPathComponent(item.key).path ||
                   (m.key == item.key && m.manifest.revision != nil && m.manifest.revision == item.revision)
        }
        local = match ?? folder
        installed = match != nil
        var manifest = local?.manifest ?? item
        if local != nil && folder == nil {
            manifest.repo = item.repo
            manifest.title = item.title
            manifest.purpose = item.purpose
            if item.revision == manifest.revision { manifest.license = item.license }
        }
        self.manifest = manifest
        var partial: Int64 = 0
        if local == nil, let revision = item.revision {
            let staging = dir.appendingPathComponent(".\(item.key).\(revision).partial")
            if FileManager.default.fileExists(atPath: staging.path) {
                let files = Workspace.files(staging) + Workspace.files(staging.appendingPathComponent(".cache/huggingface/download"))
                for file in files where file.pathExtension == "incomplete" || !file.lastPathComponent.hasPrefix(".") && file.deletingLastPathComponent().path == staging.path {
                    if let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true {
                        partial += Int64(values.fileSize ?? 0)
                    }
                }
            }
        }
        fit = ModelFit(manifest, mac: mac, local: local != nil, partial: partial)
    }
}
