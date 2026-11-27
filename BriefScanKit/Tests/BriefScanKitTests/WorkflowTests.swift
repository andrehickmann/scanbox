import Foundation
import PDFKit
import Synchronization
import Testing
@testable import BriefScanKit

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
private func waitUntil(_ session: ScanSession, timeout: Duration = .seconds(10), _ done: (ScanSession.Phase) -> Bool) async {
    let deadline = ContinuousClock.now + timeout
    while !done(session.phase), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
}

private var fastOptions: ScanOptions {
    var options = ScanOptions()
    options.paperSettleTime = .zero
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
        let session = ScanSession(client: MockScanner(passes: [[skewed]]), mode: .simplex, options: fastOptions)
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
        #expect(FileNamePattern.fileName(title: "Finanzamt", date: date) == "2026-11-27_1405_Finanzamt.pdf")
    }

    @Test func emptyTitleDropsSeparator() {
        #expect(FileNamePattern.fileName(title: "  ", date: date) == "2026-11-27_1405.pdf")
        #expect(FileNamePattern.fileName(pattern: "{titel}", title: "", date: date) == "2026-11-27_1405.pdf")
    }

    @Test func titleIsSanitized() {
        #expect(FileNamePattern.fileName(title: "AOK: Bescheid 1/2026", date: date) == "2026-11-27_1405_AOK- Bescheid 1-2026.pdf")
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

@MainActor @Suite struct LibraryStoreTests {
    @Test func listsPDFsNewestFirstAndSeesNewFiles() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try syntheticPDF(pages: 2).write(to: folder.appending(path: "old.pdf"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: folder.appending(path: "old.pdf").path)
        try Data("x".utf8).write(to: folder.appending(path: "notes.txt"))

        let store = LibraryStore()
        store.watch(folder)
        #expect(store.items.map(\.name) == ["old.pdf"])
        #expect(store.items.first?.pageCount == 2)

        try syntheticPDF(pages: 1).write(to: folder.appending(path: "new.pdf"))
        for _ in 0..<100 where store.items.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(store.items.map(\.name) == ["new.pdf", "old.pdf"])
    }
}
