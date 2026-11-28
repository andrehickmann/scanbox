import Foundation

/// Keeps every received document on disk while a scan is in progress, so a crash or quit
/// loses nothing. Layout: `<root>/<id>/info.json`, `fronts/0001.jpg`, `backs/0001.jpg` …
/// The folder is removed once the scanned document is saved or discarded.
public struct SessionRecorder: Sendable {
    public struct Info: Codable, Sendable {
        public var mode: String
        public var created: Date
    }

    /// A session left behind by an earlier run.
    public struct Stored: Sendable {
        public var recorder: SessionRecorder
        public var info: Info
        public var fronts: [ScannedDocument]
        public var backs: [ScannedDocument]
        public var pageCount: Int { fronts.count + backs.count }
    }

    public let folder: URL

    /// `~/Library/Application Support/Scanbox/Sessions` (inside the sandbox container).
    public static var root: URL {
        URL.applicationSupportDirectory.appending(path: "Scanbox/Sessions", directoryHint: .isDirectory)
    }

    public init(mode: ScanSession.Mode, root: URL = SessionRecorder.root) throws {
        folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let info = Info(mode: "\(mode)", created: Date())
        try JSONEncoder().encode(info).write(to: folder.appending(path: "info.json"))
    }

    private init(folder: URL) { self.folder = folder }

    public func record(_ document: ScannedDocument, pass: ScanSession.Pass) {
        let directory = folder.appending(path: "\(pass)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let count = (try? FileManager.default.contentsOfDirectory(atPath: directory.path).count) ?? 0
        let ext = document.contentType.contains("pdf") ? "pdf" : "jpg"
        try? document.data.write(to: directory.appending(path: String(format: "%04d.%@", count + 1, ext)), options: .atomic)
    }

    public func clear(_ pass: ScanSession.Pass) {
        try? FileManager.default.removeItem(at: folder.appending(path: "\(pass)", directoryHint: .isDirectory))
    }

    public func discard() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Sessions with at least one page, oldest first. Empty leftovers are removed.
    public static func pending(root: URL = SessionRecorder.root) -> [Stored] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder -> Stored? in
            let recorder = SessionRecorder(folder: folder)
            guard let data = try? Data(contentsOf: folder.appending(path: "info.json")),
                  let info = try? JSONDecoder().decode(Info.self, from: data)
            else { recorder.discard(); return nil }
            let stored = Stored(recorder: recorder, info: info, fronts: load(folder, .fronts), backs: load(folder, .backs))
            if stored.pageCount == 0 { recorder.discard(); return nil }
            return stored
        }
        .sorted { $0.info.created < $1.info.created }
    }

    private static func load(_ folder: URL, _ pass: ScanSession.Pass) -> [ScannedDocument] {
        let directory = folder.appending(path: "\(pass)", directoryHint: .isDirectory)
        let files = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return files.compactMap { url in
            (try? Data(contentsOf: url)).map { ScannedDocument(data: $0, contentType: url.pathExtension == "pdf" ? "application/pdf" : "image/jpeg") }
        }
    }
}
