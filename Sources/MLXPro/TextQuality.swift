import Foundation

/// Signs of broken extraction or generation. These checks do not establish factual accuracy.
enum TextQuality {
    // Also catch whole sentences and paragraphs. Keep the search bounded
    // independently of the selected model's context length.
    static func replyLoops(_ text: String) -> Bool {
        if loops(text) { return true }
        let tail = Array(text.utf8.suffix(1536))
        guard tail.count >= 144 else { return false }
        for width in 48...(tail.count / 3) {
            guard tail.last == tail[tail.count - width - 1],
                  tail.last == tail[tail.count - 2 * width - 1] else { continue }
            let start = tail.count - 3 * width
            if tail[start..<(tail.count - width)].elementsEqual(tail[(start + width)...]),
               String(decoding: tail.suffix(width), as: UTF8.self).contains(where: { $0.isLetter || $0.isNumber }) {
                return true
            }
        }
        return false
    }

    static func loops(_ text: String) -> Bool {
        let tail = Array(text.utf8.suffix(600))
        guard tail.count >= 36 else { return false }
        for width in 1...min(120, tail.count / 4) {
            let count = max(width >= 12 ? 4 : 6, (36 + width - 1) / width)
            guard tail.count >= width * count, tail.last == tail[tail.count - width - 1] else { continue }
            let start = tail.count - width * count
            if tail[start..<(tail.count - width)].elementsEqual(tail[(start + width)...]),
               String(decoding: tail.suffix(width), as: UTF8.self).contains(where: { $0.isLetter || $0.isNumber }) {
                return true
            }
        }
        return false
    }

    static func issue(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.unicodeScalars.contains(where: { $0.value == 0xfffd || (0xe000...0xf8ff).contains($0.value) }) {
            return "Some letters look broken. Check the file and rewrite this example."
        }
        if loops(text) { return "The text repeats over and over. Replace it with a clear answer." }
        if text.count >= 20, text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._/-".contains($0)) }),
           text.filter(\.isNumber).count * 100 >= text.count * 45 {
            return "This looks like a long ID. Say what it means or leave it out."
        }
        return nil
    }

    static func suspectLayer(_ text: String) -> Bool {
        if issue(text) != nil { return true }
        let lines = text.split(whereSeparator: \.isNewline)
        return lines.contains { $0.count >= 20 && issue(String($0)) != nil }
    }
}
