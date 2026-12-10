import ImageIO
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
        // Drawn into a PDF context rather than via PDFPage(image:), which takes NSImage or UIImage.
        guard let source = CGImageSourceCreateWithData(document.data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return [] }
        let scale = 72 / CGFloat(resolution)
        var box = CGRect(x: 0, y: 0, width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return [] }
        context.beginPDFPage(nil)
        context.draw(image, in: box)
        context.endPDFPage()
        context.closePDF()
        return PDFDocument(data: data as Data).map { [SinglePagePDF(document: $0)] } ?? []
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

/// What to do with each scanned page besides decoding it.
public struct ProcessingOptions: Sendable {
    public var deskew = true
    /// Turn pages upright (90°/180°) when the text clearly reads another way.
    public var autoRotate = true
    /// Recognise text for the invisible text layer and the title suggestion.
    public var recognizeText = true

    public init(deskew: Bool = true, autoRotate: Bool = true, recognizeText: Bool = true) {
        self.deskew = deskew
        self.autoRotate = autoRotate
        self.recognizeText = recognizeText
    }
}

/// Result of the per-page analysis, as plain data so it can cross from background work to the UI.
public struct ProcessedPage: Sendable {
    /// Single-page PDF as scanned.
    public var original: Data
    /// Single-page PDF straightened by `skew`, nil if the page needed no straightening.
    public var straightened: Data?
    public var skew: Double
    public var inkRatio: Double
    /// Clockwise rotation that turns the page upright, nil if unknown or not checked.
    public var uprightRotation: Int?
    /// Recognised text of the straightened page, nil if not recognised.
    public var text: [OCRLine]?
}

public enum PageProcessor {
    /// Below this share of dark pixels a page is treated as empty and not analysed further.
    static let nearlyBlank = 0.0005

    /// Decodes a scanned document and analyses every page: ink (blank detection), orientation,
    /// skew and text. Runs off the caller's actor: about 1 s per page with everything on.
    @concurrent
    public static func process(_ document: ScannedDocument, resolution: Int, options: ProcessingOptions) async -> [ProcessedPage] {
        PageDecoder.pages(from: document, resolution: resolution).compactMap { analyse($0, options: options) }
    }

    /// Analyses pages of an existing PDF (editor actions "Begradigen" and "Aufrichten").
    @concurrent
    public static func analyse(_ pages: [Data], options: ProcessingOptions) async -> [ProcessedPage] {
        pages.compactMap { PDFDocument(data: $0).map(SinglePagePDF.init(document:)) }.compactMap { analyse($0, options: options) }
    }

    private static func analyse(_ page: SinglePagePDF, options: ProcessingOptions) -> ProcessedPage? {
        guard let original = page.document.dataRepresentation() else { return nil }
        let ink = BlankPageDetector.inkRatio(of: page)
        guard ink >= nearlyBlank else {
            return ProcessedPage(original: original, straightened: nil, skew: 0, inkRatio: ink, uprightRotation: nil, text: nil)
        }
        var rotation: Int?
        if options.autoRotate || options.recognizeText, let image = GrayBitmap(page, dpi: 100)?.cgImage {
            rotation = TextRecognition.uprightRotation(of: image)
        }
        let result = options.deskew ? Deskew.straighten(page, textIsVertical: (rotation ?? 0) % 180 != 0) : (page: page, angle: 0)
        var text: [OCRLine]?
        if options.recognizeText, let image = GrayBitmap(result.page, dpi: 200)?.cgImage {
            text = TextRecognition.recognize(image, rotation: rotation ?? 0)
        }
        return ProcessedPage(
            original: original,
            straightened: result.angle == 0 ? nil : result.page.document.dataRepresentation(),
            skew: result.angle,
            inkRatio: ink,
            uprightRotation: options.autoRotate ? rotation : nil,
            text: text
        )
    }
}
