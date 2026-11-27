import Foundation
import PDFKit
import Testing
@testable import BriefScanKit

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "xml", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

/// Builds a one-page A4 PDF and lets `draw` paint on it (origin bottom left, points).
private func syntheticPage(_ draw: (CGContext) -> Void = { _ in }) throws -> SinglePagePDF {
    SinglePagePDF(document: try #require(PDFDocument(data: syntheticPDF(pages: 1, draw))))
}

private func syntheticPDF(pages: Int, _ draw: (CGContext) -> Void = { _ in }) -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 595, height: 842)
    let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
    for _ in 0..<pages {
        context.beginPDFPage(nil)
        draw(context)
        context.endPDFPage()
    }
    context.closePDF()
    return data as Data
}

@Suite struct ESCLXMLTests {
    @Test func parsesStatusByLocalName() throws {
        let status = try ScannerStatus(xml: fixture("status"))
        #expect(status == ScannerStatus(state: "Idle", adfState: "ScannerAdfEmpty"))
        #expect(status.isIdle && !status.adfLoaded)
    }

    @Test func ignoresNamespacePrefixes() throws {
        let xml = """
        <a:ScannerStatus xmlns:a="http://schemas.hp.com/imaging/escl/2011/05/03" xmlns:b="http://www.pwg.org/schemas/2010/12/sm">
          <b:State>Processing</b:State><a:AdfState>ScannerAdfLoaded</a:AdfState>
        </a:ScannerStatus>
        """
        let status = try ScannerStatus(xml: Data(xml.utf8))
        #expect(status.state == "Processing" && status.adfLoaded)
    }

    @Test func parsesCapabilities() throws {
        let caps = try ScannerCapabilities(xml: fixture("capabilities"))
        #expect(caps.makeAndModel == "Brother MFC-L2800DW")
        #expect(!caps.adfDuplex)
        let adf = try #require(caps.sources[.feeder])
        #expect(adf.minHeight == 1740 && adf.maxHeight == 4200 && adf.maxWidth == 2550)
        #expect(adf.resolutions == [100, 200, 300, 600])
        #expect(adf.colorModes == ["BlackAndWhite1", "Grayscale8", "RGB24"])
        #expect(adf.formats == ["application/pdf", "image/jpeg"])
        #expect(caps.sources[.platen]?.maxHeight == 3507)
    }

    @Test func fitsA4ToPlatenLimit() throws {
        let caps = try ScannerCapabilities(xml: fixture("capabilities"))
        #expect(ScanSettings(source: .platen).fitted(to: caps).height == 3507)
        #expect(ScanSettings(source: .feeder).fitted(to: caps).height == 3508)
    }

    @Test func settingsXMLRoundTrips() throws {
        let settings = ScanSettings(source: .platen, colorMode: .color, resolution: 200, format: .jpeg)
        let root = try XMLNode.parse(Data(settings.xml.utf8))
        #expect(root.name == "ScanSettings")
        #expect(root.first("InputSource")?.text == "Platen")
        #expect(root.first("ColorMode")?.text == "RGB24")
        #expect(root.first("XResolution")?.text == "200")
        #expect(root.first("YResolution")?.text == "200")
        #expect(root.first("DocumentFormat")?.text == "image/jpeg")
        #expect(root.first("DocumentFormatExt")?.text == "image/jpeg")
        #expect(root.first("Width")?.text == "2480")
        #expect(root.first("Height")?.text == "3508")
        #expect(root.first("ContentRegionUnits")?.text == "escl:ThreeHundredthsOfInches")
    }

    @Test func settingsXMLHasNoWhitespaceBetweenElements() {
        // The Brother falls back to its defaults if there is any.
        #expect(ScanSettings().xml.range(of: #">\s+<"#, options: .regularExpression) == nil)
    }

    @Test func rejectsBrokenXML() {
        #expect(throws: ESCLError.self) { try ScannerStatus(xml: Data("<State>Idle".utf8)) }
        #expect(throws: ESCLError.self) { try ScannerStatus(xml: Data("<Foo/>".utf8)) }
    }
}

@Suite struct InterleaveTests {
    @Test func threeSheets() {
        // Backs come out of pass 2 last sheet first: B3, B2, B1.
        #expect(interleave(fronts: ["F1", "F2", "F3"], backs: ["B3", "B2", "B1"]) == ["F1", "B1", "F2", "B2", "F3", "B3"])
    }

    @Test func singleSheetAndEmpty() {
        #expect(interleave(fronts: ["F1"], backs: ["B1"]) == ["F1", "B1"])
        #expect(interleave(fronts: [String](), backs: []) == [])
    }

    @Test func unequalCountsKeepEveryPage() {
        let merged = interleave(fronts: ["F1", "F2", "F3"], backs: ["X", "Y"])
        #expect(merged.count == 5)
        #expect(Set(merged) == ["F1", "F2", "F3", "X", "Y"])
        #expect(interleave(fronts: ["F1"], backs: ["Y", "X"]) == ["F1", "X", "Y"])
    }
}

@Suite struct BlankPageTests {
    @Test func emptyPageIsBlank() throws {
        #expect(BlankPageDetector.isBlank(try syntheticPage()))
    }

    @Test func textPageIsNotBlank() throws {
        let page = try syntheticPage { ctx in
            ctx.setFillColor(gray: 0, alpha: 1)
            for line in 0..<30 { ctx.fill(CGRect(x: 70, y: 100 + line * 22, width: 400, height: 3)) }
        }
        #expect(!BlankPageDetector.isBlank(page))
    }

    @Test func faintShowThroughIsBlank() throws {
        // Light grey (above the 160/255 cut-off) like text shining through thin paper.
        let page = try syntheticPage { ctx in
            ctx.setFillColor(gray: 0.8, alpha: 1)
            for line in 0..<30 { ctx.fill(CGRect(x: 70, y: 100 + line * 22, width: 400, height: 3)) }
        }
        #expect(BlankPageDetector.isBlank(page))
    }

    @Test func marginNoiseIsIgnored() throws {
        // Dark edge strip from the feeder, entirely inside the 4 % margin.
        let page = try syntheticPage { ctx in
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 595, height: 20))
        }
        #expect(BlankPageDetector.isBlank(page))
    }

    @Test func singleSmallMarkStaysBlankButThresholdIsTunable() throws {
        let page = try syntheticPage { ctx in
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(CGRect(x: 280, y: 400, width: 30, height: 10))
        }
        #expect(BlankPageDetector.isBlank(page))
        #expect(!BlankPageDetector.isBlank(page, threshold: 0.0001))
    }
}

@Suite struct PageDecoderTests {
    @Test func splitsMultiPagePDF() throws {
        let data = syntheticPDF(pages: 2)
        let pages = PageDecoder.pages(from: ScannedDocument(data: data, contentType: "application/pdf"), resolution: 300)
        #expect(pages.count == 2)
        #expect(pages.allSatisfy { $0.page.document === $0.document })
    }

    @Test func sizesJPEGByResolution() throws {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2480, pixelsHigh: 3508, bitsPerSample: 8,
                                                samplesPerPixel: 1, hasAlpha: false, isPlanar: false,
                                                colorSpaceName: .deviceWhite, bytesPerRow: 0, bitsPerPixel: 0))
        let jpeg = try #require(rep.representation(using: .jpeg, properties: [:]))
        let page = try #require(PageDecoder.pages(from: ScannedDocument(data: jpeg, contentType: "image/jpeg"), resolution: 300).first)
        let size = page.page.bounds(for: .mediaBox).size
        #expect(abs(size.width - 595.2) < 1 && abs(size.height - 842) < 1)
    }
}

/// Text-like page: 30 dark lines, rotated by `degrees` (counter-clockwise) around the centre.
private func skewedTextPage(_ degrees: Double) throws -> SinglePagePDF {
    try syntheticPage { ctx in
        ctx.translateBy(x: 297.5, y: 421)
        ctx.rotate(by: degrees * .pi / 180)
        ctx.translateBy(x: -297.5, y: -421)
        ctx.setFillColor(gray: 0, alpha: 1)
        for line in 0..<30 { ctx.fill(CGRect(x: 90, y: 110 + line * 21, width: 400, height: 4)) }
    }
}

@Suite struct DeskewTests {
    @Test(arguments: [-3.0, -1.9, 0.0, 0.7, 2.0, 4.5])
    func detectsAngle(_ degrees: Double) throws {
        let angle = try #require(Deskew.angle(of: try skewedTextPage(degrees)))
        #expect(abs(angle - degrees) < 0.1)
    }

    @Test func blankPageHasNoAngle() throws {
        #expect(Deskew.angle(of: try syntheticPage()) == nil)
    }

    @Test func straightenedPageIsLevelAndSameSize() throws {
        let page = try skewedTextPage(-2.5)
        let result = Deskew.straighten(page)
        #expect(abs(result.angle + 2.5) < 0.1)
        #expect(abs(try #require(Deskew.angle(of: result.page))) < 0.1)
        #expect(result.page.page.bounds(for: .mediaBox) == page.page.bounds(for: .mediaBox))
    }

    @Test func tinySkewIsLeftAlone() throws {
        let page = try skewedTextPage(0.1)
        let result = Deskew.straighten(page)
        #expect(result.angle == 0)
        #expect(result.page.document === page.document)
    }
}
