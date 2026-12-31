import AppKit
import CoreText
import UniformTypeIdentifiers

/// A snapshot of one conversation, independent of what is visible or loaded.
/// Only message text and display metadata go into the PDF. The exporter never
/// reads original documents, media bytes, tool arguments or prompt context.
struct ChatPDF: Sendable {
    let title: String
    let model: String
    let updated: Date
    let messages: [Message]

    struct Message: Sendable {
        let speaker: String
        let isUser: Bool
        let markdown: Bool
        let text: String
        var notes = [String]()
        var sources = [String]()
        var attempts = [(String, String)]()
    }

    init(title: String, model: String, updated: Date, turns: [Turn]) {
        self.title = title.isEmpty ? "Conversation" : title
        self.model = model
        self.updated = updated
        var filenames = [UUID: String]()
        var output = [Message]()
        for turn in turns {
            for file in turn.files { filenames[file.id] = file.name }
            let user = turn.role == "user"
            let doc = turn.documentReply
            let clock = turn.toolActivity?.first?.localClock == true
            let source = doc?.isExcerpt == true
            let speaker = user ? "You" : source ? "MLX Pro · From your files" : clock ? "MLX Pro · This Mac" : turn.replyModel ?? model
            var entry = Message(speaker: speaker, isUser: user, markdown: !user && !source && !turn.repeating, text: turn.text)
            for file in turn.files { entry.notes.append("Attachment · \(file.name) · \(file.detail)") }
            for tool in turn.toolActivity ?? [] {
                entry.notes.append("Tool · \(tool.name) · \(tool.state.rawValue.capitalized)")
            }
            if turn.toolActivity?.isEmpty != false {
                for tool in turn.toolUses ?? [] { entry.notes.append("Tool · \(tool)") }
                if let connections = turn.offeredConnections, !connections.isEmpty {
                    entry.notes.append("No tools used · " + connections.joined(separator: ", "))
                }
            }
            if turn.hitReplyLimit { entry.notes.append("Reply limit reached") }
            if turn.repeating { entry.notes.append("Stopped because the answer repeated") }
            if let warning = doc?.warning { entry.notes.append(warning) }
            if let first = turn.firstAttempt { entry.attempts.append(("First attempt", first)) }
            if let original = doc?.original { entry.attempts.append(("Original model reply", original)) }
            if let group = doc?.collectionName { entry.sources.append("Knowledge · " + group) }
            for (index, hit) in (doc?.matches ?? []).enumerated() {
                entry.sources.append("[\(index + 1)] " + hit.label)
            }
            if let doc {
                for id in doc.fileIDs {
                    guard let name = filenames[id] else { continue }
                    let pages = Set((doc.passages ?? []).filter { $0.fileID == id }.compactMap(\.page)).sorted()
                    let label = pages.count == 1 ? "Page" : "Pages"
                    let suffix = pages.isEmpty ? "" : " · \(label) " + pages.map(String.init).joined(separator: ", ")
                    entry.sources.append("Source · " + name + suffix)
                }
            }
            output.append(entry)
        }
        messages = output
    }

    var filename: String {
        let parts = title.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters))
        let safe = parts.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        var name = ""
        for c in safe.prefix(90) {
            if name.utf8.count + c.utf8.count > 180 { break }
            name.append(c)
        }
        return (name.isEmpty ? "Conversation" : name) + ".pdf"
    }

    func data() throws -> Data {
        guard !messages.isEmpty else { throw ChatFailure("There are no messages to export.") }
        let bytes = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let info = [kCGPDFContextTitle as String: title, kCGPDFContextCreator as String: "MLX Pro"]
        guard let consumer = CGDataConsumer(data: bytes),
              let context = CGContext(consumer: consumer, mediaBox: &page, info as CFDictionary) else {
            throw ChatFailure("Couldn’t create the PDF.")
        }
        let writer = TranscriptPages(context)
        writer.render(self)
        context.closePDF()
        guard bytes.length > 0 else { throw ChatFailure("The PDF was empty.") }
        return bytes as Data
    }

    func write(to destination: URL) throws {
        guard destination.isFileURL, destination.pathExtension.lowercased() == "pdf" else {
            throw ChatFailure("Choose a PDF file on this Mac.")
        }
        let data = try data()
        let fm = FileManager.default
        let dir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? fm.removeItem(at: dir) }
        let temp = dir.appendingPathComponent("Conversation.pdf")
        try data.write(to: temp, options: .withoutOverwriting)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
        guard rename(temp.path, destination.path) == 0 else {
            throw ChatFailure("Couldn’t save the PDF. Check the folder and try again.")
        }
    }
}

extension Workspace {
    func exportChatPDF(_ chat: ChatSummary? = nil) {
        guard !chatBusy, !exportingPDF else { return }
        let selected = chat ?? current
        let transcript: [Turn]
        if let chat, chat.id != activeChat {
            do {
                guard let archive else { throw ChatFailure("Chat history is unavailable.") }
                transcript = try archive.read(chat.id)
            } catch { problem = error.localizedDescription; return }
        } else { transcript = turns }
        guard !transcript.isEmpty else { return }
        let pdf = ChatPDF(title: selected?.title ?? "Conversation", model: selected?.modelName ?? model?.title ?? "Assistant",
                          updated: selected?.updated ?? .now, turns: transcript)
        let panel = NSSavePanel()
        panel.title = "Export Chat as PDF"
        panel.prompt = "Export"
        panel.message = "Save all \(pdf.messages.count) messages, earlier reply attempts and source names. Attached files stay separate."
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = pdf.filename
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportingPDF = true
        Task {
            defer { exportingPDF = false }
            do { try await Task.detached(priority: .userInitiated) { try pdf.write(to: url) }.value }
            catch { problem = "Couldn’t export this chat. " + error.localizedDescription }
        }
    }
}

/// Core Text keeps the transcript selectable, including wrapped code, long
/// identifiers and fallback fonts. Coordinates below measure from the top.
private final class TranscriptPages {
    private let ctx: CGContext
    private var y: CGFloat = 0
    private var number = 0
    private let left: CGFloat = 48, width: CGFloat = 516, bottom: CGFloat = 736
    private let ink = CGColor(red: 0.12, green: 0.14, blue: 0.17, alpha: 1)
    private let muted = CGColor(red: 0.32, green: 0.36, blue: 0.41, alpha: 1)
    private let accent = CGColor(red: 0.73, green: 0.23, blue: 0.04, alpha: 1)
    private let rule = CGColor(gray: 0.87, alpha: 1)
    private let light = CGColor(gray: 0.96, alpha: 1)

    init(_ ctx: CGContext) { self.ctx = ctx }

    private func string(_ text: String, size: CGFloat = 11, color: CGColor? = nil, bold: Bool = false,
                        mono: Bool = false, italic: Bool = false, strike: Bool = false) -> NSAttributedString {
        let weight: NSFont.Weight = bold ? .semibold : .regular
        var font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        if italic, let face = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(.italic), size: size) { font = face }
        var attributes: [NSAttributedString.Key: Any] = [.font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color ?? ink]
        if strike { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return NSAttributedString(string: text, attributes: attributes)
    }

    private func rich(_ text: AttributedString, size: CGFloat, bold: Bool = false) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for run in text.runs {
            let flags = run.inlinePresentationIntent ?? []
            let code = flags.contains(.code)
            let value = String(text[run.range].characters)
            out.append(string(value, size: code ? size * 0.93 : size, color: run.link == nil ? ink : accent,
                              bold: bold || flags.contains(.stronglyEmphasized), mono: code,
                              italic: flags.contains(.emphasized), strike: flags.contains(.strikethrough)))
            // Only export visible text. A hidden URL may contain a signed token.
        }
        return out
    }

    private func fill(_ x: CGFloat, _ top: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: CGColor) {
        ctx.setFillColor(color)
        ctx.fill(CGRect(x: x, y: 792 - top - h, width: w, height: h))
    }

    private func draw(_ line: CTLine, x: CGFloat, top: CGFloat) {
        var ascent: CGFloat = 0
        CTLineGetTypographicBounds(line, &ascent, nil, nil)
        ctx.textPosition = CGPoint(x: x, y: 792 - top - ascent)
        CTLineDraw(line, ctx)
    }

    private func page() {
        if number > 0 { ctx.endPDFPage() }
        number += 1
        ctx.beginPDFPage(nil)
        ctx.textMatrix = .identity
        fill(left, 30, 3, 12, accent)
        draw(CTLineCreateWithAttributedString(string("MLX Pro", size: 10, bold: true)), x: left + 10, top: 30)
        draw(CTLineCreateWithAttributedString(string("CHAT TRANSCRIPT", size: 9, color: muted)), x: left + 70, top: 31)
        fill(left, 751, width, 0.6, rule)
        draw(CTLineCreateWithAttributedString(string("MLX Pro", size: 9, color: muted)), x: left, top: 760)
        let label = CTLineCreateWithAttributedString(string("Page \(number)", size: 9, color: muted))
        draw(label, x: left + width - CGFloat(CTLineGetTypographicBounds(label, nil, nil, nil)), top: 760)
        y = 61
    }

    private func room(_ height: CGFloat) {
        if y + height > bottom { page() }
    }

    private func lines(_ text: NSAttributedString, width: CGFloat, body: (CTLine) -> Void) {
        let setter = CTTypesetterCreateWithAttributedString(text)
        var index = 0
        let source = text.string as NSString
        while index < text.length {
            var count = CTTypesetterSuggestLineBreak(setter, index, Double(width))
            if count <= 0 { count = source.rangeOfComposedCharacterSequence(at: index).length }
            body(CTTypesetterCreateLine(setter, CFRange(location: index, length: count)))
            index += count
        }
    }

    private func height(_ line: CTLine) -> CGFloat {
        var a: CGFloat = 0, d: CGFloat = 0
        CTLineGetTypographicBounds(line, &a, &d, nil)
        return max(13, ceil(a + d) + 3)
    }

    private func paragraph(_ text: NSAttributedString, indent: CGFloat = 0, shaded: Bool = false, quote: Bool = false) {
        let padding: CGFloat = shaded || quote ? 9 : 0
        lines(text, width: width - indent - 2 * padding) { line in
            let h = height(line)
            room(h)
            if shaded { fill(left + indent, y, width - indent, h, light) }
            if quote { fill(left + indent, y, 2, h, accent) }
            draw(line, x: left + indent + padding, top: y + 1)
            y += h
        }
        y += 5
    }

    private func table(_ table: ReplyBlock.Table) {
        let count = table.columns.count
        guard count > 0 else { return }
        if count > 6 {
            for (index, row) in table.rows.enumerated() {
                for cell in row { paragraph(rich(cell, size: 10, bold: index == 0), indent: 10) }
                room(6); fill(left, y, width, 0.6, rule); y += 6
            }
            return
        }
        let column = width / CGFloat(count)
        for (index, row) in table.rows.enumerated() {
            let cells = row.map { cell -> [CTLine] in
                var result = [CTLine]()
                lines(rich(cell, size: 10, bold: index == 0), width: column - 12) { result.append($0) }
                return result
            }
            let rows = cells.map(\.count).max() ?? 0
            for n in 0..<rows {
                let h = (cells.compactMap { $0.indices.contains(n) ? height($0[n]) : nil }.max() ?? 14) + 4
                room(h)
                if index.isMultiple(of: 2) { fill(left, y, width, h, light) }
                for (c, cell) in cells.enumerated() where cell.indices.contains(n) {
                    draw(cell[n], x: left + CGFloat(c) * column + 6, top: y + 3)
                }
                y += h
            }
        }
        y += 6
    }

    private func reply(_ text: String) {
        for block in ReplyMarkdown.parse(text) {
            let indent = CGFloat(min(6, block.depth)) * 12
            switch block.content {
            case .rule: room(8); fill(left, y, width, 0.6, rule); y += 8
            case .code(_, let source):
                paragraph(string(source, size: 9.5, mono: true), indent: indent, shaded: true)
            case .table(let value): table(value)
            case .prose(let value, let heading):
                if heading != nil { room(47) }
                let size: CGFloat = heading == nil ? 11.5 : (heading == 1 ? 16 : 13)
                let line = NSMutableAttributedString()
                if let marker = block.marker { line.append(string(marker + "  ", color: accent, bold: true)) }
                line.append(rich(value, size: size, bold: heading != nil))
                paragraph(line, indent: indent, quote: block.quoted)
            }
        }
    }

    func render(_ pdf: ChatPDF) {
        page()
        paragraph(string(pdf.title, size: 21, bold: true))
        let date = pdf.updated.formatted(date: .abbreviated, time: .shortened)
        paragraph(string("\(pdf.model)   ·   \(pdf.messages.count) messages   ·   Updated \(date)", size: 10, color: muted))
        for item in pdf.messages {
            room(76)
            y += 7
            fill(left, y, width, 0.6, rule)
            y += 12
            paragraph(string(item.speaker, size: 11, color: item.isUser ? accent : ink, bold: true))
            for note in item.notes { paragraph(string(note, size: 10, color: muted)) }
            if item.markdown { reply(item.text) }
            else { paragraph(string(item.text, size: 11.5)) }
            for source in item.sources { paragraph(string(source, size: 9.5, color: muted)) }
            for (label, text) in item.attempts {
                room(40)
                paragraph(string(label, size: 10, color: muted, bold: true))
                paragraph(string(text, size: 10, color: muted), quote: true)
            }
        }
        ctx.endPDFPage()
    }
}
