import Foundation
import PDFKit

public enum PDFExporter {
    public struct Item {
        public var page: SinglePagePDF
        /// Extra clockwise rotation in degrees, added to the page's own rotation.
        public var rotation: Int

        public init(page: SinglePagePDF, rotation: Int = 0) {
            self.page = page
            self.rotation = rotation
        }
    }

    /// Builds one PDF from the pages; rotation is stored as page metadata, so nothing is re-rendered.
    public static func document(_ items: [Item], title: String?) -> PDFDocument {
        let output = PDFDocument()
        for item in items {
            guard let copy = item.page.page.copy() as? PDFPage else { continue }
            copy.rotation = ((item.page.page.rotation + item.rotation) % 360 + 360) % 360
            output.insert(copy, at: output.pageCount)
        }
        if let title, !title.isEmpty {
            output.documentAttributes = [PDFDocumentAttribute.titleAttribute: title]
        }
        return output
    }

    /// Writes to a temporary file next to `url` first, so a failed write never destroys an existing file.
    public static func write(_ document: PDFDocument, to url: URL) throws {
        guard let data = document.dataRepresentation() else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path]) }
        try write(data, to: url)
    }

    public static func write(_ data: Data, to url: URL) throws {
        let folder = url.deletingLastPathComponent()
        let temp = folder.appending(path: ".\(UUID().uuidString).pdf")
        try data.write(to: temp)
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: url)
            }
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }
}
