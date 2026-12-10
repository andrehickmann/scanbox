import CoreText
import Foundation
import Testing
@testable import ScanboxKit

/// A line at a position given as on paper: millimetres from the left and from the top of an A4 page.
private func line(_ text: String, left: Double = 25, top: Double) -> OCRLine {
    OCRLine(text: text, box: CGRect(x: left / 210, y: 1 - (top + 4) / 297, width: 70 / 210, height: 4 / 297), angle: 0)
}

private let firstPage = [
    line("Stadtwerke Musterstadt · Musterweg 12 · 12345 Musterstadt", top: 47),
    line("Erika Mustermann", top: 55),
    line("Beispielstraße 5", top: 60),
    line("54321 Beispielstadt", top: 65),
    line("Betreff: Jahresabrechnung 2026", top: 100),
    line("siehe Seite 2", top: 120),
]
private let followPage = [line("Sehr geehrte Frau Mustermann,", top: 30), line("Seite 2", left: 100, top: 285)]
private let attachment = [line("Verbrauchsübersicht", top: 30)]

@MainActor
private func page(_ lines: [OCRLine]?, label: String = "", hidden: Bool = false) throws -> Page {
    var page = Page(original: try syntheticPage(), text: lines)
    page.label = label
    page.isHidden = hidden
    return page
}

@MainActor @Suite struct LetterDetectionTests {
    @Test func pageNumberDecidesBeforeAddressField() {
        #expect(LetterDetection.startsLetter(firstPage))
        #expect(!LetterDetection.startsLetter(followPage))
        #expect(!LetterDetection.startsLetter(attachment))
        #expect(LetterDetection.startsLetter([line("Kundennr. 4711 · Seite 1 von 3", top: 285)]))
        #expect(!LetterDetection.startsLetter(firstPage + [line("Seite 2 von 3", top: 285)]))
        #expect(LetterDetection.pageNumber(in: [line("- 3 -", top: 285)]) == 3)
        #expect(LetterDetection.pageNumber(in: [line("2/4", top: 285)]) == 2)
        #expect(LetterDetection.pageNumber(in: [line("siehe Seite 2", top: 100)]) == nil)
    }

    @Test func addressOutsideTheWindowDoesNotCount() {
        // Sender address in the footer, or a town in the right-hand info block.
        #expect(!LetterDetection.startsLetter([line("12345 Musterstadt", top: 280)]))
        #expect(!LetterDetection.startsLetter([line("12345 Musterstadt", left: 125, top: 60)]))
    }

    @Test func duplexLettersStartOnFrontsOnly() throws {
        let pages = [
            try page(firstPage, label: "V1"), try page(followPage, label: "R1"),
            try page(firstPage, label: "V2"), try page(nil, label: "R2", hidden: true),
            // An address on a back is part of the letter before (e.g. a form on the reverse).
            try page(attachment, label: "V3"), try page(firstPage, label: "R3"),
            try page(firstPage, label: "V4"), try page(followPage, label: "R4"),
        ]
        #expect(LetterDetection.starts(in: pages) == [pages[2].id, pages[6].id])
    }

    @Test func modelCutsTitlesAndKeepsLettersWhenPagesMove() throws {
        let pages = [try page(firstPage), try page(followPage), try page(firstPage), try page(attachment), try page(firstPage)]
        let model = PageModel(pages: pages)
        #expect(model.detectLetters() == 3)
        #expect(model.title == "Jahresabrechnung 2026")
        #expect(model.letters.map(\.pages.count) == [2, 2, 1])
        #expect(model.letters[1].title == "Jahresabrechnung 2026")

        // Moving the second letter's first page away keeps that letter, starting at its next page.
        model.move([pages[2].id], before: nil)
        #expect(model.letters.map { $0.pages.map(\.id) } == [[pages[0].id, pages[1].id], [pages[3].id], [pages[4].id, pages[2].id]])
        #expect(model.letters[1].title == "Jahresabrechnung 2026")

        // Dropped in front of a letter's first page, pages join that letter.
        model.move([pages[1].id], before: pages[3].id)
        #expect(model.letters.map(\.pages.count) == [1, 2, 2])

        model.setStartsLetter(pages[4].id, false)
        model.setStartsLetter(pages[2].id, true)
        #expect(model.letters.map(\.pages.count) == [1, 3, 1])
        // Deleting a letter's first page keeps the rest of it a letter of its own.
        model.delete([pages[1].id])
        #expect(model.letters.map { $0.pages.map(\.id) } == [[pages[0].id], [pages[3].id, pages[4].id], [pages[2].id]])
    }
}

/// A rendered page with lines at paper positions (mm from left/top), as the scanner would deliver it.
private func renderedPage(_ lines: [(String, Double, Double)]) throws -> SinglePagePDF {
    try syntheticPage { ctx in
        let font = CTFontCreateWithName("Helvetica" as CFString, 11, nil)
        for (text, left, top) in lines {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [kCTFontAttributeName as NSAttributedString.Key: font]))
            ctx.textPosition = CGPoint(x: left / 210 * 595, y: (1 - top / 297) * 842)
            CTLineDraw(line, ctx)
        }
    }
}

@MainActor @Suite struct LetterDetectionEndToEndTests {
    @Test func findsLettersInRecognisedStack() async throws {
        let body = (0..<6).map { ("Hiermit teilen wir Ihnen die neuen Beiträge für das kommende Jahr mit, Zeile \($0).", 25.0, 120.0 + Double($0) * 8) }
        func letter(_ sender: String, _ subject: String, pages: Int) throws -> [SinglePagePDF] {
            let first = try renderedPage([
                ("\(sender) · Postfach 10 · 10115 Berlin", 25, 48),
                ("Erika Mustermann", 25, 58), ("Beispielstraße 5", 25, 63), ("54321 Beispielstadt", 25, 68),
                ("Betreff: \(subject)", 25, 105),
            // A one-page letter has no page number: only its address field tells.
            ] + body + (pages > 1 ? [("Seite 1 von \(pages)", 160, 285)] : []))
            let rest = try (1..<pages).map { try renderedPage(body + [("Seite \($0 + 1) von \(pages)", 160, 285)]) }
            return [first] + rest
        }
        let stack = try letter("Stadtwerke Musterstadt", "Jahresabrechnung Strom", pages: 2)
            + letter("Finanzamt Musterstadt", "Bescheid über Einkommensteuer", pages: 3)
            + letter("Krankenkasse Beispiel", "Beitragsanpassung", pages: 1)
        let processed = await PageProcessor.analyse(stack.compactMap { $0.document.dataRepresentation() },
                                                    options: ProcessingOptions(deskew: false, autoRotate: false, recognizeText: true))
        let model = PageModel(pages: processed.compactMap(Page.init))
        #expect(model.detectLetters() == 3)
        #expect(model.letters.map(\.pages.count) == [2, 3, 1])
        #expect(model.letters.map(\.title) == ["Jahresabrechnung Strom", "Bescheid über Einkommensteuer", "Beitragsanpassung"])
    }
}

@MainActor @Suite struct LetterMoveTests {
    /// Regression: a page dragged from letter 2 onto letter 1's free space must land at the end
    /// of letter 1, not at the end of the document.
    @Test func movingAfterAPageKeepsItInThatLetter() throws {
        let pages = try (0..<5).map { _ in Page(original: try syntheticPage()) }
        let model = PageModel(pages: pages)
        model.setStartsLetter(pages[2].id, true)
        model.setStartsLetter(pages[4].id, true)

        model.move([pages[3].id], after: pages[1].id)
        #expect(model.letters.map { $0.pages.map(\.id) } == [[pages[0].id, pages[1].id, pages[3].id], [pages[2].id], [pages[4].id]])

        // Letter 2 was only that page: it merges into letter 1 and no page goes missing.
        model.move([pages[2].id], after: pages[0].id)
        #expect(model.pages.count == 5)
        #expect(model.letters.map { $0.pages.map(\.id) } == [[pages[0].id, pages[2].id, pages[1].id, pages[3].id], [pages[4].id]])

        model.insert([try Page(original: syntheticPage())], after: pages[3].id)
        #expect(model.letters.map(\.pages.count) == [5, 1])
    }
}
