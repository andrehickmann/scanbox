import ScanboxKit
import SwiftUI
import UIKit

enum PrinterState: Equatable {
    case searching, ready(paper: Bool), busy, stopped, offline

    var label: String {
        switch self {
        case .searching: "sucht Drucker …"
        case .ready(let paper): paper ? "bereit · Papier eingelegt" : "bereit"
        case .busy: "beschäftigt"
        case .stopped: "Störung am Gerät"
        case .offline: "nicht erreichbar"
        }
    }

    var color: Color {
        switch self {
        case .ready: .green
        case .busy, .searching: .orange
        case .stopped, .offline: .red
        }
    }
}

/// State of the iPhone app: printer, running scan, open document, storage folder and settings.
@MainActor @Observable
final class PhoneModel {
    private let defaults = UserDefaults.standard

    var manualHost: String { didSet { defaults.set(manualHost, forKey: "manualHost") } }
    var fileNamePattern: String { didSet { defaults.set(fileNamePattern, forKey: "fileNamePattern") } }
    var suggestTitles: Bool { didSet { defaults.set(suggestTitles, forKey: "suggestTitles") } }
    var fintaraServer: String { didSet { defaults.set(fintaraServer, forKey: "fintaraServer") } }
    var fintaraAutoSend: Bool { didSet { defaults.set(fintaraAutoSend, forKey: "fintaraAutoSend") } }
    var fintaraToken: String {
        didSet { Keychain.write(fintaraToken) }
    }

    let browser = ScannerBrowser()
    private(set) var printer = PrinterState.searching
    var session: ScanSession? {
        didSet { UIApplication.shared.isIdleTimerDisabled = session != nil }
    }
    var document: PageModel? {
        didSet {
            guard document !== oldValue else { return }
            namingTask?.cancel()
            namingTask = nil
        }
    }
    /// Camera pages being read (straightening is done by the camera, text recognition here).
    private(set) var isImporting = false
    private(set) var isSaving = false
    var alert: String?
    var notice: String?
    /// Newest PDFs in the storage folder.
    private(set) var recent: [URL] = []
    /// A folder chosen in the Files app (e.g. in iCloud Drive); nil means the app's own folder.
    private(set) var chosenFolder: URL?
    @ObservationIgnored private var namingTask: Task<Void, Never>?

    init() {
        defaults.register(defaults: ["fileNamePattern": FileNamePattern.standard, "suggestTitles": true])
        manualHost = defaults.string(forKey: "manualHost") ?? ""
        fileNamePattern = defaults.string(forKey: "fileNamePattern") ?? FileNamePattern.standard
        suggestTitles = defaults.bool(forKey: "suggestTitles")
        fintaraServer = defaults.string(forKey: "fintaraServer") ?? ""
        fintaraAutoSend = defaults.bool(forKey: "fintaraAutoSend")
        fintaraToken = Keychain.read() ?? ""
        restoreFolder()
        browser.start()
        reloadRecent()
        Task { await monitorPrinter() }
        #if DEBUG
        Task { await importDemo() }
        #endif
    }

    #if DEBUG
    /// The simulator has no camera: a PDF placed at `tmp/demo.pdf` in the app container is read
    /// like camera pages, so the review screen can be tried there.
    private func importDemo() async {
        let url = URL.temporaryDirectory.appending(path: "demo.pdf")
        guard let data = try? Data(contentsOf: url) else { return }
        try? FileManager.default.removeItem(at: url)
        let pages = PageDecoder.pages(from: ScannedDocument(data: data, contentType: "application/pdf"), resolution: 300)
        let processed = await PageProcessor.analyse(pages.compactMap { $0.document.dataRepresentation() },
                                                    options: ProcessingOptions(deskew: false, autoRotate: false, recognizeText: true))
        open(PageModel(pages: processed.compactMap(Page.init)))
    }
    #endif

    // MARK: Printer

    var host: String? {
        let manual = manualHost.trimmingCharacters(in: .whitespaces)
        return manual.isEmpty ? browser.found.first?.host : manual
    }

    var printerName: String {
        browser.found.first { $0.host == host }?.name ?? host ?? "Drucker im WLAN"
    }

    private func monitorPrinter() async {
        while !Task.isCancelled {
            if session == nil { await refreshPrinter() }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    func refreshPrinter() async {
        guard let host, let client = try? ESCLClient(host: host, timeout: 8, retries: 0) else {
            printer = .searching
            return
        }
        do {
            let status = try await client.status()
            switch status.state {
            case "Idle": printer = .ready(paper: status.adfLoaded)
            case "Processing", "Testing": printer = .busy
            default: printer = .stopped
            }
        } catch ESCLError.http(503) {
            printer = .busy
        } catch {
            printer = .offline
        }
    }

    func startScan(_ mode: ScanSession.Mode) {
        guard let host, let client = try? ESCLClient(host: host) else {
            alert = "Kein Drucker gefunden. Trag in den Einstellungen die Adresse ein oder prüfe, ob das iPhone im selben WLAN ist."
            return
        }
        var options = ScanOptions()
        options.processing = ProcessingOptions(deskew: true, autoRotate: true, recognizeText: true)
        let session = ScanSession(client: client, mode: mode, options: options)
        self.session = session
        session.start()
    }

    func finishScan() {
        guard let session else { return }
        let pages = session.result
        // Stops a pass still waiting for paper, e.g. when only the fronts are kept.
        session.cancel()
        self.session = nil
        open(PageModel(pages: pages))
        // A stack fed face down yields only the blank backs with the print showing through faintly.
        // ponytail: "under 3 text lines on every kept page" is a rough cut; tune if real letters trip it.
        if !pages.isEmpty, pages.filter({ !$0.isHidden }).allSatisfy({ ($0.text?.count ?? 0) < 3 }) {
            alert = "Auf den Seiten ist kaum Text zu erkennen. Lag der Stapel mit der Schrift nach unten im Einzug? Dann verwerfen und mit der Schrift nach oben neu scannen."
        }
    }

    func cancelScan() {
        session?.cancel()
        session = nil
    }

    // MARK: Camera

    /// Pages from the document camera, already cropped and straightened by VisionKit.
    func importCamera(_ images: [UIImage]) async {
        isImporting = true
        defer { isImporting = false }
        let pdfs: [Data] = images.compactMap { image in
            guard let jpeg = image.jpegData(compressionQuality: 0.8), let cg = image.cgImage else { return nil }
            // A photo has no resolution; size the page as wide as A4 (8.27 inches).
            let resolution = max(1, Int(Double(cg.width) / 8.27))
            return PageDecoder.pages(from: ScannedDocument(data: jpeg, contentType: "image/jpeg"), resolution: resolution)
                .first?.document.dataRepresentation()
        }
        let processed = await PageProcessor.analyse(pdfs, options: ProcessingOptions(deskew: false, autoRotate: true, recognizeText: true))
        open(PageModel(pages: processed.compactMap(Page.init)))
    }

    // MARK: Document

    private func open(_ document: PageModel) {
        guard !document.pages.isEmpty else { return }
        self.document = document
        document.markUnsaved()
        let count = document.detectLetters()
        // The Mac offers the subject line as a button; the phone has no room for it and fills it in.
        if document.title.isEmpty, let suggestion = document.suggestedTitle { document.title = suggestion }
        if count > 1 { show("\(count) Briefe erkannt – Grenzen bitte prüfen") }
    }

    func discardDocument() { document = nil }

    /// Same as on the Mac: the on-device model reads one letter after another in the background.
    func nameLetters() {
        guard namingTask == nil, suggestTitles, LetterNamer.status == .ready else { return }
        namingTask = Task { [weak self] in
            while !Task.isCancelled, let document = self?.document,
                  let letter = document.letters.first(where: { $0.naming == nil && $0.visiblePages.contains { $0.text != nil } }) {
                document.setNaming(.reading, for: letter.id)
                let name = await LetterNamer.name(letter.visiblePages.compactMap(\.text), recipient: "")
                document.setNaming(name.map(LetterNaming.done) ?? .failed, for: letter.id)
            }
            if !Task.isCancelled { self?.namingTask = nil }
        }
    }

    /// Writes one PDF per letter into the storage folder and closes the document.
    func save() async {
        guard let document, !isSaving else { return }
        let letters = document.letters.filter { !$0.visiblePages.isEmpty }
        guard !letters.isEmpty else { alert = "Alle Seiten sind ausgeblendet oder gelöscht."; return }
        isSaving = true
        defer { isSaving = false }
        var urls: [URL] = []
        for letter in letters {
            let name = FileNamePattern.fileName(pattern: fileNamePattern, title: letter.title, letterDate: letter.date)
            let url = FileNamePattern.uniqueURL(for: name, in: folder)
            do {
                guard let data = await PDFBuilder.build(letter.exportPages, title: letter.title, recognizeText: true) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                try PDFExporter.write(data, to: url)
                urls.append(url)
            } catch {
                alert = "Sichern fehlgeschlagen: \(error.localizedDescription)"
                reloadRecent()
                return
            }
        }
        self.document = nil
        reloadRecent()
        show(urls.count == 1 ? "Gesichert" : "\(urls.count) Briefe gesichert")
        if fintaraAutoSend, fintara != nil { await send(urls) }
    }

    // MARK: Storage

    var folder: URL { chosenFolder ?? URL.documentsDirectory }

    var folderName: String {
        chosenFolder.map { $0.lastPathComponent } ?? "Auf meinem iPhone › Scanbox"
    }

    private static let bookmarkKey = "folderBookmark"

    private func restoreFolder() {
        guard let data = defaults.data(forKey: Self.bookmarkKey) else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale),
              url.startAccessingSecurityScopedResource()
        else { return }
        if stale, let fresh = try? url.bookmarkData() { defaults.set(fresh, forKey: Self.bookmarkKey) }
        chosenFolder = url
    }

    func useFolder(_ url: URL?) {
        chosenFolder?.stopAccessingSecurityScopedResource()
        chosenFolder = nil
        defaults.removeObject(forKey: Self.bookmarkKey)
        if let url, url.startAccessingSecurityScopedResource() {
            defaults.set(try? url.bookmarkData(), forKey: Self.bookmarkKey)
            chosenFolder = url
        }
        reloadRecent()
    }

    func reloadRecent() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        recent = Array(files.filter { $0.pathExtension.lowercased() == "pdf" }.sorted { date($0) > date($1) }.prefix(5))
    }

    // MARK: Fintara

    var fintara: FintaraClient? { FintaraClient(server: fintaraServer, token: fintaraToken) }

    func send(_ urls: [URL]) async {
        guard let client = fintara else { alert = "Fintara ist nicht eingerichtet."; return }
        for url in urls {
            do {
                _ = try await client.upload(url)
                FintaraMark.set(url)
            } catch {
                alert = "\(url.lastPathComponent) nicht an Fintara übergeben: \(error.localizedDescription)"
                return
            }
        }
        reloadRecent()
        show(urls.count == 1 ? "An Fintara übergeben" : "\(urls.count) Dokumente an Fintara übergeben")
    }

    func show(_ message: String) {
        notice = message
        Task {
            try? await Task.sleep(for: .seconds(3))
            if notice == message { notice = nil }
        }
    }
}
