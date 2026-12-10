// Watches a folder tree with FSEvents, which iOS lacks; the iPhone app lists its folder directly.
#if os(macOS)
import CoreGraphics
import CoreServices
import PDFKit
import Foundation

/// Mirror of the storage folder: subfolders (alphabetical) and PDFs (newest first),
/// kept current via FSEvents, including changes made in the Finder.
@MainActor @Observable
public final class LibraryStore {
    public struct Node: Identifiable, Hashable, Sendable {
        public var url: URL
        public var isFolder: Bool
        public var modified: Date
        public var pageCount: Int
        public var size: Int64
        /// When the file was handed to Fintara, if ever.
        public var sentToFintara: Date?
        /// Folders only; nil for files so outline views show no disclosure triangle.
        public var children: [Node]?

        public var id: URL { url }
        public var name: String { url.lastPathComponent }
        /// Number of PDFs in this folder and all subfolders.
        public var documentCount: Int { children?.reduce(0) { $0 + ($1.isFolder ? $1.documentCount : 1) } ?? 0 }
    }

    /// Contents of the storage folder.
    public private(set) var nodes: [Node] = []
    public private(set) var folder: URL?
    /// Set when the folder cannot be read (deleted, no permission).
    public private(set) var error: Error?

    @ObservationIgnored private var stream: FSEventStreamRef?
    /// Text of each PDF (its text layer), filled on demand for searching.
    @ObservationIgnored private var textIndex: [URL: (modified: Date, text: String)] = [:]
    /// Bumped when the text index grows, so search results refresh.
    public private(set) var indexVersion = 0

    public init() {}

    /// All PDFs in every folder, newest first.
    public var allFiles: [Node] {
        func collect(_ nodes: [Node]) -> [Node] { nodes.flatMap { $0.isFolder ? collect($0.children ?? []) : [$0] } }
        return collect(nodes).sorted { $0.modified > $1.modified }
    }

    /// Every folder including the storage folder itself, depth-first, with nesting depth.
    public var allFolders: [(url: URL, depth: Int)] {
        guard let folder else { return [] }
        func collect(_ nodes: [Node], depth: Int) -> [(url: URL, depth: Int)] {
            nodes.filter(\.isFolder).flatMap { [($0.url, depth)] + collect($0.children ?? [], depth: depth + 1) }
        }
        return [(folder, 0)] + collect(nodes, depth: 1)
    }

    public func watch(_ folder: URL) {
        stopWatching()
        self.folder = folder
        reload()

        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passRetained(self).toOpaque(), retain: nil,
            release: { info in info.map { Unmanaged<LibraryStore>.fromOpaque($0).release() } },
            copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let store = Unmanaged<LibraryStore>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { store.reload() }
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, [folder.path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot))
        else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    private func stopWatching() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    // ponytail: re-reads the whole tree (page count per file) on every change; fine for a few
    // hundred letters, cache by modification date if it ever gets slow.
    public func reload() {
        guard let folder else { return }
        do {
            nodes = try Self.scan(folder)
            error = nil
        } catch {
            nodes = []
            self.error = error
        }
    }

    private static let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey, .isPackageKey]

    private static func scan(_ folder: URL) throws -> [Node] {
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        var folders: [Node] = [], files: [Node] = []
        for url in urls {
            let values = try? url.resourceValues(forKeys: keys)
            let modified = values?.contentModificationDate ?? .distantPast
            if values?.isDirectory == true, values?.isPackage != true {
                let children = (try? scan(url)) ?? []
                folders.append(Node(url: url, isFolder: true, modified: modified, pageCount: 0, size: 0, sentToFintara: nil, children: children))
            } else if url.pathExtension.lowercased() == "pdf" {
                files.append(Node(url: url, isFolder: false, modified: modified,
                                  pageCount: CGPDFDocument(url as CFURL)?.numberOfPages ?? 0,
                                  size: Int64(values?.fileSize ?? 0), sentToFintara: FintaraMark.date(url), children: nil))
            }
        }
        folders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        files.sort { $0.modified > $1.modified }
        return folders + files
    }

    // MARK: Search

    public struct Match: Identifiable, Sendable {
        public var node: Node
        /// Excerpt around the hit if it was found in the text rather than the name.
        public var excerpt: String?
        public var id: URL { node.url }
    }

    /// Files whose name or text contains `query`, newest first. Text is searched as far as
    /// `indexText()` has read it.
    public func search(_ query: String) -> [Match] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        return allFiles.compactMap { node in
            if node.name.localizedCaseInsensitiveContains(query) { return Match(node: node) }
            guard let text = textIndex[node.url]?.text,
                  let range = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
            return Match(node: node, excerpt: Self.excerpt(text, around: range))
        }
    }

    /// Reads the text layer of every PDF not indexed yet (or changed since), off the main actor.
    public func indexText() async {
        let pending = allFiles.filter { textIndex[$0.url]?.modified != $0.modified }
        guard !pending.isEmpty else { return }
        let texts = await Self.readText(pending.map(\.url))
        for node in pending { textIndex[node.url] = (node.modified, texts[node.url] ?? "") }
        indexVersion += 1
    }

    @concurrent
    private static func readText(_ urls: [URL]) async -> [URL: String] {
        var result: [URL: String] = [:]
        for url in urls {
            guard let document = PDFDocument(url: url) else { continue }
            result[url] = document.string ?? ""
        }
        return result
    }

    static func excerpt(_ text: String, around range: Range<String.Index>) -> String {
        let start = text.index(range.lowerBound, offsetBy: -30, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: 40, limitedBy: text.endIndex) ?? text.endIndex
        let snippet = text[start..<end].replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return (start > text.startIndex ? "…" : "") + snippet.trimmingCharacters(in: .whitespaces) + (end < text.endIndex ? "…" : "")
    }

    // MARK: Changes

    /// Creates "Neuer Ordner" (or "Neuer Ordner 2" …) in `parent` and returns its URL.
    @discardableResult
    public func createFolder(in parent: URL, named name: String = "Neuer Ordner") throws -> URL {
        var url = parent.appending(path: name, directoryHint: .isDirectory)
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = parent.appending(path: "\(name) \(counter)", directoryHint: .isDirectory)
            counter += 1
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        reload()
        return url
    }

    /// Moves files or folders into `target`. Name clashes get " 2", " 3" …; moving a folder into
    /// itself or its own subfolder is skipped. Returns what moved where.
    @discardableResult
    public func move(_ urls: [URL], into target: URL) throws -> [(from: URL, to: URL)] {
        var moved: [(from: URL, to: URL)] = []
        for url in urls {
            let source = url.standardizedFileURL, destinationFolder = target.standardizedFileURL
            guard source.deletingLastPathComponent() != destinationFolder,
                  !destinationFolder.path.hasPrefix(source.path + "/"), destinationFolder != source
            else { continue }
            let destination = Self.isDirectory(url)
                ? Self.unique(destinationFolder.appending(path: url.lastPathComponent, directoryHint: .isDirectory))
                : FileNamePattern.uniqueURL(for: url.lastPathComponent, in: destinationFolder)
            try FileManager.default.moveItem(at: url, to: destination)
            moved.append((url, destination))
        }
        reload()
        return moved
    }

    /// Renames a file or folder in place; keeps `.pdf` on files.
    @discardableResult
    public func rename(_ url: URL, to newName: String) throws -> URL {
        var name = newName.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "-")
        guard !name.isEmpty else { return url }
        let directory = Self.isDirectory(url)
        if !directory, url.pathExtension.lowercased() == "pdf", !name.lowercased().hasSuffix(".pdf") { name += ".pdf" }
        let target = url.deletingLastPathComponent().appending(path: name, directoryHint: directory ? .isDirectory : .notDirectory)
        guard target.standardizedFileURL != url.standardizedFileURL else { return url }
        try FileManager.default.moveItem(at: url, to: target)
        reload()
        return target
    }

    public static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    private static func unique(_ url: URL) -> URL {
        var candidate = url, counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent().appending(path: "\(url.lastPathComponent) \(counter)", directoryHint: .isDirectory)
            counter += 1
        }
        return candidate
    }
}
#endif
