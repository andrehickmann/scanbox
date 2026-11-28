import Foundation
import PDFKit
import Testing
@testable import ScanboxKit

private func pdfData(_ page: SinglePagePDF) throws -> Data { try #require(page.document.dataRepresentation()) }

@Suite struct PDFBuilderTests {
    @Test func bakesRotationIntoUprightPages() async throws {
        let data = try #require(await PDFBuilder.build([ExportPage(pdf: try pdfData(try syntheticPage()), rotation: 90)], title: "Brief"))
        let page = try #require(PDFDocument(data: data)?.page(at: 0))
        #expect(page.rotation == 0)
        #expect(page.bounds(for: .mediaBox).size == CGSize(width: 842, height: 595))
        #expect(PDFDocument(data: data)?.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Brief")
    }

    @Test func writesRecognisedTextInvisibly() async throws {
        let page = try letterPage(turnedBy: 90)
        let data = try #require(await PDFBuilder.build([ExportPage(pdf: try pdfData(page), rotation: 90)], title: nil, recognizeText: true))
        let text = try #require(PDFDocument(data: data)?.string)
        #expect(text.contains("Jahresabrechnung"))
        // Invisible: the rendered page looks the same as without text layer.
        let withoutText = try #require(await PDFBuilder.build([ExportPage(pdf: try pdfData(page), rotation: 90)], title: nil))
        let withDoc = try #require(PDFDocument(data: data)), withoutDoc = try #require(PDFDocument(data: withoutText))
        let a = try #require(GrayBitmap(SinglePagePDF(document: withDoc), dpi: 50))
        let b = try #require(GrayBitmap(SinglePagePDF(document: withoutDoc), dpi: 50))
        #expect(a.pixels == b.pixels)
    }

    @Test func usesTextFromScanWithoutRecognisingAgain() async throws {
        let line = OCRLine(text: "Nur aus dem Scan", box: CGRect(x: 0.1, y: 0.8, width: 0.5, height: 0.02), angle: 0)
        let data = try #require(await PDFBuilder.build([ExportPage(pdf: try pdfData(try syntheticPage()), text: [line])], title: nil))
        #expect(PDFDocument(data: data)?.string?.contains("Nur aus dem Scan") == true)
    }

    @Test func compressionShrinksAndKeepsSearchableText() async throws {
        // A noisy photo-like page compresses badly at full resolution.
        let page = try syntheticPage { ctx in
            for y in stride(from: 0, to: 842, by: 2) { for x in stride(from: 0, to: 595, by: 2) {
                ctx.setFillColor(red: Double((x * 7 + y * 3) % 255) / 255, green: Double((x + y) % 200) / 255, blue: 0.5, alpha: 1)
                ctx.fill(CGRect(x: x, y: y, width: 2, height: 2))
            } }
        }
        let rendered = try #require(await PDFBuilder.build([ExportPage(pdf: try pdfData(page))], title: nil, compression: .medium))
        let original = try #require(await PDFBuilder.build([ExportPage(pdf: rendered)], title: nil, compression: .original))
        let small = try #require(await PDFBuilder.compress(original, compression: .small, recognizeText: false))
        #expect(small.count < original.count)

        let letter = try #require(await PDFBuilder.compress(try pdfData(try letterPage(turnedBy: 0)), compression: .small, recognizeText: true))
        #expect(PDFDocument(data: letter)?.string?.contains("Jahresabrechnung") == true)
    }
}

@Suite struct SessionRecorderTests {
    private func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func keepsDocumentsUntilDiscarded() throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = try SessionRecorder(mode: .duplex, root: root)
        let document = ScannedDocument(data: syntheticPDF(pages: 1), contentType: "application/pdf")
        recorder.record(document, pass: .fronts)
        recorder.record(document, pass: .fronts)
        recorder.record(document, pass: .backs)
        _ = try SessionRecorder(mode: .simplex, root: root)  // empty: cleaned up

        let pending = SessionRecorder.pending(root: root)
        #expect(pending.count == 1)
        #expect(pending.first?.fronts.count == 2 && pending.first?.backs.count == 1)
        #expect(pending.first?.info.mode == "duplex")

        recorder.clear(.backs)
        #expect(SessionRecorder.pending(root: root).first?.backs.isEmpty == true)
        recorder.discard()
        #expect(SessionRecorder.pending(root: root).isEmpty)
    }

    @MainActor @Test func restoreMergesDuplexPasses() async throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = try SessionRecorder(mode: .duplex, root: root)
        let text = ScannedDocument(data: try pdfData(try skewedTextPage(0)), contentType: "application/pdf")
        let blank = ScannedDocument(data: syntheticPDF(pages: 1), contentType: "application/pdf")
        for _ in 0..<2 { recorder.record(text, pass: .fronts) }
        recorder.record(text, pass: .backs)
        recorder.record(blank, pass: .backs)
        var options = ScanOptions()
        options.processing = ProcessingOptions(deskew: false, autoRotate: false, recognizeText: false)
        let stored = try #require(SessionRecorder.pending(root: root).first)
        let pages = await ScanSession.restore(stored, options: options)
        #expect(pages.map(\.label) == ["V1", "R1", "V2", "R2"])
        #expect(pages.filter(\.isHidden).map(\.label) == ["R1"])  // blank back of sheet 1
    }
}

@Suite struct SidewaysDeskewTests {
    @Test func measuresSkewOfSidewaysText() throws {
        let page = try skewedTextPage(90 + 2)
        let angle = try #require(Deskew.angle(of: page, textIsVertical: true))
        #expect(abs(angle - 2) < 0.1)
        let result = Deskew.straighten(page, textIsVertical: true)
        let after = try #require(Deskew.angle(of: result.page, textIsVertical: true))
        #expect(abs(after) < 0.1)
    }
}

@MainActor @Suite struct PageInsertTests {
    @Test func insertIsUndoable() throws {
        let model = PageModel(pages: [Page(original: try syntheticPage()), Page(original: try syntheticPage())])
        let undo = UndoManager()
        model.undoManager = undo
        let added = [Page(original: try syntheticPage())]
        model.insert(added, before: model.pages[1].id)
        #expect(model.pages[1].id == added[0].id && model.pages.count == 3)
        undo.undo()
        #expect(model.pages.count == 2)
    }
}

@MainActor @Suite struct TextSearchTests {
    @Test func findsWordsInsideTheTextLayer() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "Strom"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pdf = try #require(await PDFBuilder.build([ExportPage(pdf: try pdfData(try letterPage(turnedBy: 0)))], title: nil, recognizeText: true))
        try pdf.write(to: root.appending(path: "Strom/2026-11-27_brief.pdf"))

        let store = LibraryStore()
        store.watch(root)
        #expect(store.search("Jahresabrechnung").isEmpty)  // not indexed yet
        await store.indexText()
        let match = try #require(store.search("jahresabrechnung").first)
        #expect(match.node.name == "2026-11-27_brief.pdf")
        #expect(match.excerpt?.contains("Jahresabrechnung") == true)
        #expect(store.search("brief").first?.excerpt == nil)  // name match
    }
}
