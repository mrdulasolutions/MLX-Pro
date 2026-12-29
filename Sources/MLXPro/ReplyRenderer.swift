import Combine
import Foundation

/// One renderer per visible reply. Its only input is an immutable snapshot of the
/// assistant's text. It cannot change a message, select a model or send a request.
@MainActor
final class ReplyRenderer: ObservableObject {
    @Published private(set) var blocks: [ReplyBlock] = []
    private var pending: String?
    private var worker: Task<Void, Never>?

    func display(_ source: String) {
        guard !source.isEmpty else {
            cancel()
            blocks = []
            return
        }
        pending = source
        guard worker == nil else { return }
        worker = Task {
            while let input = pending {
                pending = nil
                let result = await Task.detached(priority: .userInitiated) {
                    ReplyMarkdown.parse(input)
                }.value
                guard !Task.isCancelled else { return }
                blocks = result
                // Parse the latest prefix at the next refresh. A single token
                // can split a grapheme, a table row or a Markdown delimiter.
                do { try await Task.sleep(for: .milliseconds(75)) }
                catch { return }
            }
            worker = nil
        }
    }

    func cancel() {
        worker?.cancel()
        worker = nil
        pending = nil
    }
}
