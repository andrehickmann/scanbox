import CoreGraphics
import Foundation
import PDFKit

/// Straightens pages that went through the feeder at a slight angle.
public enum Deskew {
    /// Smaller angles are left alone; they are invisible and not worth touching the page.
    public static let minimumAngle = 0.2
    public static let maximumAngle = 5.0

    /// Skew of the text lines in degrees, counter-clockwise positive (PDF space, y up).
    /// Nil if the page has too little ink to tell (blank or nearly blank).
    ///
    /// Projection profile: for each candidate angle, dark pixels are binned by their distance
    /// along the page's vertical axis; aligned text lines give the sharpest (highest-variance) profile.
    public static func angle(of single: SinglePagePDF) -> Double? {
        guard let bitmap = GrayBitmap(single, dpi: 100) else { return nil }
        let marginX = bitmap.width * 5 / 100, marginY = bitmap.height * 5 / 100
        let centerX = Double(bitmap.width) / 2, centerY = Double(bitmap.height) / 2
        var xs: [Double] = [], ys: [Double] = []
        for row in marginY..<(bitmap.height - marginY) {
            for column in marginX..<(bitmap.width - marginX) where bitmap[column, row] < 128 {
                xs.append(Double(column) - centerX)
                ys.append(centerY - Double(row))
            }
        }
        guard xs.count >= 500 else { return nil }

        let binCount = bitmap.height * 2
        var bins = [Int](repeating: 0, count: binCount)
        func score(_ degrees: Double) -> Double {
            let radians = degrees * .pi / 180
            let cosine = cos(radians), sine = sin(radians)
            for index in bins.indices { bins[index] = 0 }
            for index in xs.indices {
                let bin = Int(ys[index] * cosine - xs[index] * sine) + bitmap.height
                if bin >= 0, bin < binCount { bins[bin] += 1 }
            }
            return bins.reduce(0) { $0 + Double($1 * $1) }
        }
        func best(in candidates: StrideThrough<Double>, start: (angle: Double, score: Double)) -> (angle: Double, score: Double) {
            candidates.reduce(start) { current, angle in
                let value = score(angle)
                return value > current.score ? (angle, value) : current
            }
        }
        let coarse = best(in: stride(from: -maximumAngle, through: maximumAngle, by: 0.25), start: (0, score(0)))
        let fine = best(in: stride(from: coarse.angle - 0.25, through: coarse.angle + 0.25, by: 0.02), start: coarse)
        return fine.angle
    }

    /// The page drawn again, rotated by `-angle` around its centre on the same media box,
    /// with white corners. The scan image is embedded again, not re-rasterised.
    public static func straightened(_ single: SinglePagePDF, by angle: Double) -> SinglePagePDF? {
        var box = single.page.bounds(for: .mediaBox)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { return nil }
        context.beginPDFPage(nil)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(box)
        context.translateBy(x: box.midX, y: box.midY)
        context.rotate(by: -angle * .pi / 180)
        context.translateBy(x: -box.midX, y: -box.midY)
        withExtendedLifetime(single.document) { single.page.draw(with: .mediaBox, to: context) }
        context.endPDFPage()
        context.closePDF()
        return PDFDocument(data: data as Data).map(SinglePagePDF.init(document:))
    }

    /// Detects and corrects skew. Returns the page unchanged (angle 0) if it is straight enough or blank.
    public static func straighten(_ single: SinglePagePDF) -> (page: SinglePagePDF, angle: Double) {
        guard let angle = angle(of: single), abs(angle) >= minimumAngle,
              let straight = straightened(single, by: angle)
        else { return (single, 0) }
        return (straight, angle)
    }
}
