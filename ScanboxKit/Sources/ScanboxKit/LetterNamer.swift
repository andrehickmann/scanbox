import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Sender, subject and date of a letter, as read by the on-device language model.
public struct LetterName: Sendable, Equatable {
    public var sender: String
    public var subject: String
    /// The date the letter was written, if the model found one.
    public var date: Date?

    public init(sender: String, subject: String, date: Date? = nil) {
        self.sender = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        self.subject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        self.date = date
    }

    /// "Sender – Subject"; just the subject if it already names the sender.
    public var title: String {
        if sender.isEmpty || subject.localizedCaseInsensitiveContains(sender) { return subject }
        if subject.isEmpty || sender.localizedCaseInsensitiveContains(subject) { return sender }
        return "\(sender) – \(subject)"
    }
}

/// Suggests a letter's title and date with Apple's on-device model (macOS 26 with Apple Intelligence).
/// Nothing leaves the Mac; without the model the rule-based title from `TextRecognition` stays.
public enum LetterNamer {
    public enum Status: Sendable, Equatable {
        case ready
        /// Apple Intelligence is on, the model is still downloading.
        case preparing
        case appleIntelligenceOff
        case unsupported
    }

    public static var status: Status {
        #if canImport(FoundationModels)
        if #available(macOS 26, iOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return .ready
            case .unavailable(.modelNotReady): return .preparing
            case .unavailable(.appleIntelligenceNotEnabled): return .appleIntelligenceOff
            default: return .unsupported
            }
        }
        #endif
        return .unsupported
    }

    /// Reads the letter's text (top to bottom, first pages only) and returns its name, or nil if the
    /// model is unavailable, refuses (guardrails) or fails. `recipient` keeps the model from taking
    /// the addressee for the sender.
    public static func name(_ pages: [[OCRLine]], recipient: String) async -> LetterName? {
        #if canImport(FoundationModels)
        if #available(macOS 26, iOS 26, *), status == .ready {
            let excerpt = text(of: pages)
            guard !excerpt.isEmpty else { return nil }
            let recipientHint = recipient.isEmpty ? "" : ", den \(recipient) erhalten hat. Er ist der Empfänger, nie der Absender"
            let session = LanguageModelSession(instructions: """
                Du liest den per Texterkennung erfassten Text eines Briefs\(recipientHint). \
                Bestimme Absender, Thema und Datum des Briefs. Zeilen wie Frankiervermerke („Deutsche Post“, \
                „Entgelt bezahlt“) oder Rücksendeangaben sind nicht das Thema.
                """)
            guard let info = try? await session.respond(to: "Brieftext:\n\(excerpt)", generating: LetterInfo.self).content else { return nil }
            let name = LetterName(sender: info.sender, subject: info.subject, date: date(from: info.date))
            return name.title.isEmpty ? nil : name
        }
        #endif
        return nil
    }

    /// The model reads about 4,000 tokens; the first two pages hold sender, date and subject.
    static func text(of pages: [[OCRLine]], limit: Int = 2500) -> String {
        let text = pages.prefix(2)
            .map { lines in lines.sorted { $0.uprightBox.maxY > $1.uprightBox.maxY }.map(\.text).joined(separator: "\n") }
            .joined(separator: "\n")
        return String(text.prefix(limit))
    }

    private static let months = ["januar", "februar", "märz", "april", "mai", "juni", "juli",
                                 "august", "september", "oktober", "november", "dezember"]

    /// Asked for yyyy-MM-dd, the model sometimes answers "26.11.2026" or "26. November 2026".
    static func date(from text: String) -> Date? {
        let text = text.lowercased()
        var parts: (year: Int, month: Int, day: Int)?
        if let match = text.firstMatch(of: /(\d{4})-(\d{1,2})-(\d{1,2})/) {
            parts = (Int(match.1)!, Int(match.2)!, Int(match.3)!)
        } else if let match = text.firstMatch(of: /(\d{1,2})\.\s*(\d{1,2})\.\s*(\d{4})/) {
            parts = (Int(match.3)!, Int(match.2)!, Int(match.1)!)
        } else if let match = text.firstMatch(of: /(\d{1,2})\.?\s*(\p{L}+)\s+(\d{4})/),
                  let month = months.firstIndex(of: String(match.2)) {
            parts = (Int(match.3)!, month + 1, Int(match.1)!)
        }
        guard let parts, (1900...2100).contains(parts.year), (1...12).contains(parts.month), (1...31).contains(parts.day) else { return nil }
        let calendar = Calendar(identifier: .gregorian)
        let components = DateComponents(year: parts.year, month: parts.month, day: parts.day)
        // Rejects 31.02. instead of rolling it over into March.
        guard components.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: components)
    }
}

#if canImport(FoundationModels)
@available(macOS 26, iOS 26, *)
@Generable
struct LetterInfo {
    @Guide(description: "Absender des Briefs: Firma, Behörde oder Person, kurz und ohne Rechtsform wie GmbH oder AG")
    var sender: String
    @Guide(description: "Worum es im Brief geht, 2 bis 6 Wörter, wie ein Aktenbetreff, z. B. 'Beitragsrechnung Oktober 2026'")
    var subject: String
    @Guide(description: "Datum des Briefs im Format JJJJ-MM-TT, leer wenn keins zu finden ist")
    var date: String
}
#endif
