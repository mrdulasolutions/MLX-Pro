import Foundation

/// The library and the confirmation both refer to the same on-disk run.
/// No path is constructed from an editable training set name.
struct SavedAddOn: Identifiable, Equatable {
    var id: String { url.path }
    let url: URL
    let base: String
    var bytes: Int64 { weights.size }

    private struct Stamp: Equatable {
        let volume: UInt64
        let file: UInt64
        let size: Int64
        let modified: Date

        init(_ url: URL, type: FileAttributeType) throws {
            let a = try FileManager.default.attributesOfItem(atPath: url.path)
            guard a[.type] as? FileAttributeType == type,
                  (a[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
                  let volume = a[.systemNumber] as? NSNumber, let file = a[.systemFileNumber] as? NSNumber,
                  let size = a[.size] as? NSNumber, let modified = a[.modificationDate] as? Date else {
                throw ChatFailure("Choose an add-on saved on this Mac. Links and shared folders can’t be removed here.")
            }
            self.volume = volume.uint64Value
            self.file = file.uint64Value
            self.size = size.int64Value
            self.modified = modified
        }
    }

    private let folder: Stamp
    private let weights: Stamp
    private let metadata: Stamp
    private let config: Stamp
    private let metadataName: String

    init(_ url: URL, root: URL) throws {
        let parent = root.appendingPathComponent("Adapters", isDirectory: true)
        guard url.isFileURL, url.deletingLastPathComponent().path == parent.path,
              url.standardizedFileURL.path == url.path, !url.lastPathComponent.hasPrefix(".") else {
            throw ChatFailure("Only saved add-ons in this app’s Adapters folder can be removed.")
        }
        _ = try Stamp(root, type: .typeDirectory)
        _ = try Stamp(parent, type: .typeDirectory)
        folder = try Stamp(url, type: .typeDirectory)
        weights = try Stamp(url.appendingPathComponent("adapters.safetensors"), type: .typeRegular)
        config = try Stamp(url.appendingPathComponent("adapter_config.json"), type: .typeRegular)
        metadataName = FileManager.default.fileExists(atPath: url.appendingPathComponent("mlx-pro.json").path)
            ? "mlx-pro.json" : "brasswing.json"
        let source = url.appendingPathComponent(metadataName)
        metadata = try Stamp(source, type: .typeRegular)
        struct Info: Decodable { let base: String }
        guard metadata.size <= 1_048_576,
              let info = try? JSONDecoder().decode(Info.self, from: Data(contentsOf: source)),
              info.base.hasPrefix("/"), info.base != url.path else {
            throw ChatFailure("This add-on has no valid record of its original model.")
        }
        self.url = url
        base = info.base
    }

    func validateRemoval(root: URL) throws {
        guard try SavedAddOn(url, root: root) == self else {
            throw ChatFailure("The add-on changed. Refresh Models and choose it again.")
        }
        let expected = [metadataName, "adapters.safetensors", "adapter_config.json", ".DS_Store"]
        for name in try FileManager.default.contentsOfDirectory(atPath: url.path) {
            guard expected.contains(name) || name.range(of: #"^[0-9]{7}_adapters\.safetensors$"#, options: .regularExpression) != nil else {
                throw ChatFailure("This folder has extra files. Use Show in Finder to check them before deleting this add-on.")
            }
            _ = try Stamp(url.appendingPathComponent(name), type: .typeRegular)
        }
    }

    static func trash(_ url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }
}

extension Workspace {
    func addOnModelName(_ addOn: SavedAddOn) -> String {
        guard let base = models.first(where: { $0.id == addOn.base }) else {
            return URL(fileURLWithPath: addOn.base).lastPathComponent + " · Original unavailable"
        }
        return "\(base.title) · \(base.precision)"
    }

    func removalBlock(_ addOn: SavedAddOn) -> String? {
        if trainingLocked { return "Wait for Training to finish." }
        if adapter == addOn.id {
            if online || job == .local { return "Stop the server before deleting this add-on." }
            if !idle { return "Wait for the current task to finish." }
            if chatBusy { return "Wait for Chat to finish." }
            if saveFailed { return "Save your chat before deleting this add-on." }
        }
        return nil
    }

    func removeAddOn(_ addOn: SavedAddOn, trash: (URL) throws -> Void = SavedAddOn.trash) throws {
        if let reason = removalBlock(addOn) { throw ChatFailure(reason) }
        guard savedAddOns.contains(addOn) else {
            throw ChatFailure("This add-on is no longer in the library. Refresh Models and choose it again.")
        }
        try addOn.validateRemoval(root: studio.root)
        try trash(addOn.url)

        // Keep savedRuns as a historical list. Other runs retain their numbers,
        // and putting this exact folder back restores its label and chat links.
        if adapter == addOn.id { switchToOriginalKeepingDraft() }
        studio.failedRuns.remove(addOn.id)
        if studio.result?.path == addOn.id {
            studio.result = nil
            studio.comparison = .init()
        }
        if completed?.path == addOn.id {
            completed = nil
            studio.lastCount = nil
            studio.lastSet = ""
            loss = []
            validation = nil
        }
        reloadAdapters()
        removedAddOnName = studio.versionTitle(addOn.url)
    }
}
