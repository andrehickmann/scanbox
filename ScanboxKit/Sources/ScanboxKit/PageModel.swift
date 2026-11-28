import Foundation
import PDFKit

/// One page in the editor. Value type, so undo can simply restore an earlier array.
public struct Page: Identifiable {
    public let id = UUID()
    public let original: SinglePagePDF
    private let straightenedPage: SinglePagePDF?
    /// Detected skew in degrees; the page is shown and saved straightened unless `isStraightened` is off.
    public let skew: Double
    public var isStraightened: Bool
    /// Extra clockwise rotation in degrees, a multiple of 90.
    public var rotation = 0
    /// Hidden pages stay visible (greyed out) in the editor but are not saved.
    public var isHidden = false
    /// Detected as blank by the scanner workflow.
    public var isBlank = false
    /// Origin in a duplex scan, e.g. "V2" (front of sheet 2) or "R2" (back of sheet 2).
    public var label = ""
    /// Text recognised on the straightened page; nil if not recognised (e.g. opened from a file).
    public let text: [OCRLine]?

    public init(original: SinglePagePDF, straightened: SinglePagePDF? = nil, skew: Double = 0, text: [OCRLine]? = nil) {
        self.original = original
        straightenedPage = straightened
        self.skew = straightened == nil ? 0 : skew
        isStraightened = straightened != nil
        self.text = text
    }

    public init?(_ processed: ProcessedPage) {
        guard let original = PDFDocument(data: processed.original).map(SinglePagePDF.init(document:)) else { return nil }
        let straightened = processed.straightened.flatMap(PDFDocument.init(data:)).map(SinglePagePDF.init(document:))
        self.init(original: original, straightened: straightened, skew: processed.skew, text: processed.text)
        rotation = processed.uprightRotation ?? 0
    }

    /// What is shown and saved.
    public var content: SinglePagePDF { isStraightened ? (straightenedPage ?? original) : original }
    public var canToggleStraightening: Bool { straightenedPage != nil }
}

/// Ordered pages of one document with undoable edits.
@MainActor @Observable
public final class PageModel {
    public private(set) var pages: [Page]
    public var title: String
    /// File this document was opened from, nil for a new scan.
    public var sourceURL: URL?
    public private(set) var hasChanges = false
    @ObservationIgnored public var undoManager: UndoManager?

    public init(pages: [Page] = [], title: String = "", sourceURL: URL? = nil) {
        self.pages = pages
        self.title = title
        self.sourceURL = sourceURL
    }

    /// Opens an existing PDF, one `Page` per PDF page.
    public convenience init(contentsOf url: URL) throws {
        let data = try Data(contentsOf: url)
        let pages = PageDecoder.pages(from: ScannedDocument(data: data, contentType: "application/pdf"), resolution: 300)
        let title = PDFDocument(data: data)?.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
        self.init(pages: pages.map { Page(original: $0) }, title: title ?? "", sourceURL: url)
    }

    public var visiblePages: [Page] { pages.filter { !$0.isHidden } }

    public var exportItems: [PDFExporter.Item] {
        visiblePages.map { PDFExporter.Item(page: $0.content, rotation: $0.rotation) }
    }

    /// Visible pages as plain data for `PDFBuilder`. The recognised text belongs to the
    /// straightened page, so it is only passed along while that is what gets saved.
    public var exportPages: [ExportPage] {
        visiblePages.compactMap { page in
            page.content.document.dataRepresentation().map {
                ExportPage(pdf: $0, rotation: page.rotation, text: page.isStraightened || page.skew == 0 ? page.text : nil)
            }
        }
    }

    /// Title suggestion from the text of the first visible page.
    public var suggestedTitle: String? {
        visiblePages.first?.text.flatMap(TextRecognition.suggestTitle(from:))
    }

    /// Inserts pages in front of `target` (end if nil), e.g. scanned additions or another PDF.
    public func insert(_ newPages: [Page], before target: Page.ID? = nil) {
        guard !newPages.isEmpty else { return }
        edit("Seiten einfügen") { pages in
            let index = target.flatMap { id in pages.firstIndex { $0.id == id } } ?? pages.endIndex
            pages.insert(contentsOf: newPages, at: index)
        }
    }

    public func rotate(_ ids: Set<Page.ID>, by degrees: Int) {
        edit("Drehen") { pages in
            for index in pages.indices where ids.contains(pages[index].id) {
                pages[index].rotation = ((pages[index].rotation + degrees) % 360 + 360) % 360
            }
        }
    }

    public func setHidden(_ ids: Set<Page.ID>, _ hidden: Bool) {
        edit(hidden ? "Ausblenden" : "Einblenden") { pages in
            for index in pages.indices where ids.contains(pages[index].id) { pages[index].isHidden = hidden }
        }
    }

    public func delete(_ ids: Set<Page.ID>) {
        edit("Löschen") { $0.removeAll { ids.contains($0.id) } }
    }

    public func setStraightened(_ ids: Set<Page.ID>, _ straightened: Bool) {
        edit(straightened ? "Begradigen" : "Begradigung aufheben") { pages in
            for index in pages.indices where ids.contains(pages[index].id) && pages[index].canToggleStraightening {
                pages[index].isStraightened = straightened
            }
        }
    }

    /// Moves the pages (keeping their order) in front of `target`, or to the end if `target` is nil.
    public func move(_ ids: Set<Page.ID>, before target: Page.ID?) {
        guard !ids.isEmpty, target.map({ !ids.contains($0) }) ?? true else { return }
        edit("Verschieben") { pages in
            let moving = pages.filter { ids.contains($0.id) }
            pages.removeAll { ids.contains($0.id) }
            let index = target.flatMap { id in pages.firstIndex { $0.id == id } } ?? pages.endIndex
            pages.insert(contentsOf: moving, at: index)
        }
    }

    /// Replaces a page by its analysed version (editor actions "Begradigen", "Aufrichten").
    public func replace(_ id: Page.ID, with page: Page, actionName: String = "Begradigen") {
        edit(actionName) { pages in
            guard let index = pages.firstIndex(where: { $0.id == id }) else { return }
            var page = page
            page.isHidden = pages[index].isHidden
            page.label = pages[index].label
            pages[index] = page
        }
    }

    /// Sets absolute rotations, e.g. from "Aufrichten".
    public func setRotations(_ rotations: [Page.ID: Int]) {
        guard !rotations.isEmpty else { return }
        edit("Aufrichten") { pages in
            for index in pages.indices { if let rotation = rotations[pages[index].id] { pages[index].rotation = rotation } }
        }
    }

    /// For documents that exist only in memory, e.g. restored after a crash.
    public func markUnsaved() { hasChanges = true }

    public func markSaved(as url: URL) {
        sourceURL = url
        hasChanges = false
    }

    private func edit(_ actionName: String, _ change: (inout [Page]) -> Void) {
        let before = pages
        change(&pages)
        hasChanges = true
        registerUndo(restoring: before, actionName)
    }

    private func registerUndo(restoring old: [Page], _ actionName: String) {
        guard let undoManager else { return }
        let current = pages
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                model.pages = old
                model.hasChanges = true
                model.registerUndo(restoring: current, actionName)
            }
        }
        undoManager.setActionName(actionName)
    }
}
