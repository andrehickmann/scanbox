import CoreText
import Foundation
import PDFKit
import Testing
@testable import ScanboxKit

let letterLines = [
    "Stadtwerke Musterstadt GmbH",
    "Musterweg 12, 12345 Musterstadt",
    "Betreff: Ihre Jahresabrechnung Strom",
    "Sehr geehrte Damen und Herren,",
    "anbei erhalten Sie die Abrechnung für das vergangene Jahr.",
    "Bitte prüfen Sie die Angaben und melden Sie sich bei Fragen.",
    "Der Abschlag ändert sich ab dem nächsten Monat.",
    "Mit freundlichen Grüßen",
    "Ihr Kundenservice",
]

/// Upright position (in points) of the subject line in the unrotated letter.
let subjectCenter = CGPoint(x: 297.5, y: 421 + 60)

/// A letter whose text block is turned `degrees` counter-clockwise around the page centre.
func letterPage(turnedBy degrees: Double) throws -> SinglePagePDF {
    try syntheticPage { ctx in
        ctx.translateBy(x: 297.5, y: 421)
        ctx.rotate(by: degrees * .pi / 180)
        let font = CTFontCreateWithName("Helvetica" as CFString, 13, nil)
        for (index, text) in letterLines.enumerated() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [kCTFontAttributeName as NSAttributedString.Key: font]))
            ctx.textPosition = CGPoint(x: -190, y: 120 - Double(index) * 30)
            CTLineDraw(line, ctx)
        }
    }
}

@Suite struct TextRecognitionTests {
    @Test(arguments: [(0.0, 0), (90.0, 90), (180.0, 180), (-90.0, 270)])
    func findsUprightRotationAndMapsBoxes(_ turned: Double, _ expected: Int) throws {
        let page = try letterPage(turnedBy: turned)
        let image = try #require(GrayBitmap(page, dpi: 150)?.cgImage)
        #expect(TextRecognition.uprightRotation(of: image) == expected)

        let lines = TextRecognition.recognize(image, rotation: expected)
        let subject = try #require(lines.first { $0.text.contains("Jahresabrechnung") })
        // Where the subject line's centre ends up on the stored page, normalised.
        let radians = turned * .pi / 180, dx = subjectCenter.x - 297.5, dy = subjectCenter.y - 421
        let expectedCenter = CGPoint(x: (297.5 + dx * cos(radians) - dy * sin(radians)) / 595,
                                     y: (421 + dx * sin(radians) + dy * cos(radians)) / 842)
        // Along the line the centre depends on its length; across it the position is fixed.
        if expected % 180 == 0 {
            #expect(abs(subject.box.midY - expectedCenter.y) < 0.03, "box \(subject.box)")
        } else {
            #expect(abs(subject.box.midX - expectedCenter.x) < 0.03, "box \(subject.box)")
        }
        // Upright, a sideways page is landscape: 595 pt high instead of 842.
        let uprightHeight = expected % 180 == 0 ? 842.0 : 595.0
        #expect(abs(subject.uprightBox.midY - (uprightHeight / 2 + 60) / uprightHeight) < 0.03)
        #expect(subject.angle == expected)
        #expect(TextRecognition.suggestTitle(from: lines) == "Ihre Jahresabrechnung Strom")
    }

    @Test func blankPageHasNoRotation() throws {
        let image = try #require(GrayBitmap(try syntheticPage(), dpi: 100)?.cgImage)
        #expect(TextRecognition.uprightRotation(of: image) == nil)
    }

    @Test func titleFallsBackToProminentLine() {
        let lines = [
            OCRLine(text: "Max Muster · Hauptstraße 1 · 12345 Ort", box: CGRect(x: 0.1, y: 0.85, width: 0.5, height: 0.012), angle: 0),
            OCRLine(text: "Mitteilung über Ihre Beiträge", box: CGRect(x: 0.1, y: 0.6, width: 0.5, height: 0.02), angle: 0),
            OCRLine(text: "Sehr geehrte Frau Muster,", box: CGRect(x: 0.1, y: 0.55, width: 0.3, height: 0.012), angle: 0),
            OCRLine(text: "01.02.2026", box: CGRect(x: 0.7, y: 0.7, width: 0.15, height: 0.03), angle: 0),
        ]
        #expect(TextRecognition.suggestTitle(from: lines) == "Mitteilung über Ihre Beiträge")
    }
}
