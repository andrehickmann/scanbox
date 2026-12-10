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
    /// Starts a new letter when a stack of letters was scanned in one go; ignored on the first page.
    public var startsLetter = false
    /// Title of the letter this page starts; the first letter uses the document title.
    public var letterTitle = ""
    /// Text recognised on the straightened page; nil if not recognised (e.g. opened from a file).
    public internal(set) var text: [OCRLine]?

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

/// Where the language model stands with a letter's title.
public enum LetterNaming: Equatable, Sendable {
    case reading
    case done(LetterName)
    /// Unavailable, refused or failed; the rule-based title stays.
    case failed

    public var name: LetterName? { if case .done(let name) = self { name } else { nil } }
}

/// Ordered pages of one document with undoable edits.
@MainActor @Observable
public final class PageModel {
    public private(set) var pages: [Page]
    public var title: String
    /// File this document was opened from, nil for a new scan.
    public var sourceURL: URL?
    public private(set) var hasChanges = false
    /// Title suggestions of the language model, keyed by each letter's first page. Not an edit:
    /// nothing to undo, and a letter whose first page changes simply gets read again.
    public private(set) var namings: [Page.ID: LetterNaming] = [:]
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
    public var exportPages: [ExportPage] { Self.exportPages(of: visiblePages) }

    nonisolated static func exportPages(of pages: [Page]) -> [ExportPage] {
        pages.compactMap { page in
            page.content.document.dataRepresentation().map {
                ExportPage(pdf: $0, rotation: page.rotation, text: page.isStraightened || page.skew == 0 ? page.text : nil)
            }
        }
    }

    /// One letter of a scanned stack: the pages from one letter start up to the next.
    public struct Letter: Identifiable {
        public let pages: [Page]
        public let title: String
        public let naming: LetterNaming?
        public var id: Page.ID { pages[0].id }
        /// The date the letter was written, once the model has read it.
        public var date: Date? { naming?.name?.date }
        public var visiblePages: [Page] { pages.filter { !$0.isHidden } }
        public var exportPages: [ExportPage] { PageModel.exportPages(of: visiblePages) }
    }

    /// The document cut before every page that starts a letter; one letter if nothing is marked.
    public var letters: [Letter] {
        var groups: [[Page]] = []
        for (index, page) in pages.enumerated() {
            if index == 0 || page.startsLetter { groups.append([page]) } else { groups[groups.count - 1].append(page) }
        }
        return groups.enumerated().map { Letter(pages: $1, title: $0 == 0 ? title : $1[0].letterTitle, naming: namings[$1[0].id]) }
    }

    public func setNaming(_ naming: LetterNaming, for id: Page.ID) { namings[id] = naming }

    public func setStartsLetter(_ id: Page.ID, _ starts: Bool) {
        edit(starts ? "Trennen" : "Trennung aufheben") { pages in
            guard let index = pages.firstIndex(where: { $0.id == id }) else { return }
            pages[index].startsLetter = starts
            if starts, pages[index].letterTitle.isEmpty, let text = pages[index].text {
                pages[index].letterTitle = TextRecognition.suggestTitle(from: text) ?? ""
            }
        }
    }

    /// Like the document title, typing a letter title is no undo step.
    public func setLetterTitle(_ title: String, of id: Page.ID) {
        guard let index = pages.firstIndex(where: { $0.id == id }) else { return }
        pages[index].letterTitle = title
        hasChanges = true
    }

    /// Marks where letters start (see `LetterDetection`), replacing earlier marks, and titles each
    /// letter from its first page. Returns the number of letters.
    @discardableResult
    public func detectLetters() -> Int {
        let starts = LetterDetection.starts(in: pages)
        if starts != Set(pages.dropFirst().filter(\.startsLetter).map(\.id)) {
            edit("Briefe erkennen") { pages in
                for index in pages.indices {
                    pages[index].startsLetter = starts.contains(pages[index].id)
                    if pages[index].startsLetter, pages[index].letterTitle.isEmpty, let text = pages[index].text {
                        pages[index].letterTitle = TextRecognition.suggestTitle(from: text) ?? ""
                    }
                }
            }
        }
        let count = letters.count
        if count > 1, title.isEmpty, let suggestion = suggestedTitle { title = suggestion }
        return count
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
            Self.insert(newPages, at: index, into: &pages)
        }
    }

    /// Inserts pages right behind `target`, e.g. at the end of a letter: unlike inserting in front
    /// of the next letter's first page, they stay in `target`'s letter.
    public func insert(_ newPages: [Page], after target: Page.ID) {
        guard !newPages.isEmpty else { return }
        edit("Seiten einfügen") { pages in
            let index = pages.firstIndex { $0.id == target }.map { $0 + 1 } ?? pages.endIndex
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
        edit("Löschen") { Self.remove(ids, from: &$0) }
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
            let moving = Self.remove(ids, from: &pages)
            let index = target.flatMap { id in pages.firstIndex { $0.id == id } } ?? pages.endIndex
            Self.insert(moving, at: index, into: &pages)
        }
    }

    /// Moves the pages (keeping their order) right behind `target`, into `target`'s letter.
    public func move(_ ids: Set<Page.ID>, after target: Page.ID) {
        guard !ids.isEmpty, !ids.contains(target) else { return }
        edit("Verschieben") { pages in
            let moving = Self.remove(ids, from: &pages)
            let index = pages.firstIndex { $0.id == target }.map { $0 + 1 } ?? pages.endIndex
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
            page.startsLetter = pages[index].startsLetter
            page.letterTitle = pages[index].letterTitle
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

    /// Adds recognised text, e.g. to pages opened from a file. Not an edit: nothing to undo or save.
    public func setText(_ texts: [Page.ID: [OCRLine]]) {
        for index in pages.indices {
            if let text = texts[pages[index].id] { pages[index].text = text }
        }
    }

    /// Removes pages. A removed letter start hands its mark and title on to the next remaining
    /// page, so deleting or moving away a letter's first page does not merge it into the one before.
    @discardableResult
    private static func remove(_ ids: Set<Page.ID>, from pages: inout [Page]) -> [Page] {
        var removed: [Page] = [], kept: [Page] = [], lostStart: Page?
        for var page in pages {
            if ids.contains(page.id) {
                if page.startsLetter { lostStart = page }
                page.startsLetter = false
                page.letterTitle = ""
                removed.append(page)
            } else {
                if let start = lostStart, !page.startsLetter {
                    page.startsLetter = true
                    page.letterTitle = start.letterTitle
                }
                lostStart = nil
                kept.append(page)
            }
        }
        pages = kept
        return removed
    }

    /// Inserts pages; dropped in front of a letter's first page they join that letter at its start.
    private static func insert(_ newPages: [Page], at index: Int, into pages: inout [Page]) {
        var newPages = newPages
        if pages.indices.contains(index), pages[index].startsLetter, !newPages.isEmpty {
            newPages[0].startsLetter = true
            newPages[0].letterTitle = pages[index].letterTitle
            pages[index].startsLetter = false
            pages[index].letterTitle = ""
        }
        pages.insert(contentsOf: newPages, at: index)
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
