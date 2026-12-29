import Foundation
import PDFKit
import Vision

// Keep only the text and a small report. No page images go into a saved chat or training set.
struct PDFReport: Codable, Sendable {
    var pages = 0
    var scans = 0
    var tables = 0
    var empty: [Int] = []
    var unchecked: [Int] = []
    var checkTables: [Int] = []
    var damaged: [Int]? = []
    var uncertain: [Int]? = []
    var reviewed: Bool?

    // Available while the file is being prepared. History never stores a path.
    var original: URL?
    private enum CodingKeys: String, CodingKey {
        case pages, scans, tables, empty, unchecked, checkTables, damaged, uncertain, reviewed
    }

    var reviewPages: [Int] {
        Set((damaged ?? []) + (uncertain ?? []) + checkTables).sorted()
    }
    var needsReview: Bool { reviewed != true && !reviewPages.isEmpty }

    func checked(_ text: String, limit: Int) throws -> Self {
        guard text.utf8.count <= limit, !text.contains("\0"),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.components(separatedBy: "\u{c}").count == pages else {
            throw ChatFailure("Keep the same pages and use up to \(limit / 1000) KB of text.")
        }
        var report = self
        report.reviewed = true
        report.empty = text.components(separatedBy: "\u{c}").enumerated().compactMap { i, page in
            page.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? i + 1 : nil
        }
        return report
    }

    var summary: String {
        var parts = ["\(pages) page\(pages == 1 ? "" : "s")"]
        if scans > 0 { parts.append("\(scans) scanned") }
        if tables > 0 { parts.append("\(tables) table\(tables == 1 ? "" : "s")") }
        if reviewed == true { parts.append("checked") }
        else if needsReview { parts.append("check text") }
        return parts.joined(separator: " · ")
    }
    var notice: String {
        func pages(_ values: [Int]) -> String {
            (values.count == 1 ? "page " : "pages ") + values.prefix(10).map(String.init).joined(separator: ", ") + (values.count > 10 ? "…" : "")
        }
        var lines: [String] = []
        if !empty.isEmpty { lines.append("No text found on \(pages(empty)).") }
        if !unchecked.isEmpty { lines.append("Couldn’t check images on \(pages(unchecked)).") }
        if !checkTables.isEmpty { lines.append("Check blank cells on \(pages(checkTables)).") }
        if let damaged, !damaged.isEmpty { lines.append("Check long codes or broken words on \(pages(damaged)).") }
        if let uncertain, !uncertain.isEmpty { lines.append("Some words or numbers were hard to read on \(pages(uncertain)).") }
        if scans > 0 || tables > 0 { lines.append("Check names, numbers and table rows against the PDF.") }
        return lines.joined(separator: " ")
    }

    static func display(_ text: String) -> String {
        text.components(separatedBy: "\u{c}").enumerated().compactMap { index, page in
            page.isEmpty ? nil : "[Page \(index + 1)]\n\(page)"
        }.joined(separator: "\n\n")
    }
}

enum PDFReader {
    typealias Progress = @MainActor @Sendable (Int, Int) throws -> Void
    struct Content {
        var text = ""
        var tables = 0
        var grids: [[[String]]] = []
        var lowConfidence = false
        var alignedRows = 0

        // A single long machine-readable code can outweigh several lines of real text.
        var readableCount: Int {
            text.split(whereSeparator: \.isWhitespace).reduce(0) { sum, word in
                if word.count >= 20 && TextQuality.issue(String(word)) != nil { return sum }
                return sum + word.filter { $0.isLetter || $0.isNumber }.count
            }
        }

        var suspect: Bool { lowConfidence || TextQuality.suspectLayer(text) }

        // Never splice values from two passes. Larger differences in usable text
        // suggest missing rows. Prefer the layout pass for comparable results.
        func prefers(_ alternative: Content) -> Bool {
            guard !alternative.text.isEmpty else { return false }
            if text.isEmpty || improved(by: alternative) { return true }
            let a = readableCount, b = alternative.readableCount
            if tables == 0 && alternative.alignedRows >= 2 &&
                b * 10 >= a * 9 && alignedRows == 0 { return true }
            if tables > 0 && alternative.tables == 0 && b <= a + max(30, a / 2) { return false }
            if suspect && !alternative.suspect && b * 5 >= a * 4 { return true }
            return b > a + max(12, a / 5) && !alternative.lowConfidence
        }

        func disagrees(with other: Content) -> Bool {
            func numbers(_ value: String) -> Set<Substring> {
                Set(value.split { !$0.isNumber }.filter { $0.count >= 2 })
            }
            guard !text.isEmpty, !other.text.isEmpty else { return false }
            let a = numbers(text), b = numbers(other.text)
            // Missing rows are a reason to prefer the more complete reading.
            // Conflicting values in both readings need a human check.
            return !a.isSubset(of: b) && !b.isSubset(of: a)
        }

        var hasBlanks: Bool { grids.contains { grid in grid.contains { $0.contains("") } } }

        // Never mix cells across OCR results or overwrite an existing value.
        func improved(by other: Content) -> Bool {
            guard tables == other.tables, hasBlanks else { return false }
            var filled = false
            for (left, right) in zip(grids, other.grids) {
                guard left.count == right.count else { return false }
                for (a, b) in zip(left, right) {
                    guard a.count == b.count else { return false }
                    for (x, y) in zip(a, b) where x != y {
                        guard x.isEmpty else { return false }
                        filled = true
                    }
                }
            }
            return filled
        }
    }

    static func read(_ url: URL, limit: Int, progress: Progress? = nil) async throws -> (String, PDFReport) {
        guard let pdf = PDFDocument(url: url), !pdf.isLocked, pdf.allowsCopying, (1...500).contains(pdf.pageCount) else {
            throw ChatFailure("Choose an unlocked PDF of up to 500 pages that allows text copying.")
        }
        var report = PDFReport(pages: pdf.pageCount, original: url)
        var parts: [String] = []
        var bytes = 0
        for index in 0..<pdf.pageCount {
            try Task.checkCancellation()
            try await progress?(index + 1, pdf.pageCount)
            guard let page = pdf.page(at: index) else { throw ChatFailure("Can’t open page \(index + 1) of this PDF.") }
            let native = clean(page.string ?? "")
            var text = native
            do {
                let (read, uncertain) = try await scan(page, native: native)
                if useScan(read, over: native) {
                    text = clean(read.text)
                    report.scans += 1
                    report.tables += read.tables
                    if read.hasBlanks { report.checkTables.append(index + 1) }
                    if uncertain || read.lowConfidence || read.alignedRows > 0 { report.uncertain?.append(index + 1) }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { report.unchecked.append(index + 1) }
            if TextQuality.suspectLayer(text) { report.damaged?.append(index + 1) }
            try Task.checkCancellation()
            if text.isEmpty { report.empty.append(index + 1) }
            bytes += text.utf8.count + (index == 0 ? 0 : 1)
            guard bytes <= limit else {
                throw ChatFailure("This PDF has more than \(limit / 1000) KB of text. Save the pages you need as a smaller PDF.")
            }
            parts.append(text)
        }
        guard report.empty.count < pdf.pageCount else {
            throw ChatFailure("We couldn’t read any words in this PDF. Try a clearer scan or paste the text.")
        }
        return (parts.joined(separator: "\u{c}"), report)
    }

    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{c}", with: "\n").replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func useScan(_ read: Content, over native: String) -> Bool {
        guard !clean(read.text).isEmpty else { return false }
        if native.isEmpty { return true }
        let embedded = Content(text: native)
        if embedded.suspect && !read.suspect && read.readableCount > 0 &&
            read.readableCount * 5 >= embedded.readableCount * 4 { return true }
        // A detected table can be just one small region on a text page.
        if read.tables > 0 && !read.suspect && read.readableCount * 10 >= embedded.readableCount * 9 {
            return true
        }
        return embedded.prefers(read)
    }

    private static func scan(_ page: PDFPage, native: String) async throws -> (Content, Bool) {
        var best = Content()
        if let image = autoreleasepool(invoking: { render(page) }) {
            best = (try? await recognize(image)) ?? Content()
        }
        try Task.checkCancellation()
        // A valid-looking header may be all that survived the layout pass.
        let retry = native.isEmpty || TextQuality.suspectLayer(native) || best.suspect ||
            best.hasBlanks || best.text.isEmpty || useScan(best, over: native) || native.count < 100
        guard retry else { return (best, false) }
        guard let image = autoreleasepool(invoking: { render(page, edge: 1800) }) else {
            if best.text.isEmpty { throw ChatFailure("Can’t draw this page.") }
            return (best, true)
        }
        var uncertain = false
        if best.hasBlanks || best.suspect || best.text.isEmpty {
            if let layout = try? await recognize(image) {
                uncertain = best.disagrees(with: layout)
                if best.prefers(layout) { best = layout }
            }
            try Task.checkCancellation()
        }
        if let lines = try? await recognize(image, useStructure: false, correct: true) {
            uncertain = uncertain || best.disagrees(with: lines)
            if best.prefers(lines) { best = lines }
        } else {
            try Task.checkCancellation()
            if best.text.isEmpty { throw ChatFailure("Can’t read this page.") }
            uncertain = true
        }
        try Task.checkCancellation()
        if best.readableCount < 48 || (uncertain && best.readableCount < 300) || (best.lowConfidence && best.alignedRows == 0),
           let large = autoreleasepool(invoking: { render(page, edge: 3168) }) {
            let sections = try await readBands(large)
            uncertain = uncertain || best.disagrees(with: sections)
            if best.prefers(sections) {
                best = sections
                uncertain = true
            }
        }
        return (best, uncertain)
    }

    // A full-page request can shrink tiny print below the detector threshold.
    // Locate whitespace on a grayscale copy, then read the original pixels in
    // disjoint bands. Never cut through a line or stitch together two readings.
    private static func readBands(_ image: CGImage) async throws -> Content {
        let w = image.width, h = image.height
        guard let gray = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = gray.data else { return Content() }
        gray.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var rows: [(left: Int, right: Int)] = []
        for y in 0..<h {
            var left = w, right = 0
            let start = y * w
            for x in stride(from: 0, to: w, by: 2) where pixels[start + x] < 175 {
                left = min(left, x)
                right = x
            }
            rows.append((left, right))
        }
        var bounds = [CGRect]()
        var first = 0, bottom = 0, left = w, right = 0
        func finish() {
            guard right > left, bottom - first > 4 else { return }
            let pad = 12
            bounds.append(CGRect(x: left - pad, y: first - pad, width: right - left + 2 * pad,
                                 height: bottom - first + 2 * pad).intersection(CGRect(x: 0, y: 0, width: w, height: h)))
        }
        for (y, row) in rows.enumerated() where row.right - row.left >= 4 {
            if bounds.count < 7 && (y - bottom > 140 || (y - first > 590 && y - bottom > 12)) {
                finish()
                left = w
                right = 0
            }
            if left == w { first = y }
            bottom = y
            left = min(left, row.left)
            right = max(right, row.right)
        }
        finish()
        var parts: [String] = []
        var low = false
        for rect in bounds {
            try Task.checkCancellation()
            guard let band = image.cropping(to: rect),
                  let lines = try? await recognize(enlarge(band), useStructure: false, correct: true),
                  !lines.text.isEmpty else { continue }
            parts.append(lines.text)
            low = low || lines.lowConfidence
        }
        return Content(text: parts.joined(separator: "\n"), lowConfidence: low)
    }

    private static func enlarge(_ image: CGImage) -> CGImage {
        let factor = min(4.0, 1750 / CGFloat(max(image.width, image.height)))
        guard factor > 1 else { return image }
        let w = Int(CGFloat(image.width) * factor), h = Int(CGFloat(image.height) * factor)
        guard let canvas = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return image }
        canvas.interpolationQuality = .high
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return canvas.makeImage() ?? image
    }

    // Render one page at a time, respecting rotation and crop. Bound memory even for huge page dimensions.
    static func render(_ page: PDFPage, edge: CGFloat = 2200) -> CGImage? {
        guard let ref = page.pageRef else { return nil }
        let box = ref.getBoxRect(.cropBox)
        let rotated = ref.rotationAngle % 180 != 0
        let w = rotated ? box.height : box.width, h = rotated ? box.width : box.height
        guard w.isFinite, h.isFinite, w >= 1, h >= 1 else { return nil }
        let scale = edge / max(w,h)
        let width = max(1, Int((w * scale).rounded())), height = max(1, Int((h * scale).rounded()))
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        let target = CGRect(x: 0, y: 0, width: width, height: height)
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(target)
        // The aspect-preserving PDF transform can center a page at 1:1 when
        // both target dimensions are larger. Apply raster scale explicitly so
        // a 612 × 792 point page fills the bitmap, including at high DPI.
        canvas.scaleBy(x: CGFloat(width) / w, y: CGFloat(height) / h)
        let oriented = CGRect(x: 0, y: 0, width: w, height: h)
        canvas.concatenate(ref.getDrawingTransform(.cropBox, rect: oriented, rotate: 0, preserveAspectRatio: false))
        canvas.drawPDFPage(ref)
        return canvas.makeImage()
    }

    static func recognize(_ image: CGImage, useStructure: Bool = true, correct: Bool = false) async throws -> Content {
        if #available(macOS 26, *), useStructure {
            var request = RecognizeDocumentsRequest()
            request.barcodeDetectionOptions.enabled = false
            request.textRecognitionOptions.minimumTextHeightFraction = 0.003
            if let result = try? await request.perform(on: image).first {
                let parsed = extract(result.document)
                if !parsed.text.isEmpty { return parsed }
            }
            try Task.checkCancellation()
        }
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.minimumTextHeightFraction = 0.002
        request.usesLanguageCorrection = correct
        let lines = try await request.perform(on: image).compactMap { observation -> Line? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return Line(text: candidate.string, bounds: observation.boundingBox.cgRect, confidence: candidate.confidence)
        }
        return align(lines)
    }

    struct Line {
        let text: String
        let bounds: CGRect
        var confidence: Float = 1
        var numeric: Bool {
            text.contains(where: \.isNumber) && !text.contains(where: \.isLetter)
        }
    }

    // Forms without a recognized grid often come back in column order. Only
    // reconnect numerical cells that share a baseline. Preserve the original
    // order of independent blocks, including prose in the neighboring column.
    static func align(_ lines: [Line]) -> Content {
        let ordered = lines.indices.filter { lines[$0].bounds.width >= lines[$0].bounds.height }
            .sorted { lines[$0].bounds.midY > lines[$1].bounds.midY }
        var output = lines.map(\.text)
        var groups = 0
        var start = 0
        while start < ordered.count {
            let anchor = lines[ordered[start]].bounds
            var center = anchor.midY
            var end = start + 1
            while end < ordered.count {
                let box = lines[ordered[end]].bounds
                if center - box.midY > 0.4 * min(anchor.height, box.height) { break }
                center += (box.midY - center) / CGFloat(end - start + 1)
                end += 1
            }
            let row = ordered[start..<end].sorted { lines[$0].bounds.minX < lines[$1].bounds.minX }
            start = end
            guard row.count > 1 else { continue }
            func join(_ cells: ArraySlice<Int>) {
                guard let first = cells.first, cells.count > 1 else { return }
                output[first] = cells.map { lines[$0].text }.joined(separator: " | ")
                for j in cells.dropFirst() { output[j] = "" }
            }
            if row.count >= 3 && row.allSatisfy({ i in
                let s = lines[i].text
                return s.count <= 36 && s.contains(where: \.isUppercase) && s == s.uppercased()
            }) {
                join(row[...])
                continue
            }
            var i = 0
            while i < row.count {
                guard lines[row[i]].numeric else { i += 1; continue }
                var first = i
                if i > 0 {
                    let label = lines[row[i - 1]]
                    if label.text.count <= 52 && label.bounds.maxX <= lines[row[i]].bounds.minX &&
                        !label.text.hasSuffix(".") { first -= 1 }
                }
                repeat { i += 1 } while i < row.count && lines[row[i]].numeric
                if i - first >= 2 {
                    join(row[first..<i])
                    groups += 1
                }
            }
        }
        let useRows = groups >= 2
        return Content(text: (useRows ? output.filter { !$0.isEmpty } : lines.map(\.text)).joined(separator: "\n"),
                       lowConfidence: lines.contains { $0.confidence < 0.45 && $0.text.count >= 3 },
                       alignedRows: useRows ? groups : 0)
    }

    @available(macOS 26, *)
    private static func extract(_ document: DocumentObservation.Container) -> Content {
        var tables: [(bounds: CGRect, text: String)] = []
        var grids: [[[String]]] = []
        for table in document.tables {
            let rows = table.rows
            guard rows.count > 1, table.columns.count > 1 else { continue }
            let grid = rows.indices.map { row in
                table.columns.indices.map { column -> String in
                    guard let cell = table.cell(row: row, col: column),
                          cell.rowRange.lowerBound == row, cell.columnRange.lowerBound == column else { return "" }
                    return cell.content.text.transcript.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                        .replacingOccurrences(of: "|", with: "\\|")
                }
            }
            guard grid.joined().contains(where: { !$0.isEmpty }) else { continue }
            grids.append(grid)
            let text = grid.map { "| " + $0.joined(separator: " | ") + " |" }.joined(separator: "\n")
            tables.append((table.boundingRegion.boundingBox.cgRect, "\n" + text + "\n"))
        }
        guard !tables.isEmpty else { return Content(text: document.text.transcript) }
        // The transcript includes the contents of table cells. Substitute the structured
        // rows once, keeping surrounding prose and independent tables in reading order.
        var sections = tables
        for line in document.text.lines {
            let bounds = line.boundingRegion.boundingBox.cgRect
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            guard !tables.contains(where: { $0.bounds.contains(center) }) else { continue }
            sections.append((bounds, line.transcript))
        }
        sections.sort { a, b in
            if a.bounds.maxY != b.bounds.maxY { return a.bounds.maxY > b.bounds.maxY }
            return a.bounds.minX < b.bounds.minX
        }
        return Content(text: sections.map(\.text).joined(separator: "\n"), tables: tables.count, grids: grids)
    }
}
