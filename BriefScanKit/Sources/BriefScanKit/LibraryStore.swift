import CoreGraphics
import Foundation

/// The PDFs in the storage folder, newest first, kept current while the folder changes.
@MainActor @Observable
public final class LibraryStore {
    public struct Item: Identifiable, Hashable, Sendable {
        public var url: URL
        public var modified: Date
        public var pageCount: Int
        public var size: Int64
        public var id: URL { url }
        public var name: String { url.lastPathComponent }
    }

    public private(set) var items: [Item] = []
    public private(set) var folder: URL?
    /// Set when the folder cannot be read (deleted, no permission).
    public private(set) var error: Error?

    @ObservationIgnored private var source: DispatchSourceFileSystemObject?

    public init() {}

    public func watch(_ folder: URL) {
        source?.cancel()
        self.folder = folder
        reload()
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.reload() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
    }

    // ponytail: re-reads the whole folder (page count per file) on every change; fine for a few
    // hundred letters, cache by modification date if it ever gets slow.
    public func reload() {
        guard let folder else { return }
        do {
            let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
            let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
            items = urls.filter { $0.pathExtension.lowercased() == "pdf" }.map { url in
                let values = try? url.resourceValues(forKeys: Set(keys))
                return Item(url: url,
                            modified: values?.contentModificationDate ?? .distantPast,
                            pageCount: CGPDFDocument(url as CFURL)?.numberOfPages ?? 0,
                            size: Int64(values?.fileSize ?? 0))
            }
            .sorted { $0.modified > $1.modified }
            error = nil
        } catch {
            items = []
            self.error = error
        }
    }
}
