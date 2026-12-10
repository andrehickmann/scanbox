import Foundation
import Testing
@testable import ScanboxKit

@Suite struct LetterNamerTests {
    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: month, day: day))!
    }

    @Test func readsTheDateFormatsTheModelAnswersWith() {
        #expect(LetterNamer.date(from: "2026-11-26") == day(2026, 11, 26))
        #expect(LetterNamer.date(from: "26.11.2026") == day(2026, 11, 26))
        #expect(LetterNamer.date(from: "3. März 2026") == day(2026, 3, 3))
        #expect(LetterNamer.date(from: "") == nil)
        #expect(LetterNamer.date(from: "2026-02-31") == nil)
        #expect(LetterNamer.date(from: "unbekannt") == nil)
    }

    @Test func titleJoinsSenderAndSubjectWithoutRepeating() {
        #expect(LetterName(sender: "Stadtwerke Musterstadt", subject: "Schlussrechnung").title == "Stadtwerke Musterstadt – Schlussrechnung")
        #expect(LetterName(sender: "AOK", subject: "AOK Beitragsbescheid").title == "AOK Beitragsbescheid")
        #expect(LetterName(sender: "Finanzamt Musterstadt", subject: "Finanzamt").title == "Finanzamt Musterstadt")
        #expect(LetterName(sender: " ", subject: "Kündigung").title == "Kündigung")
    }

    @Test func textRunsTopToBottomOverTheFirstTwoPages() {
        func line(_ text: String, y: Double) -> OCRLine { OCRLine(text: text, box: CGRect(x: 0.1, y: y, width: 0.5, height: 0.02), angle: 0) }
        let pages = [[line("unten", y: 0.1), line("oben", y: 0.9)], [line("Seite 2", y: 0.5)], [line("Seite 3", y: 0.5)]]
        #expect(LetterNamer.text(of: pages) == "oben\nunten\nSeite 2")
        #expect(LetterNamer.text(of: pages, limit: 4) == "oben")
    }
}
