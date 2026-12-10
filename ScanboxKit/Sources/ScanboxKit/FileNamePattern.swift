import Foundation

public enum FileNamePattern {
    /// Files sort by the date the letter was written, falling back to the scan date.
    public static let standard = "{briefdatum}_{titel}"

    /// File name for a new PDF, e.g. `2026-11-27_Finanzamt.pdf`.
    /// Tokens: `{datum}` (yyyy-MM-dd), `{uhrzeit}` (HHmm), `{briefdatum}` (the letter's own date as
    /// yyyy-MM-dd, `{datum}` if unknown), `{titel}`. An empty title drops its separators.
    public static func fileName(pattern: String = standard, title: String, date: Date = Date(), letterDate: Date? = nil) -> String {
        let calendar = Calendar(identifier: .gregorian)
        func dayString(_ date: Date) -> String {
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        }
        let day = dayString(date)
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let time = String(format: "%02d%02d", parts.hour ?? 0, parts.minute ?? 0)
        let cleanTitle = title
            .components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters).union(.newlines))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)

        var name = pattern
            .replacingOccurrences(of: "{datum}", with: day)
            .replacingOccurrences(of: "{uhrzeit}", with: time)
            .replacingOccurrences(of: "{briefdatum}", with: letterDate.map(dayString) ?? day)
            .replacingOccurrences(of: "{titel}", with: cleanTitle)
        // Collapse separators left behind by an empty token ("2026-11-27_1405_" → "2026-11-27_1405").
        while let range = name.range(of: #"[_ ]{2,}"#, options: .regularExpression) {
            name.replaceSubrange(range, with: String(name[range].first!))
        }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: "_- ."))
        if name.isEmpty { name = "\(day)_\(time)" }
        return name + ".pdf"
    }

    /// `name` inside `folder`, with " 2", " 3" … appended if a file of that name exists.
    public static func uniqueURL(for name: String, in folder: URL) -> URL {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var url = folder.appending(path: name)
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appending(path: "\(base) \(counter).\(ext)")
            counter += 1
        }
        return url
    }
}
