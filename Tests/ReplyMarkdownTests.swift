import Foundation

@main
struct ReplyMarkdownTests {
    @MainActor static func main() async throws {
        let output = """
        # A **title**

        First line
        Second *line* with **bold**, ~~old~~, `x_y` and [docs](https://example.org).

        3. Third
           - Nested
        4. Fourth

        > Quoted **answer**

        ---

        ```swift
        let x = "**literal**"
            print(x)
        ```

        | Left | Mid | Right |
        | :--- | :-: | ---: |
        | Hello | **there** | 42 |
        | | `a` | |

        Über café 💡 東京
        """
        let blocks = ReplyMarkdown.parse(output)
        expect(blocks.count == 10, "block count")
        guard case .prose(let title, 1) = blocks[0].content else { fatalError("missing header") }
        expect(String(title.characters) == "A title", "header text")
        guard case .prose(let prose, nil) = blocks[1].content else { fatalError("missing prose") }
        expect(String(prose.characters) == "First line\nSecond line with bold, old, x_y and docs.", "line breaks")
        for flag: InlinePresentationIntent in [.code, .emphasized, .stronglyEmphasized, .strikethrough] {
            expect(prose.runs.contains { $0.inlinePresentationIntent?.contains(flag) == true }, "inline \(flag)")
        }
        expect(prose.runs.compactMap(\.link).map(\.absoluteString) == ["https://example.org"], "links")
        expect(blocks[2...4].map(\.marker) == ["3.", "•", "4."], "list markers")
        expect(blocks[2...4].map(\.depth) == [1, 2, 1], "nested list")
        expect(blocks[5].quoted, "quote")
        expect(blocks[6].content == .rule, "rule")
        expect(blocks[7].content == .code(language: "swift", source: "let x = \"**literal**\"\n    print(x)"), "literal fenced content")
        guard case .table(let table) = blocks[8].content else { fatalError("missing table") }
        expect(table.columns.map(\.alignment) == [.left, .center, .right], "table alignment")
        expect(table.rows.count == 3 && table.rows[2].map { String($0.characters) } == ["", "a", ""], "empty cells")
        expect(table.rows[1][1].inlinePresentationIntent == .stronglyEmphasized, "table inline emphasis")
        expect(blocks[9].content == .prose(AttributedString("Über café 💡 東京"), heading: nil), "multilingual text")

        let untrusted = "[file](file:///private/tmp/doc) [bad](javascript:alert) [app](myapp://host) [web](https://example.org) ![alt](https://example.org/pixel)"
        guard case .prose(let safe, _) = ReplyMarkdown.parse(untrusted)[0].content else { fatalError("link handling") }
        expect(safe.runs.compactMap(\.link).map(\.absoluteString) == ["https://example.org"], "link scheme filter")
        expect(safe.runs.allSatisfy { $0.imageURL == nil }, "no image attachments")
        expect(String(safe.characters) == "file bad app web alt", "keep image alt text")

        for plain in ["Hello!", "alpha\nbeta", "A number like 4 < 5", "3 * 4 = 12", "文字と👩🏽‍💻", String(repeating: "*",count:262145)] {
            expect(ReplyMarkdown.parse(plain) == [ReplyBlock(content: .prose(AttributedString(plain), heading: nil))], "plain text fallback")
        }
        let unclosed = "~~~python\nprint('**this**')"
        expect(ReplyMarkdown.parse(unclosed)[0].content == .code(language:"python",source:"print('**this**')"), "unfinished fence")
        let wrapped = "```markdown\n" + output + "\n```"
        expect(ReplyMarkdown.parse(wrapped) == blocks, "whole-reply Markdown wrapper with nested code")
        expect(ReplyMarkdown.parse("```md\n" + output) == blocks, "streaming wrapper")
        expect(ReplyMarkdown.parse("\n~~~Markdown\r\n# Title\r\n~~~\n") == ReplyMarkdown.parse("# Title"), "CRLF and alternate fence")
        let example = ReplyMarkdown.parse("```md\n**literal**\n```\n\nHere is what that means.")
        expect(example.count == 2 && example[0].content == .code(language:"md", source:"**literal**"), "example followed by commentary")
        let innerCode = "```markdown\n**Answer**\n\n```python\nprint('x')\n```"
        expect(ReplyMarkdown.parse(innerCode).last?.content == .code(language:"python",source:"print('x')"), "nested code in unclosed wrapper")
        for size in [1, 4, 15, 100] {
            var buffer = ""
            var latest: [ReplyBlock] = []
            var remainder = output[...]
            while !remainder.isEmpty {
                buffer += remainder.prefix(size)
                remainder = remainder.dropFirst(size)
                latest = ReplyMarkdown.parse(buffer)
                expect(!latest.isEmpty, "partial reply remains displayable")
            }
            expect(latest == blocks && buffer == output, "stream-independent output and transcript")
        }
        try await checkDisplay(source: wrapped, expected: blocks)
        print("PASS rich text, code, tables, links, Unicode, partial replies and chunk boundaries")
    }

    static func expect(_ condition: Bool, _ message: String) {
        if !condition { print("FAIL \(message)"); exit(1) }
    }
}

extension ReplyMarkdownTests {
    @MainActor
    static func checkDisplay(source: String, expected: [ReplyBlock]) async throws {
        let json = #" { "literal": "**bold**", "value": 12345678901234567890, "array": ["[*](x)"] } "#
        for answer in [json, "[\(json)]"] {
            expect(ReplyMarkdown.parse(answer) == [ReplyBlock(content: .code(language: "json", source: answer))],
                   "preserve JSON without interpreting embedded Markdown")
        }
        let link = ReplyMarkdown.parse("[site](https://example.org)")
        guard case let .prose(text, _) = link[0].content else { fatalError("link as JSON") }
        expect(text.link?.host == "example.org", "distinguish Markdown links from JSON")
        let huge = String(repeating: "- x\n", count: 1100)
        expect(ReplyMarkdown.parse(huge).count == 1, "bound layout cost")
        let renderer = ReplyRenderer()
        for size in [1, 7, 31, 1000] {
            var stream = ChatStream()
            var raw = ""
            _ = try stream.read(": keep-alive")
            _ = try stream.read(#"data: {"choices":[{"index":0,"delta":{"role":"assistant","content":null}}]}"#)
            let scalars = source.unicodeScalars
            var i = scalars.startIndex
            while i < scalars.endIndex {
                let j = scalars.index(i, offsetBy: size, limitedBy: scalars.endIndex) ?? scalars.endIndex
                let piece = String(scalars[i..<j])
                let delta: [String: Any] = ["content": piece, "extra": [1, 2], "reasoning": "metadata"]
                let event = try JSONSerialization.data(withJSONObject: [
                    "choices": [["index": 0, "delta": delta, "finish_reason": NSNull()]]
                ])
                raw += try stream.read("data: " + String(decoding: event, as: UTF8.self)) ?? ""
                renderer.display(raw)
                i = j
                if size == 7 { try await Task.sleep(for: .milliseconds(3)) }
            }
            _ = try stream.read(#"data:{"choices":[{"index":0,"delta":{},"finish_reason":"length"}]}"#)
            _ = try stream.read(#"data: {"choices":[],"usage":{"details":{"tokens":17}}}"#)
            _ = try stream.read("data: [DONE]")
            let end = try stream.completed()
            expect(end == .length && raw.utf8.elementsEqual(source.utf8), "raw stream round trip")
            for _ in 0..<100 where renderer.blocks != expected { try await Task.sleep(for: .milliseconds(10)) }
            expect(renderer.blocks == expected, "rendered stream matches one-shot parsing")
            renderer.display("")
        }
        renderer.display("# Old reply")
        await Task.yield()
        renderer.cancel()
        renderer.display("# New reply")
        try await Task.sleep(for: .milliseconds(200))
        expect(renderer.blocks == ReplyMarkdown.parse("# New reply"), "stale render after cancellation")
        for line in ["data: {broken", "data: [DONE]", #"data: {"error":{"message":"failed"}}"#,
                     #"data: {"choices":[{"index":0,"delta":{"content":12}}]}"#] {
            var stream = ChatStream()
            do { _ = try stream.read(line); fatalError("accepted malformed or interrupted reply") }
            catch is ChatStream.StreamError { }
        }
        var incomplete = ChatStream()
        _ = try incomplete.read(#"data: {"choices":[{"index":0,"delta":{"content":"partial"}}]}"#)
        do { _ = try incomplete.completed(); fatalError("accepted incomplete reply") }
        catch ChatStream.StreamError.incomplete { }
        print("PASS client decoding, metadata isolation, exact transcript, JSON, cancellation and incomplete streams")
    }
}
