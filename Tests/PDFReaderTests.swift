// Run with Tests/check-pdf.sh. All pages and sample words are created here.
import PDFKit
import CoreText
import Vision

#if PDF_READER_ONLY
struct ChatFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
#endif

#if PDF_READER_ONLY
@main
#endif
struct PDFReaderTests {
    static let page = CGRect(x: 0, y: 0, width: 612, height: 792)
    static func draw(_ text: String, _ x: CGFloat, _ y: CGFloat, on context: CGContext) {
        let line = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 17)])
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(line), context)
    }

    static func scan(table: Bool) -> CGImage {
        let context = CGContext(data: nil, width: 1224, height: 1584, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.scaleBy(x: 2, y: 2)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(page)
        context.setFillColor(gray: 0, alpha: 1)
        if table {
            draw("Team supply list", 45, 705, on: context)
            let grid = [["Color", "Location", "Count"], ["Blue", "London", "42"], ["Red", "Denver", "17"],
                        ["Yellow", "Berlin", "65"], ["Orange", "Dallas", "81"]]
            for (row, columns) in grid.enumerated() {
                for (column, value) in columns.enumerated() {
                    let rect = CGRect(x: 45 + 170 * column, y: 610 - 50 * row, width: 170, height: 50)
                    context.stroke(rect)
                    draw(value, rect.minX + 12, rect.minY + 15, on: context)
                }
            }
            draw("End of inventory", 45, 360, on: context)
        } else {
            draw("The blue bicycle is parked near the library.", 42, 645, on: context)
            draw("Our team takes calls on weekdays.", 42, 600, on: context)
        }
        return context.makeImage()!
    }

    static func make(_ url: URL) {
        var media = page
        let c = CGContext(url as CFURL, mediaBox: &media, nil)!
        c.beginPDFPage(nil)
        draw("Project Apricot meets on Tuesday.", 40, 650, on: c)
        c.endPDFPage()
        c.beginPDFPage(nil)
        c.draw(scan(table: false), in: page)
        c.endPDFPage()
        c.beginPDFPage(nil)
        c.draw(scan(table: true), in: page)
        draw("Warehouse report", 42, 755, on: c)
        c.endPDFPage()
        c.beginPDFPage(nil)
        c.endPDFPage()
        c.closePDF()
    }

    static func check(_ flag: Bool, _ message: String) throws {
        if !flag { throw ChatFailure(message) }
    }

    @MainActor static func main() async {
        do { try await run() }
        catch { print("FAIL", error.localizedDescription); exit(1) }
    }

    @MainActor static func run() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Mixed.pdf")
        make(url)
        let blank = PDFReader.Content(tables: 1, grids: [[["Red", ""]]])
        try check(blank.improved(by: PDFReader.Content(tables: 1, grids: [[["Red", "17"]]])), "retry recovered value")
        try check(!blank.improved(by: PDFReader.Content(tables: 1, grids: [[["Blue", "17"]]])), "retry conflicts")
        let header = PDFReader.Content(text: "Inventory 2027\nU013401L257830B203451X630907J80941ABC")
        let fuller = PDFReader.Content(text: "Inventory 2026\nBlue bicycles 42\nRed bicycles 17\nTotal 59")
        try check(header.prefers(fuller) && !fuller.prefers(header) && header.disagrees(with: fuller),
                  "recover a partial scan and flag conflicting numbers")
        let fragment = PDFReader.Content(text: "Only two cells", tables: 1)
        try check(!PDFReader.useScan(fragment, over: fuller.text), "a small detected table cannot replace a complete page")
        try check(!PDFReader.useScan(header, over: fuller.text), "a long ID must not outweigh the readable body")
        func line(_ text: String, _ x: Int, _ y: Int) -> PDFReader.Line {
            PDFReader.Line(text: text, bounds: CGRect(x: x, y: y, width: 65, height: 10))
        }
        let form = PDFReader.align([line("Shipping notes.", 20, 110), line("Postage", 150, 108),
                                    line("Packing", 150, 88), line("Total", 150, 68),
                                    line("$8.95", 330, 107), line("$2.00", 330, 88), line("$10.95", 330, 69)])
        try check(form.alignedRows == 3 && form.text == "Shipping notes.\nPostage | $8.95\nPacking | $2.00\nTotal | $10.95",
                  "column-order output must retain the correct prices and keep neighboring prose separate")
        let pagesForScale = PDFDocument(url: url)!
        let firstPage = pagesForScale.page(at: 0)!
        // A page at 1:1 in the center of a retina bitmap loses the small print.
        // The heading starts close to the top left on the actual page.
        for rotation in [0, 90, 180, 270] {
            firstPage.rotation = rotation
            let rotated = PDFDocument(data: pagesForScale.dataRepresentation()!)!
            let image = PDFReader.render(rotated.page(at: 0)!, edge: 2376)!
            try check(rotation % 180 == 0 ? image.height == 2376 : image.width == 2376, "orientation \(rotation)")
            let corner = image.cropping(to: CGRect(x: rotation == 0 || rotation == 270 ? 0 : image.width - 600,
                y: rotation == 0 || rotation == 90 ? 0 : image.height - 600, width: 600, height: 600))!
            let gray = CGContext(data: nil, width: 600, height: 600, bitsPerComponent: 8, bytesPerRow: 600,
                                 space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            gray.draw(corner, in: CGRect(x: 0, y: 0, width: 600, height: 600))
            let values = gray.data!.assumingMemoryBound(to: UInt8.self)
            let hasInk = (0..<360_000).contains { values[$0] < 100 }
            try check(hasInk, "page does not fill the bitmap at rotation \(rotation)")
        }
        print("PASS form alignment and full-size rendering in all four orientations")
        try check(PDFDocument(url: url)?.page(at: 1)?.string?.isEmpty != false, "scan must have no embedded text")
        var progress: [Int] = []
        let (text, report) = try await PDFReader.read(url, limit: 24_000) { page, _ in progress.append(page) }
        print(PDFReport.display(text), report.summary, report.notice)
        let pages = text.components(separatedBy: "\u{c}")
        try check(progress == [1, 2, 3, 4] && report.empty == [4] && pages.count == 4, "page accounting")
        let saved = try JSONEncoder().encode(report)
        let restored = try JSONDecoder().decode(PDFReport.self, from: saved)
        try check(report.original == url && restored.original == nil && !String(decoding: saved, as: UTF8.self).contains("Mixed.pdf"),
                  "original location must never persist")
        var uncertain = report
        uncertain.uncertain = [2]
        try check(uncertain.needsReview, "flag uncertain text")
        let checked = try uncertain.checked(text, limit: 24_000)
        try check(!checked.needsReview && checked.empty == [4], "confirm a checked copy without changing page labels")
        for invalid in ["", "lost page", text + "\u{c}", text + "\0", String(repeating: "x", count: 25000) + text] {
            do {
                _ = try uncertain.checked(invalid, limit: 24_000)
                throw ChatFailure("accepted bad review")
            } catch let error as ChatFailure where error.localizedDescription.contains("same pages") {}
        }
        try check(pages[0] == "Project Apricot meets on Tuesday.", "native text")
        try check(pages[1].contains("blue bicycle"), "scan")
        if #available(macOS 26, *) {
            try check(report.tables == 1 && pages[2].contains("| Blue | London | 42 |") &&
                pages[2].contains("| Red | Denver | 17 |") && pages[2].contains("Warehouse report") &&
                pages[2].contains("| Yellow | Berlin | 65 |") && pages[2].contains("| Orange | Dallas | 81 |") &&
                pages[2].contains("End of inventory") && pages[2].components(separatedBy: "Denver").count == 2,
                "table rows, no duplication and surrounding text")
        }
        let fallback = try await PDFReader.recognize(scan(table: false), useStructure: false)
        try check(fallback.text.contains("library"), "macOS 15 text fallback")
        let damaged = folder.appendingPathComponent("Damaged.pdf")
        var media = page
        let c = CGContext(damaged as CFURL, mediaBox: &media, nil)!
        c.beginPDFPage(nil)
        for y in [645, 600] {
            draw("U013401L257830B203451X630907J80941ABC", 40, CGFloat(y), on: c)
        }
        c.draw(scan(table: false), in: page)
        c.endPDFPage()
        c.closePDF()
        let hidden = PDFDocument(url: damaged)?.page(at: 0)?.string ?? ""
        try check(hidden.count > 70 && TextQuality.suspectLayer(hidden), "bad PDF layer fixture")
        let (repaired, info) = try await PDFReader.read(damaged, limit: 24_000)
        try check(repaired.contains("blue bicycle") && !repaired.contains("U013401") &&
                  info.scans == 1 && info.damaged == [], "prefer shorter clean text from the visible page")
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(info)) as! [String: Any]
        old["damaged"] = nil
        old["uncertain"] = nil
        old["reviewed"] = nil
        _ = try JSONDecoder().decode(PDFReport.self, from: JSONSerialization.data(withJSONObject: old))
        print("PASS damaged text layer, local scan recovery, prior PDF history format")
        let fine = folder.appendingPathComponent("Packing slip.pdf")
        let raster = CGContext(data: nil, width: 2448, height: 3168, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        raster.scaleBy(x: 4, y: 4)
        raster.setFillColor(gray: 1, alpha: 1)
        raster.fill(page)
        raster.setFillColor(gray: 0, alpha: 1)
        draw("Delivery note", 40, 750, on: raster)
        raster.scaleBy(x: 0.38, y: 0.38)
        for (i, line) in ["Order date 08/17/2026", "Items in shipment 174", "Items on back order 37",
                          "Please deliver to the main building"].enumerated() {
            draw(line, 120, CGFloat(920 - i * 40), on: raster)
        }
        let slip = CGContext(fine as CFURL, mediaBox: &media, nil)!
        slip.beginPDFPage(nil)
        slip.draw(raster.makeImage()!, in: page)
        slip.endPDFPage()
        slip.closePDF()
        let (recovered, details) = try await PDFReader.read(fine, limit: 24_000)
        print("Fine print", recovered, details.summary)
        try check(recovered.contains("Delivery note") && recovered.contains("174") && recovered.contains("37") &&
                  recovered.contains("08/17/2026") && recovered.contains("main building") &&
                  recovered.components(separatedBy: "174").count == 2, "small print under a large heading")
        print("PASS small print, conflicting readings, manual review, original path privacy")
        do {
            _ = try await PDFReader.read(url, limit: 5)
            throw ChatFailure("byte limit missing")
        } catch let error as ChatFailure where error.localizedDescription.contains("smaller PDF") {}
        do {
            _ = try await PDFReader.read(url, limit: 24_000) { _, _ in throw CancellationError() }
            throw ChatFailure("cancel ignored")
        } catch is CancellationError {}
        print("PASS searchable, scanned, mixed, table, empty page, fallback, page progress, size limit and cancel")
    }
}
