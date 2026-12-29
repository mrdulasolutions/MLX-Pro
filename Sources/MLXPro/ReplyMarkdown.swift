import Foundation

/// A display-only representation. The transcript and the API always use the original string.
struct ReplyBlock: Equatable, Sendable {
    struct Table: Equatable, Sendable {
        let columns: [PresentationIntent.TableColumn]
        var rows: [[AttributedString]] = []
    }

    enum Content: Equatable, Sendable {
        case prose(AttributedString, heading: Int?)
        case code(language: String?, source: String)
        case rule
        case table(Table)
    }

    var content: Content
    var quoted = false
    var depth = 0
    var marker: String?
}

enum ReplyMarkdown {
    static func parse(_ source: String) -> [ReplyBlock] {
        func literal() -> [ReplyBlock] {
            [ReplyBlock(content: .prose(AttributedString(source), heading: nil))]
        }

        // Place bounds on untrusted output. Very large or malformed replies remain readable.
        guard source.utf8.count <= 256 * 1024 else { return literal() }
        // Keep Markdown syntax inside a structured answer literal. Validation
        // never reserializes JSON, so precision, key order and spacing survive.
        if let first = source.first(where: { !$0.isWhitespace }), first == "{" || first == "[",
           (try? JSONSerialization.jsonObject(with: Data(source.utf8))) != nil {
            return [ReplyBlock(content: .code(language: "json", source: source))]
        }
        guard let parsed = try? AttributedString(markdown: displaySource(source), options: .init(
                allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .throwError
              )) else { return literal() }

        var blocks: [ReplyBlock] = []
        var seenItems = Set<Int>()
        var tableID: Int?
        var table = ReplyBlock.Table(columns: [])
        var tableContext: [PresentationIntent.IntentType] = []

        func append(_ content: ReplyBlock.Content, _ context: [PresentationIntent.IntentType]) {
            var block = ReplyBlock(content: content)
            for component in context {
                switch component.kind {
                case .blockQuote:
                    block.quoted = true
                case .orderedList, .unorderedList:
                    block.depth += 1
                    if component.kind == .unorderedList && block.depth == 1 && block.marker != nil {
                        block.marker = "•"
                    }
                case .listItem(let number) where block.depth == 0:
                    if seenItems.insert(component.identity).inserted { block.marker = "\(number)." }
                default: break
                }
            }
            blocks.append(block)
        }
        func finishTable() {
            if tableID != nil { append(.table(table), tableContext) }
            tableID = nil
        }

        // Foundation groups all inline runs belonging to a paragraph or cell under one intent.
        for (intent, range) in parsed.runs[\.presentationIntent] {
            guard blocks.count < 1024 else { return literal() }
            let context = intent?.components ?? []
            let fragment = parsed[range]
            if case .tableCell(let column) = context.first?.kind,
               let owner = context.first(where: { if case .table = $0.kind { return true }; return false }),
               case .table(let columns) = owner.kind {
                guard columns.indices.contains(column), columns.count <= 32 else { return literal() }
                if owner.identity != tableID {
                    finishTable()
                    tableID = owner.identity
                    tableContext = context
                    table = ReplyBlock.Table(columns: columns)
                }
                var row = 0
                for component in context {
                    if case .tableRow(let index) = component.kind { row = index }
                }
                guard row >= 0, (row + 1) * columns.count <= 2048 else { return literal() }
                while table.rows.count <= row {
                    table.rows.append(Array(repeating: AttributedString(), count: columns.count))
                }
                table.rows[row][column] = inline(fragment)
                continue
            }
            finishTable()
            switch context.first?.kind {
            case .codeBlock(let language):
                var code = String(fragment.characters)
                // CommonMark supplies a final line ending even for an unfinished fence.
                if code.last == "\n" { code.removeLast() }
                append(.code(language: language?.split(whereSeparator: \.isWhitespace).first.map(String.init),
                             source: code), context)
            case .header(let level):
                append(.prose(inline(fragment), heading: level), context)
            case .thematicBreak:
                append(.rule, context)
            default:
                append(.prose(inline(fragment), heading: nil), context)
            }
        }
        finishTable()
        return blocks.isEmpty ? literal() : blocks
    }

    /// Some models wrap the entire answer in an md or markdown fence. Strip only that
    /// wrapper, even while it is being streamed. Keep any nested code samples intact.
    private static func displaySource(_ source: String) -> String {
        let start = source.drop(while: \.isWhitespace)
        guard let character = start.first, character == "`" || character == "~",
              let newline = start.firstIndex(where: \.isNewline) else { return source }
        let opener = start[..<newline]
        let fence = opener.prefix { $0 == character }
        let language = opener.dropFirst(fence.count).trimmingCharacters(in: .whitespaces).lowercased()
        guard fence.count >= 3, language == "markdown" || language == "md" else { return source }

        let body = start[start.index(after: newline)...]
        var innerFence: Substring?
        for line in body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let content = line.drop(while: \.isWhitespace)
            guard let first = content.first, first == "`" || first == "~" else { continue }
            let delimiter = content.prefix { $0 == first }
            guard delimiter.count >= 3 else { continue }
            let closes = content.dropFirst(delimiter.count).allSatisfy(\.isWhitespace)
            if let inner = innerFence {
                if closes && delimiter.hasPrefix(inner) { innerFence = nil }
            } else if closes && delimiter.hasPrefix(fence) {
                // A standalone Markdown example followed by prose is a real code block.
                guard body[line.endIndex...].allSatisfy(\.isWhitespace) else { return source }
                return String(body[..<line.startIndex])
            } else {
                innerFence = delimiter
            }
        }
        return String(body)
    }

    /// Copy only safe inline formatting. No HTML interpretation, image fetching or custom URL schemes.
    private static func inline(_ fragment: AttributedSubstring) -> AttributedString {
        var text = AttributedString()
        for run in fragment.runs {
            let flags = run.inlinePresentationIntent ?? []
            let lineBreak = flags.contains(.softBreak) || flags.contains(.lineBreak)
            var span = AttributedString(lineBreak ? "\n" : String(fragment[run.range].characters))
            let styles = flags.intersection([.stronglyEmphasized, .emphasized, .code, .strikethrough])
            if !styles.isEmpty { span.inlinePresentationIntent = styles }
            if let url = run.link, let scheme = url.scheme?.lowercased(),
               ["http", "https"].contains(scheme), url.host?.isEmpty == false,
               url.user == nil, url.password == nil {
                span.link = url
            }
            text.append(span)
        }
        return text
    }
}
