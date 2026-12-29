import SwiftUI

struct RunQuality: Decodable {
    let examples: Int?
    let validationExamples: Int?
    let replyChecks: Int?
    let replyCheckVersion: Int?
    let originalLoss: Double?
    let selectedLoss: Double?
    let selectedStep: Int?
    let steps: Int?

    static func load(_ url: URL) -> Self? {
        guard let bytes = try? Data(contentsOf: url.appendingPathComponent("mlx-pro.json")) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: bytes)
    }
}

struct RunQualityView: View {
    let url: URL
    var body: some View {
        let run = RunQuality.load(url)
        VStack(alignment: .leading, spacing: 7) {
            if let run, let checked = run.replyChecks {
                Label("\(checked) replies checked for empty or repeating text", systemImage: "checkmark.circle")
                if let before = run.originalLoss, let after = run.selectedLoss {
                    Text("Test questions · \(run.validationExamples ?? 0)    Best step · \(run.selectedStep ?? 0) of \(run.steps ?? 0)")
                        .fontWeight(.medium)
                    Text("Test loss fell from \(before, specifier: "%.3f") to \(after, specifier: "%.3f"). The model got closer to your sample answers. Check the facts too.")
                } else {
                    Text("No separate test examples. We don’t know if the answers improved.")
                }
            } else {
                Label("Older add-on. It hasn’t passed the new reply checks. Compare answers before using it.",
                      systemImage: "exclamationmark.triangle")
            }
        }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

struct RepeatingReply: View {
    @State private var show = false
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("This reply kept repeating.", systemImage: "exclamationmark.triangle").font(.headline)
            Text("Chat will leave this question and reply out of the next message.").font(.callout).foregroundStyle(.secondary)
            DisclosureGroup("Show stopped reply", isExpanded: $show) {
                Text(verbatim: text).textSelection(.enabled)
            }
        }.fixedSize(horizontal: false, vertical: true)
    }
}

extension Workspace {
    func retryWithOriginal() {
        guard idle, !chatBusy, !saveFailed, !adapter.isEmpty, !viewOnly else { return }
        keepLastQuestionIfNeeded()
        switchToOriginalKeepingDraft()
    }

    func switchToOriginalKeepingDraft() {
        let draft = prompt, attachments = filesToSend, project = draftProject
        adapter = "" // Starts a fresh chat, leaving the old one in History.
        draftProject = project
        prompt = draft
        filesToSend = attachments
    }
}
