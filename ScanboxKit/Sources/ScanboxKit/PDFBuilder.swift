import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Size presets for saving. Re-rendering drops an existing text layer; the builder adds a new
/// one from text recognition when that is enabled.
public enum Compression: String, CaseIterable, Sendable, Codable {
    case original, medium, small

    var dpi: Double? { switch self { case .original: nil; case .medium: 200; case .small: 150 } }
    var jpegQuality: Double { self == .small ? 0.5 : 0.7 }
    var grayscale: Bool { self == .small }
}

/// One page to write: a single-page PDF plus the editor's extra clockwise rotation.
public struct ExportPage: Sendable {
    public var pdf: Data
    public var rotation: Int
    /// Text recognised during scanning, in the coordinates of `pdf`. Nil: not recognised yet.
    public var text: [OCRLine]?

    public init(pdf: Data, rotation: Int = 0, text: [OCRLine]? = nil) {
        self.pdf = pdf
        self.rotation = rotation
        self.text = text
    }
}

public enum PDFBuilder {
    /// Writes all pages into one PDF. Rotation is baked into the page content (so text layer,
    /// thumbnails and every viewer agree), `compression` re-renders pages as JPEG, and with
    /// `recognizeText` every page without a text layer gets an invisible one.
    @concurrent
    public static func build(_ pages: [ExportPage], title: String?, compression: Compression = .original,
                             recognizeText: Bool = false, progress: (@Sendable (Int) -> Void)? = nil) async -> Data? {
        let data = NSMutableData()
        var info: [CFString: Any] = [kCGPDFContextCreator: "Scanbox"]
        if let title, !title.isEmpty { info[kCGPDFContextTitle] = title }
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: nil, info as CFDictionary)
        else { return nil }

        for (index, page) in pages.enumerated() {
            guard let source = CGPDFDocument(CGDataProvider(data: page.pdf as CFData)!), let cgPage = source.page(at: 1) else { continue }
            let box = cgPage.getBoxRect(.mediaBox)
            let rotation = ((Int(cgPage.rotationAngle) + page.rotation) % 360 + 360) % 360
            let sideways = rotation % 180 != 0
            var output = CGRect(x: 0, y: 0, width: sideways ? box.height : box.width, height: sideways ? box.width : box.height)
            let pageInfo = [kCGPDFContextMediaBox: Data(bytes: &output, count: MemoryLayout<CGRect>.size)] as CFDictionary
            context.beginPDFPage(pageInfo)

            // Maps the stored page (its media box) onto the upright output page.
            let upright = uprightTransform(box: box, rotation: rotation)
            let hasText = !(textOf(page.pdf)?.isEmpty ?? true)
            if let dpi = compression.dpi, let image = rendered(cgPage, transform: upright, size: output.size, dpi: dpi, compression: compression) {
                context.draw(image, in: output)
            } else {
                context.saveGState()
                context.concatenate(upright)
                context.drawPDFPage(cgPage)
                context.restoreGState()
            }

            // Re-rendering loses existing text, so it needs a new layer as well.
            var lines = page.text
            if lines == nil, recognizeText, !hasText || compression != .original {
                lines = recognize(cgPage, box: box)
            }
            if let lines, !lines.isEmpty, recognizeText || page.text != nil {
                context.saveGState()
                context.concatenate(upright)
                drawInvisible(lines, in: box, context: context)
                context.restoreGState()
            }

            context.endPDFPage()
            progress?(index + 1)
        }
        context.closePDF()
        return data as Data
    }

    /// Re-renders an existing PDF file (the "Verkleinern …" action).
    @concurrent
    public static func compress(_ file: Data, compression: Compression, recognizeText: Bool) async -> Data? {
        let pages = PageDecoder.pages(from: ScannedDocument(data: file, contentType: "application/pdf"), resolution: 300)
            .compactMap { $0.document.dataRepresentation() }
            .map { ExportPage(pdf: $0) }
        let title = CGPDFDocument(CGDataProvider(data: file as CFData)!)?.info.flatMap { info -> String? in
            var value: CGPDFStringRef?
            guard CGPDFDictionaryGetString(info, "Title", &value), let value else { return nil }
            return CGPDFStringCopyTextString(value) as String?
        }
        return await build(pages, title: title, compression: compression, recognizeText: recognizeText)
    }

    static func uprightTransform(box: CGRect, rotation: Int) -> CGAffineTransform {
        let move = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        let w = box.width, h = box.height
        let turn: CGAffineTransform = switch rotation {
        case 90: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)    // clockwise
        case 180: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case 270: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        default: .identity
        }
        return move.concatenating(turn)
    }

    private static func rendered(_ page: CGPDFPage, transform: CGAffineTransform, size: CGSize, dpi: Double, compression: Compression) -> CGImage? {
        let scale = dpi / 72
        let width = Int(size.width * scale), height = Int(size.height * scale)
        let space = compression.grayscale ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!
        let alpha = compression.grayscale ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: alpha)
        else { return nil }
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
        bitmap.interpolationQuality = .high
        bitmap.scaleBy(x: scale, y: scale)
        bitmap.concatenate(transform)
        bitmap.drawPDFPage(page)
        guard let raw = bitmap.makeImage() else { return nil }

        // A CGImage decoded from JPEG data is embedded as-is (DCT) by the PDF context.
        let jpeg = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, raw, [kCGImageDestinationLossyCompressionQuality: compression.jpegQuality,
                                                      kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        guard CGImageDestinationFinalize(destination), let source = CGImageSourceCreateWithData(jpeg, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func textOf(_ pdf: Data) -> String? {
        guard let document = PDFDocument(data: pdf) else { return nil }
        return document.page(at: 0)?.string
    }

    private static func recognize(_ page: CGPDFPage, box: CGRect) -> [OCRLine] {
        guard let image = grayImage(page, box: box, dpi: 200) else { return [] }
        let rotation = TextRecognition.uprightRotation(of: image) ?? 0
        return TextRecognition.recognize(image, rotation: rotation)
    }

    private static func grayImage(_ page: CGPDFPage, box: CGRect, dpi: Double) -> CGImage? {
        let scale = dpi / 72
        let width = Int(box.width * scale), height = Int(box.height * scale)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        return context.makeImage()
    }

    /// Text render mode 3 (invisible): selectable and searchable, but not drawn.
    /// Each line is stretched to its recognised box so selection lines up with the scan.
    static func drawInvisible(_ lines: [OCRLine], in box: CGRect, context: CGContext) {
        context.setTextDrawingMode(.invisible)
        for line in lines {
            let r = CGRect(x: box.minX + line.box.minX * box.width, y: box.minY + line.box.minY * box.height,
                           width: line.box.width * box.width, height: line.box.height * box.height)
            let vertical = line.angle % 180 != 0
            let length = vertical ? r.height : r.width, thickness = vertical ? r.width : r.height
            guard length > 1, thickness > 1 else { continue }
            let font = CTFontCreateWithName("Helvetica" as CFString, thickness * 0.8, nil)
            let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: line.text, attributes: [kCTFontAttributeName as NSAttributedString.Key: font]))
            let width = CTLineGetTypographicBounds(ctLine, nil, nil, nil)
            guard width > 0 else { continue }

            // Baseline start in the reading direction, a little above the box's lower edge.
            let lift = thickness * 0.22
            let (origin, radians): (CGPoint, CGFloat) = switch line.angle {
            case 90: (CGPoint(x: r.maxX - lift, y: r.minY), .pi / 2)
            case 180: (CGPoint(x: r.maxX, y: r.maxY - lift), .pi)
            case 270: (CGPoint(x: r.minX + lift, y: r.maxY), -.pi / 2)
            default: (CGPoint(x: r.minX, y: r.minY + lift), 0)
            }
            context.saveGState()
            context.translateBy(x: origin.x, y: origin.y)
            context.rotate(by: radians)
            context.scaleBy(x: length / width, y: 1)
            context.textPosition = .zero
            CTLineDraw(ctLine, context)
            context.restoreGState()
        }
    }
}
