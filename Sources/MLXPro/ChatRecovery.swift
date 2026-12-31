import SwiftUI

extension Workspace {
    // Always keep the full transcript in History. Drop the whole failed pair
    // from inference, including its files, so roles and media stay aligned.
    var promptTurns: [Turn] {
        var result = [Turn]()
        for turn in turns {
            if turn.repeating {
                if result.last?.role == "user" { result.removeLast() }
            } else {
                result.append(turn)
            }
        }
        return result
    }

    // Both the local/cluster text stream and the media worker pass through here.
    // The caller cancels just this generation, never the shared server.
    func appendReply(_ part: String) -> Bool {
        guard streaming, let index = turns.indices.last, turns[index].role == "assistant",
              turns[index].stoppedLoop != true else { return false }
        turns[index].text += part
        guard TextQuality.replyLoops(turns[index].text) else { return true }
        turns[index].stoppedLoop = true
        if !adapter.isEmpty { studio.failedRuns.insert(adapter) }
        return false
    }

    // A short fact may be correct for more than one question. Keep the
    // stronger three-question threshold for short answers.
    var sameAnswerAgain: Bool {
        guard !streaming, turns.count >= 4, let last = turns.last,
              ChatContinuity.plain(last), !last.repeating else { return false }
        let prompt = turns[turns.count - 2]
        guard !ChatContinuity.canCopy(prompt.text) else { return false }
        func normalized(_ text: String) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let answer = normalized(last.text)
        guard !answer.isEmpty else { return false }
        if answer.count >= 48 {
            return ChatContinuity.copiedLastAnswer(turns)
        }
        let count = 3
        guard turns.count >= 2 * count else { return false }
        var questions = Set<String>()
        for offset in 0..<count {
            let i = turns.count - 1 - 2 * offset
            let reply = turns[i], request = turns[i - 1]
            guard request.role == "user", ChatContinuity.plain(reply),
                  normalized(reply.text) == answer else { return false }
            questions.insert(normalized(request.text).lowercased())
        }
        return questions.count == count
    }

    func keepLastQuestionIfNeeded() {
        guard prompt.isEmpty, filesToSend.isEmpty, turns.count >= 2,
              turns.last?.repeating == true || sameAnswerAgain else { return }
        let request = turns[turns.count - 2]
        guard request.role == "user" else { return }
        prompt = request.text
        filesToSend = request.files
        if filesToSend.isEmpty {
            // A follow-up often refers to a file several messages back.
            // Also recover documents from chats saved before source links.
            let sources = turns.last?.documentReply ?? ChatPrompt(Array(turns.dropLast())).document
            if let files = sources?.files(in: turns), files.count <= 6 { filesToSend = files }
        }
    }

    func openFreshDraft() {
        guard !chatBusy, !viewOnly, !saveFailed, prompt.isEmpty, filesToSend.isEmpty,
              turns.last?.repeating == true || sameAnswerAgain else { return }
        keepLastQuestionIfNeeded()
        let question = prompt, files = filesToSend
        newChat(in: draftProject)
        prompt = question
        filesToSend = files
    }
}

struct ChatRecovery: View {
    @EnvironmentObject private var d: Workspace
    @State private var confirm = false

    var body: some View {
        let blocked = !d.adapter.isEmpty && d.studio.failedRuns.contains(d.adapter)
        let stuck = d.turns.last?.repeating == true
        if blocked || stuck || d.sameAnswerAgain {
            VStack(alignment: .leading, spacing: 6) {
                if blocked {
                    Label("This add-on failed a reply check.", systemImage: "exclamationmark.triangle")
                    Text("Switch to the original model. Your chat stays in History and your draft is safe.")
                        .foregroundStyle(.secondary)
                } else if !stuck {
                    Label("The model gave the same answer again.", systemImage: "arrow.triangle.2.circlepath")
                }
                HStack {
                    if !blocked && d.prompt.isEmpty && d.filesToSend.isEmpty {
                        Button("New Chat with This Question") { d.openFreshDraft() }
                            .help("Copy this question and its files into a new chat. Nothing is sent.")
                    } else if !blocked {
                        Text("Your draft is here. You can also start a new chat.").foregroundStyle(.secondary)
                    }
                    if !d.adapter.isEmpty {
                        Button(d.online ? "Stop Server…" : "Use Original Model") {
                            if d.online { confirm = true } else { d.retryWithOriginal() }
                        }.disabled(!d.online && !d.idle)
                        .confirmationDialog("Stop the server for everyone?", isPresented: $confirm, titleVisibility: .visible) {
                            Button("Stop Server") { d.stop() }
                            Button("Cancel", role: .cancel) {}
                        } message: { Text("This ends running requests. Then choose Use Original Model to start a new chat.") }
                    }
                }.disabled(d.saveFailed)
            }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
