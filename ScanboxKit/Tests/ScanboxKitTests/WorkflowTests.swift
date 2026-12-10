import Foundation
import PDFKit
import Synchronization
import Testing
@testable import ScanboxKit

/// Scanner without hardware: each `documents` call plays the next pass.
final class MockScanner: ScannerClient {
    private let passes: Mutex<[[ScannedDocument]]>
    private let failure: Mutex<Error?>

    init(passes: [[ScannedDocument]], failAfterFirstDocument: Error? = nil) {
        self.passes = Mutex(passes)
        failure = Mutex(failAfterFirstDocument)
    }

    func status() async throws -> ScannerStatus { ScannerStatus(state: "Idle", adfState: "ScannerAdfLoaded") }
    func capabilities() async throws -> ScannerCapabilities { throw ESCLError.http(501) }

    func documents(_ settings: ScanSettings) -> AsyncThrowingStream<ScannedDocument, Error> {
        let pass = passes.withLock { $0.isEmpty ? [] : $0.removeFirst() }
        let failure = failure.withLock { error in defer { error = nil }; return error }
        return AsyncThrowingStream { continuation in
            for (index, document) in pass.enumerated() {
                continuation.yield(document)
                if index == 0, let failure { continuation.finish(throwing: failure); return }
            }
            continuation.finish()
        }
    }
}

private func textDocument() -> ScannedDocument {
    ScannedDocument(data: syntheticPDF(pages: 1) { ctx in
        ctx.setFillColor(gray: 0, alpha: 1)
        for line in 0..<30 { ctx.fill(CGRect(x: 90, y: 110 + line * 21, width: 400, height: 4)) }
    }, contentType: "application/pdf")
}

private func blankDocument() -> ScannedDocument {
    ScannedDocument(data: syntheticPDF(pages: 1), contentType: "application/pdf")
}

@MainActor
private func waitUntil(_ session: ScanSession, timeout: Duration = .seconds(60), _ done: (ScanSession.Phase) -> Bool) async {
    let deadline = ContinuousClock.now + timeout
    while !done(session.phase), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
}

private var fastOptions: ScanOptions {
    var options = ScanOptions()
    options.paperSettleTime = .zero
    // Analysis is slow in debug builds and covered by its own tests.
    options.processing = ProcessingOptions(deskew: false, autoRotate: false, recognizeText: false)
    return options
}

@MainActor @Suite struct ScanSessionTests {
    @Test func duplexMergesAndHidesBlankBacks() async {
        let scanner = MockScanner(passes: [
            [textDocument(), textDocument(), textDocument()],
            [textDocument(), blankDocument(), textDocument()],  // backs of sheets 3, 2, 1
        ])
        let session = ScanSession(client: scanner, mode: .duplex, options: fastOptions)
        session.start()
        await waitUntil(session) { $0 == .finished }
        #expect(session.phase == .finished)
        #expect(session.result.map(\.label) == ["V1", "R1", "V2", "R2", "V3", "R3"])
        #expect(session.result.filter(\.isBlank).map(\.label) == ["R2"])
        #expect(PageModel(pages: session.result).visiblePages.count == 5)
    }

    @Test func mismatchKeepsEveryPage() async {
        let scanner = MockScanner(passes: [[textDocument(), textDocument(), textDocument()], [textDocument(), textDocument()]])
        let session = ScanSession(client: scanner, mode: .duplex, options: fastOptions)
        session.start()
        await waitUntil(session) { $0 == .mismatch }
        #expect(session.phase == .mismatch)
        #expect(session.fronts.count == 3 && session.backs.count == 2)
        session.mergeAnyway()
        #expect(session.phase == .finished && session.result.count == 5)
    }

    @Test func repeatingBacksReplacesOnlyBacks() async {
        let scanner = MockScanner(passes: [[textDocument(), textDocument()], [textDocument()], [textDocument(), textDocument()]])
        let session = ScanSession(client: scanner, mode: .duplex, options: fastOptions)
        session.start()
        await waitUntil(session) { $0 == .mismatch }
        session.repeatPass(.backs)
        await waitUntil(session) { $0 == .finished }
        #expect(session.fronts.count == 2 && session.backs.count == 2)
    }

    @Test func jamKeepsReceivedPagesAndCanContinue() async {
        let scanner = MockScanner(passes: [[textDocument(), textDocument()], [textDocument()]],
                                  failAfterFirstDocument: ESCLError.stopped(ScannerStatus(state: "Stopped", adfState: "ScannerAdfJam")))
        let session = ScanSession(client: scanner, mode: .simplex, options: fastOptions)
        session.start()
        await waitUntil(session) { if case .failed = $0 { true } else { false } }
        guard case .failed(_, .fronts) = session.phase else { Issue.record("expected failure, got \(session.phase)"); return }
        #expect(session.fronts.count == 1)
        session.continuePass(.fronts)
        await waitUntil(session) { $0 == .finished }
        #expect(session.fronts.count == 2)
    }

    @Test func straightensSkewedPages() async {
        let skewed = ScannedDocument(data: try! skewedTextPage(-2).document.dataRepresentation()!, contentType: "application/pdf")
        var options = fastOptions
        options.processing.deskew = true
        let session = ScanSession(client: MockScanner(passes: [[skewed]]), mode: .simplex, options: options)
        session.start()
        await waitUntil(session) { $0 == .finished }
        let page = try! #require(session.result.first)
        #expect(abs(page.skew + 2) < 0.1 && page.isStraightened)
    }
}

@MainActor @Suite struct PageModelTests {
    private func model() -> (PageModel, UndoManager) {
        let pages = (0..<4).map { _ in Page(original: try! syntheticPage()) }
        let model = PageModel(pages: pages)
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        return (model, undo)
    }

    private func step(_ undo: UndoManager, _ action: () -> Void) {
        undo.beginUndoGrouping()
        action()
        undo.endUndoGrouping()
    }

    @Test func rotateUndoRedo() {
        let (model, undo) = model()
        let id = model.pages[1].id
        step(undo) { model.rotate([id], by: 90) }
        step(undo) { model.rotate([id], by: -180) }
        #expect(model.pages[1].rotation == 270)
        undo.undo()
        #expect(model.pages[1].rotation == 90)
        undo.undo()
        #expect(model.pages[1].rotation == 0)
        undo.redo()
        #expect(model.pages[1].rotation == 90)
    }

    @Test func deleteAndMoveUndo() {
        let (model, undo) = model()
        let ids = model.pages.map(\.id)
        step(undo) { model.delete([ids[0]]) }
        #expect(model.pages.map(\.id) == Array(ids[1...]))
        step(undo) { model.move([ids[3]], before: ids[1]) }
        #expect(model.pages.map(\.id) == [ids[3], ids[1], ids[2]])
        step(undo) { model.move([ids[3]], before: nil) }
        #expect(model.pages.map(\.id) == [ids[1], ids[2], ids[3]])
        undo.undo(); undo.undo(); undo.undo()
        #expect(model.pages.map(\.id) == ids)
    }

    @Test func hiddenPagesAreNotExported() {
        let (model, undo) = model()
        step(undo) { model.setHidden([model.pages[0].id, model.pages[2].id], true) }
        #expect(model.exportItems.count == 2)
        let document = PDFExporter.document(model.exportItems, title: "Test")
        #expect(document.pageCount == 2)
        #expect(document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Test")
        undo.undo()
        #expect(model.exportItems.count == 4)
    }

    @Test func savedPDFRoundTrips() throws {
        let (model, undo) = model()
        step(undo) { model.rotate([model.pages[0].id], by: 90) }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "a.pdf")
        try PDFExporter.write(PDFExporter.document(model.exportItems, title: "Brief"), to: url)
        let reopened = try PageModel(contentsOf: url)
        #expect(reopened.pages.count == 4 && reopened.title == "Brief")
        #expect(reopened.pages[0].original.page.rotation == 90)
    }
}

@Suite struct FileNameTests {
    private let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 14, minute: 5))!

    @Test func standardPattern() {
        #expect(FileNamePattern.fileName(title: "Finanzamt", date: date) == "2026-11-27_Finanzamt.pdf")
    }

    @Test func letterDateWinsOverScanDate() {
        let written = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 10, day: 3))!
        #expect(FileNamePattern.fileName(title: "Finanzamt", date: date, letterDate: written) == "2026-10-03_Finanzamt.pdf")
        #expect(FileNamePattern.fileName(pattern: "{datum}_{uhrzeit}_{titel}", title: "Finanzamt", date: date, letterDate: written)
                == "2026-11-27_1405_Finanzamt.pdf")
    }

    @Test func emptyTitleDropsSeparator() {
        #expect(FileNamePattern.fileName(title: "  ", date: date) == "2026-11-27.pdf")
        #expect(FileNamePattern.fileName(pattern: "{titel}", title: "", date: date) == "2026-11-27_1405.pdf")
    }

    @Test func titleIsSanitized() {
        #expect(FileNamePattern.fileName(title: "AOK: Bescheid 1/2026", date: date) == "2026-11-27_AOK- Bescheid 1-2026.pdf")
    }

    @Test func uniqueURLAppendsCounter() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: folder.appending(path: "a.pdf"))
        #expect(FileNamePattern.uniqueURL(for: "a.pdf", in: folder).lastPathComponent == "a 2.pdf")
        #expect(FileNamePattern.uniqueURL(for: "b.pdf", in: folder).lastPathComponent == "b.pdf")
    }
}

private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder.resolvingSymlinksInPath()
}

@MainActor @Suite struct LibraryStoreTests {
    @Test func mirrorsFoldersAndSeesChangesInSubfolders() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try syntheticPDF(pages: 2).write(to: root.appending(path: "old.pdf"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: root.appending(path: "old.pdf").path)
        try Data("x".utf8).write(to: root.appending(path: "notes.txt"))
        try FileManager.default.createDirectory(at: root.appending(path: "Versicherung/Auto"), withIntermediateDirectories: true)

        let store = LibraryStore()
        store.watch(root)
        #expect(store.nodes.map(\.name) == ["Versicherung", "old.pdf"])
        #expect(store.nodes[0].children?.map(\.name) == ["Auto"])
        #expect(store.allFiles.first?.pageCount == 2)
        #expect(store.allFolders.map(\.depth) == [0, 1, 2])

        // Written by "someone else" deep inside: FSEvents must pick it up.
        try syntheticPDF(pages: 1).write(to: root.appending(path: "Versicherung/Auto/new.pdf"))
        for _ in 0..<150 where store.allFiles.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(store.allFiles.map(\.name) == ["new.pdf", "old.pdf"])
        #expect(store.nodes[0].documentCount == 1)
    }

    @Test func createMoveAndRename() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try syntheticPDF(pages: 1).write(to: root.appending(path: "a.pdf"))
        try syntheticPDF(pages: 1).write(to: root.appending(path: "b.pdf"))
        let store = LibraryStore()
        store.watch(root)

        let first = try store.createFolder(in: root)
        let second = try store.createFolder(in: root)
        #expect([first.lastPathComponent, second.lastPathComponent] == ["Neuer Ordner", "Neuer Ordner 2"])

        let renamed = try store.rename(first, to: "Finanzamt")
        let moved = try store.move([root.appending(path: "a.pdf"), root.appending(path: "b.pdf")], into: renamed)
        #expect(moved.map(\.to.lastPathComponent) == ["a.pdf", "b.pdf"])
        #expect(store.nodes.first { $0.name == "Finanzamt" }?.documentCount == 2)

        // A folder never moves into itself or its own subfolder.
        let inner = try store.createFolder(in: renamed, named: "Inner")
        #expect(try store.move([renamed], into: inner).isEmpty)
        #expect(FileManager.default.fileExists(atPath: renamed.path))

        // Name clash on move gets a counter; rename keeps the .pdf extension.
        try syntheticPDF(pages: 1).write(to: root.appending(path: "a.pdf"))
        #expect(try store.move([root.appending(path: "a.pdf")], into: renamed).first?.to.lastPathComponent == "a 2.pdf")
        #expect(try store.rename(renamed.appending(path: "b.pdf"), to: "Bescheid").lastPathComponent == "Bescheid.pdf")
    }
}

/// Answers every request with a canned response and records what was sent.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var response: (Int, Data) = (200, Data())
    nonisolated(unsafe) static var lastRequest: URLRequest?
    nonisolated(unsafe) static var lastBody: Data?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lastRequest = request
        Self.lastBody = request.httpBody ?? request.httpBodyStream.map { stream in
            stream.open(); defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 65536)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
            return data
        }
        let http = HTTPURLResponse(url: request.url!, statusCode: Self.response.0, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.response.1)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized) struct FintaraTests {
    private func client() -> FintaraClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return FintaraClient(server: "https://fintara.example.org/api/", token: "secret", session: URLSession(configuration: config))!
    }

    @Test func normalisesServerAddress() {
        #expect(client().endpoint.absoluteString == "https://fintara.example.org/api/documents")
        #expect(FintaraClient(server: "fintara", token: "x") == nil)
        #expect(FintaraClient(server: "https://fintara.example.org", token: "") == nil)
    }

    @Test func connectionCheckMapsStatusCodes() async throws {
        StubProtocol.response = (400, Data(#"{"message":"Keine Datei erhalten."}"#.utf8))
        #expect(try await client().checkConnection() == .valid)
        #expect(StubProtocol.lastRequest?.value(forHTTPHeaderField: FintaraClient.tokenHeader) == "secret")
        StubProtocol.response = (401, Data())
        #expect(try await client().checkConnection() == .invalidToken)
        StubProtocol.response = (502, Data())
        #expect(try await client().checkConnection() == .unexpected(502))
    }

    @Test func uploadsPDFAsMultipartAndParsesResult() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "2026-11-27_1405_Finanzamt.pdf")
        try syntheticPDF(pages: 1).write(to: file)

        StubProtocol.response = (201, Data(#"[{"fileName":"2026-11-27_1405_Finanzamt.pdf","documentId":"d1","alreadyKnown":true,"enrichedFields":[],"error":null}]"#.utf8))
        let result = try await client().upload(file)
        #expect(result == .init(fileName: "2026-11-27_1405_Finanzamt.pdf", documentId: "d1", alreadyKnown: true, error: nil))
        let body = String(decoding: StubProtocol.lastBody ?? Data(), as: UTF8.self)
        #expect(body.contains(#"name="files"; filename="2026-11-27_1405_Finanzamt.pdf""#))
        #expect(body.contains("Content-Type: application/pdf"))
        #expect(StubProtocol.lastRequest?.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)

        StubProtocol.response = (401, Data())
        await #expect(throws: FintaraClient.Failure.invalidToken) { try await client().upload(file) }
        StubProtocol.response = (201, Data(#"[{"fileName":"x","documentId":null,"alreadyKnown":false,"enrichedFields":[],"error":"kaputt"}]"#.utf8))
        await #expect(throws: FintaraClient.Failure.rejected("kaputt")) { try await client().upload(file) }
    }

    @Test func markSurvivesMoveAndCanBeCleared() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "a.pdf")
        try syntheticPDF(pages: 1).write(to: file)
        #expect(FintaraMark.date(file) == nil)
        FintaraMark.set(file, date: Date(timeIntervalSince1970: 1_800_000_000))
        let moved = folder.appending(path: "b.pdf")
        try FileManager.default.moveItem(at: file, to: moved)
        #expect(FintaraMark.date(moved) == Date(timeIntervalSince1970: 1_800_000_000))
        FintaraMark.clear(moved)
        #expect(FintaraMark.date(moved) == nil)
    }
}
