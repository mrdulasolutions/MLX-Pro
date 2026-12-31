import SwiftUI

struct ChatContextDetails: View {
    @EnvironmentObject private var d: Workspace

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Chat space").font(.headline)
            Text(d.model?.title ?? "Selected model").foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow { Text("Total space"); Text("\(d.chatWindow.formatted()) tokens").bold() }
                GridRow { Text("Set aside for a reply"); Text(d.limit.formatted()) }
                GridRow { Text("Room for your chat"); Text(max(0, d.chatWindow - d.limit).formatted()) }
                if let used = d.lastPromptTokens {
                    GridRow { Text("Last prompt"); Text(used.formatted()) }
                }
            }.monospacedDigit()
            Divider()
            Text("A token is a small piece of text. Messages, files, tool details and the reply all share this space.")
            if d.usesMedia && (d.hasMedia || d.filesToSend.contains { $0.kind != .document }) {
                Text("Pictures, video and sound need extra memory. Start a new text chat for more room.")
            } else if d.job == .cluster {
                Text("The Mac with the least room sets the limit for this cluster.")
            } else {
                Text("MLX Pro estimates the limit from the model and this Mac’s memory. Long chats can take more time.")
            }
            Text(d.hasMedia || d.filesToSend.contains(where: { $0.kind != .document })
                ? "You can add up to 24 KB of text with pictures, video or sound."
                : "You can add up to \(d.documentBudget / 1000) KB of text. Chat looks for matching parts in long files.")
                .foregroundStyle(.secondary)
        }.font(.callout).foregroundStyle(.primary).lineLimit(nil).padding(18)
            .frame(width: 336, alignment: .leading).fixedSize(horizontal: false, vertical: true)
    }
}
