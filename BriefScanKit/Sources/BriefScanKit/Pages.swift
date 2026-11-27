import AppKit
import PDFKit

/// Merges two ADF passes of a stack that was flipped like a book page:
/// F1, Bn, F2, Bn-1, …, Fn, B1 (backs are scanned last sheet first).
/// With unequal counts (only after the user confirms) pairs are formed from the top and leftovers appended.
public func interleave<T>(fronts: [T], backs: [T]) -> [T] {
    let backs = Array(backs.reversed())
    var result: [T] = []
    for i in 0..<max(fronts.count, backs.count) {
        if i < fronts.count { result.append(fronts[i]) }
        if i < backs.count { result.append(backs[i]) }
    }
    return result
}

/// One scanned page inside its own PDFDocument. PDFKit only weakly links a page to its document
/// and refuses to draw an orphaned page, so the document has to travel with the page.
public struct SinglePagePDF {
    public let document: PDFDocument

    public init(document: PDFDocument) { self.document = document }

    public init(page: PDFPage) {
        let document = PDFDocument()
        document.insert(page, at: 0)
        self.document = document
    }

    public var page: PDFPage { document.page(at: 0)! }
}

public enum PageDecoder {
    /// Turns one scanned document into pages. PDFs may hold several pages;
    /// a JPEG becomes one page sized by `resolution`.
    public static func pages(from document: ScannedDocument, resolution: Int) -> [SinglePagePDF] {
        if document.data.starts(with: Data("%PDF".utf8)), let pdf = PDFDocument(data: document.data) {
            if pdf.pageCount == 1 { return [SinglePagePDF(document: pdf)] }
            // Re-parse per page instead of PDFPage.copy(): copies lose their document and won't draw.
            return (0..<pdf.pageCount).compactMap { index in
                guard let single = PDFDocument(data: document.data) else { return nil }
                for other in (0..<single.pageCount).reversed() where other != index { single.removePage(at: other) }
                return SinglePagePDF(document: single)
            }
        }
        guard let image = NSImage(data: document.data),
              let pixels = image.representations.first.map({ CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) })
        else { return [] }
        let scale = 72 / CGFloat(resolution)
        let box = CGRect(x: 0, y: 0, width: pixels.width * scale, height: pixels.height * scale)
        return PDFPage(image: image, options: [.mediaBox: box]).map { [SinglePagePDF(page: $0)] } ?? []
    }
}

/// 8-bit grayscale rendering of a page on white. Row 0 is the top of the page.
struct GrayBitmap {
    let pixels: [UInt8]
    let width: Int
    let height: Int

    init?(_ single: SinglePagePDF, dpi: Double) {
        let page = single.page
        let bounds = page.bounds(for: .mediaBox)
        let scale = dpi / 72
        let width = Int(bounds.width * scale), height = Int(bounds.height * scale)
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        withExtendedLifetime(single.document) { page.draw(with: .mediaBox, to: context) }
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        pixels = Array(UnsafeBufferPointer(start: data, count: width * height))
        self.width = width
        self.height = height
    }

    subscript(x: Int, y: Int) -> UInt8 { pixels[y * width + x] }
}

public enum BlankPageDetector {
    public static let defaultThreshold = 0.003

    /// Share of dark pixels (< 160/255) at 100 dpi, ignoring a 4 % margin on every side.
    public static func inkRatio(of single: SinglePagePDF) -> Double {
        guard let bitmap = GrayBitmap(single, dpi: 100) else { return 0 }
        let marginX = bitmap.width * 4 / 100, marginY = bitmap.height * 4 / 100
        var dark = 0, total = 0
        for y in marginY..<(bitmap.height - marginY) {
            for x in marginX..<(bitmap.width - marginX) {
                if bitmap[x, y] < 160 { dark += 1 }
                total += 1
            }
        }
        return total == 0 ? 0 : Double(dark) / Double(total)
    }

    public static func isBlank(_ single: SinglePagePDF, threshold: Double = defaultThreshold) -> Bool {
        inkRatio(of: single) < threshold
    }
}
