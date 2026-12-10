import Foundation

/// Finds where one letter ends and the next begins in a stack scanned in one go.
/// Works only on text already recognised during the scan; pages without text never start a letter.
public enum LetterDetection {
    /// Pages that start a new letter. The first counted page is never returned: it starts the document anyway.
    /// Hidden pages (blank backs) are skipped. In a duplex scan a letter can only start on a front ("V…").
    public static func starts(in pages: [Page]) -> Set<Page.ID> {
        let isDuplex = pages.contains { $0.label.hasPrefix("R") }
        let candidates = pages.filter { !$0.isHidden && (!isDuplex || $0.label.hasPrefix("V")) }
        return Set(candidates.dropFirst().filter { $0.text.map(startsLetter) ?? false }.map(\.id))
    }

    /// True if the page looks like the first page of a letter. A page number decides on its own
    /// ("Seite 1 von 3" yes, "Seite 2" no); otherwise an address field with postcode and town does.
    static func startsLetter(_ lines: [OCRLine]) -> Bool {
        if let number = pageNumber(in: lines) { return number == 1 }
        return hasAddressField(lines)
    }

    private static let pageNumberPatterns = [
        // "Seite 1 von 3" anywhere, e.g. in a footer next to the customer number.
        try! NSRegularExpression(pattern: #"\b(?:Seite|Blatt|Page)\s+(\d{1,3})\s*(?:von|/|of)\s*\d{1,3}\b"#, options: .caseInsensitive),
        // A bare "Seite 2" only on a line of its own, so "siehe Seite 2" in the text does not count.
        try! NSRegularExpression(pattern: #"^\s*(?:Seite|Blatt|Page)\s+(\d{1,3})\s*$"#, options: .caseInsensitive),
        // "1/3" or "1 / 3" on a line of its own, or "- 2 -".
        try! NSRegularExpression(pattern: #"^\s*(\d{1,3})\s*/\s*\d{1,3}\s*$"#),
        try! NSRegularExpression(pattern: #"^\s*[-–]\s*(\d{1,3})\s*[-–]\s*$"#),
    ]

    static func pageNumber(in lines: [OCRLine]) -> Int? {
        for line in lines {
            let text = line.text, range = NSRange(text.startIndex..., in: text)
            for pattern in pageNumberPatterns {
                if let match = pattern.firstMatch(in: text, range: range), let number = Range(match.range(at: 1), in: text).flatMap({ Int(text[$0]) }) {
                    return number
                }
            }
        }
        return nil
    }

    private static let postcodeTown = try! NSRegularExpression(pattern: #"^\s*(?:D\s*-\s*)?\d{5}\s+\p{Lu}"#)

    /// Address field after DIN 5008 (forms A and B): 20–105 mm from the left, 27–90 mm from the top
    /// of an A4 page. Checked with some slack, on the page as seen upright.
    // ponytail: assumes A4 portrait letters; add other layouts if foreign letters get missed.
    static func hasAddressField(_ lines: [OCRLine]) -> Bool {
        lines.contains { line in
            let box = line.uprightBox, text = line.text
            return box.minX < 0.3 && box.maxX < 0.6 && box.midY > 0.6 && box.midY < 0.92
                && postcodeTown.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
    }
}
