import CoreGraphics
import Foundation
import Vision

/// One recognised text line, positioned on the page as stored (before any editor rotation).
public struct OCRLine: Sendable, Equatable, Codable {
    public var text: String
    /// Bounding box normalised to the page (0…1, origin bottom left).
    public var box: CGRect
    /// Reading direction in degrees counter-clockwise: 0 for an upright page, 90 if the text runs upwards.
    public var angle: Int

    public init(text: String, box: CGRect, angle: Int) {
        self.text = text
        self.box = box
        self.angle = angle
    }

    /// The box as seen on the page turned upright (by `angle` clockwise).
    var uprightBox: CGRect {
        let b = box
        switch angle {
        case 90: return CGRect(x: b.minY, y: 1 - b.maxX, width: b.height, height: b.width)
        case 180: return CGRect(x: 1 - b.maxX, y: 1 - b.maxY, width: b.width, height: b.height)
        case 270: return CGRect(x: 1 - b.maxY, y: b.minX, width: b.height, height: b.width)
        default: return b
        }
    }
}

public enum TextRecognition {
    public static let languages = ["de-DE", "en-US"]

    /// Clockwise rotation (0, 90, 180, 270) that turns the page upright, or nil if the page
    /// has too little text to tell. Reads the page in all four orientations with the fast
    /// recogniser and counts tokens that look like real words: read sideways it finds nothing,
    /// read upside down it returns letter salad ("uaonJg uauaiipunaJi") at the same confidence,
    /// so confidence alone cannot tell 0° from 180°. On a close call nothing is turned.
    public static func uprightRotation(of image: CGImage) -> Int? {
        let scores = [0, 90, 180, 270].map { rotation -> (rotation: Int, words: Int) in
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .fast
            request.usesLanguageCorrection = false
            try? VNImageRequestHandler(cgImage: image, orientation: orientation(forClockwise: rotation)).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            return (rotation, wordLikeTokens(in: text))
        }
        .sorted { $0.words > $1.words }
        guard let best = scores.first, best.words >= 5, Double(best.words) >= 1.5 * Double(scores[1].words) else { return nil }
        return best.rotation
    }

    private static let wordPattern = try! NSRegularExpression(pattern: #"^[A-ZÄÖÜ]?[a-zäöüß]{2,}[.,:;!?)]?$"#)

    static func wordLikeTokens(in text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).filter { token in
            let token = String(token)
            return wordPattern.firstMatch(in: token, range: NSRange(token.startIndex..., in: token)) != nil
        }.count
    }

    /// Accurate text recognition of a page image whose content needs `rotation` (clockwise) to be upright.
    public static func recognize(_ image: CGImage, rotation: Int = 0) -> [OCRLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: image, orientation: orientation(forClockwise: rotation)).perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return OCRLine(text: text, box: pageBox(fromUpright: observation.boundingBox, rotation: rotation), angle: rotation)
        }
    }

    /// Vision reports boxes in the upright image; map them back onto the page as stored.
    static func pageBox(fromUpright b: CGRect, rotation: Int) -> CGRect {
        switch rotation {
        case 90: return CGRect(x: 1 - b.maxY, y: b.minX, width: b.height, height: b.width)
        case 180: return CGRect(x: 1 - b.maxX, y: 1 - b.maxY, width: b.width, height: b.height)
        case 270: return CGRect(x: b.minY, y: 1 - b.maxX, width: b.height, height: b.width)
        default: return b
        }
    }

    /// `.right` means: the stored image must be turned 90° clockwise to be upright.
    static func orientation(forClockwise rotation: Int) -> CGImagePropertyOrientation {
        switch rotation {
        case 90: .right
        case 180: .down
        case 270: .left
        default: .up
        }
    }

    /// Title suggestion from the first page: the text after "Betreff", otherwise the most
    /// prominent (tallest) line in the upper half that does not look like an address or date.
    public static func suggestTitle(from lines: [OCRLine]) -> String? {
        let ordered = lines.sorted { $0.uprightBox.maxY > $1.uprightBox.maxY }
        if let index = ordered.firstIndex(where: { $0.text.range(of: #"^\s*(Betreff|Betr\.)\s*:?"#, options: [.regularExpression, .caseInsensitive]) != nil }) {
            let rest = ordered[index].text.replacingOccurrences(of: #"^\s*(Betreff|Betr\.)\s*:?\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
            if rest.count >= 3 { return tidy(rest) }
            if index + 1 < ordered.count { return tidy(ordered[index + 1].text) }
        }
        let candidates = ordered.filter { line in
            let box = line.uprightBox, text = line.text
            let digits = text.filter(\.isNumber).count
            return box.minY > 0.4 && text.count >= 8 && text.contains(" ")
                && Double(digits) / Double(text.count) < 0.25
                && text.range(of: #"(@|www\.|https?:|\bTel\b|\bFax\b|stra(ss|ß)e\b|str\.|\bPostfach\b|^\s*(Herrn?|Frau)\b)"#,
                              options: [.regularExpression, .caseInsensitive]) == nil
        }
        return candidates.max { $0.uprightBox.height < $1.uprightBox.height }.map { tidy($0.text) }
    }

    private static func tidy(_ text: String) -> String {
        var title = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ":.,;-")))
        if title.count > 60 { title = String(title.prefix(60)).trimmingCharacters(in: .whitespaces) + "…" }
        return title
    }
}

extension GrayBitmap {
    var cgImage: CGImage? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
