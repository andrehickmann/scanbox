import AppKit
import ScanboxKit
import Foundation
import Observation

/// User preferences, persisted in UserDefaults.
@MainActor @Observable
final class Preferences {
    private let defaults = UserDefaults.standard

    var manualHost: String { didSet { defaults.set(manualHost, forKey: "manualHost") } }
    var colorMode: ColorMode { didSet { defaults.set(colorMode.rawValue, forKey: "colorMode") } }
    var resolution: Int { didSet { defaults.set(resolution, forKey: "resolution") } }
    var duplexByDefault: Bool { didSet { defaults.set(duplexByDefault, forKey: "duplexByDefault") } }
    var backRotation: Int { didSet { defaults.set(backRotation, forKey: "backRotation") } }
    var detectBlankPages: Bool { didSet { defaults.set(detectBlankPages, forKey: "detectBlankPages") } }
    var blankThreshold: Double { didSet { defaults.set(blankThreshold, forKey: "blankThreshold") } }
    var deskew: Bool { didSet { defaults.set(deskew, forKey: "deskew") } }
    var autoRotate: Bool { didSet { defaults.set(autoRotate, forKey: "autoRotate") } }
    var recognizeText: Bool { didSet { defaults.set(recognizeText, forKey: "recognizeText") } }
    var compression: Compression { didSet { defaults.set(compression.rawValue, forKey: "compression") } }
    var fileNamePattern: String { didSet { defaults.set(fileNamePattern, forKey: "fileNamePattern") } }
    var revealAfterSave: Bool { didSet { defaults.set(revealAfterSave, forKey: "revealAfterSave") } }
    var fintaraServer: String { didSet { defaults.set(fintaraServer, forKey: "fintaraServer") } }
    var fintaraAutoSend: Bool { didSet { defaults.set(fintaraAutoSend, forKey: "fintaraAutoSend") } }
    var suggestTitles: Bool { didSet { defaults.set(suggestTitles, forKey: "suggestTitles") } }
    /// Device token, kept in the keychain rather than in UserDefaults. Read on first use:
    /// after a rebuild macOS asks before handing it out, and that must not block the app start.
    var fintaraToken: String {
        get {
            access(keyPath: \.fintaraToken)
            if storedToken == nil { storedToken = Keychain.read() ?? "" }
            return storedToken ?? ""
        }
        set {
            withMutation(keyPath: \.fintaraToken) { storedToken = newValue }
            Keychain.write(newValue)
        }
    }
    @ObservationIgnored private var storedToken: String?

    init() {
        defaults.register(defaults: [
            "colorMode": ColorMode.grayscale.rawValue, "resolution": 300, "duplexByDefault": true,
            "backRotation": 0, "detectBlankPages": true, "blankThreshold": BlankPageDetector.defaultThreshold,
            "deskew": true, "fileNamePattern": FileNamePattern.standard, "revealAfterSave": false,
            "autoRotate": true, "recognizeText": true, "compression": Compression.original.rawValue,
            "suggestTitles": true,
        ])
        manualHost = defaults.string(forKey: "manualHost") ?? ""
        colorMode = ColorMode(rawValue: defaults.string(forKey: "colorMode") ?? "") ?? .grayscale
        resolution = defaults.integer(forKey: "resolution")
        duplexByDefault = defaults.bool(forKey: "duplexByDefault")
        backRotation = defaults.integer(forKey: "backRotation")
        detectBlankPages = defaults.bool(forKey: "detectBlankPages")
        blankThreshold = defaults.double(forKey: "blankThreshold")
        deskew = defaults.bool(forKey: "deskew")
        autoRotate = defaults.bool(forKey: "autoRotate")
        recognizeText = defaults.bool(forKey: "recognizeText")
        compression = Compression(rawValue: defaults.string(forKey: "compression") ?? "") ?? .original
        fileNamePattern = defaults.string(forKey: "fileNamePattern") ?? FileNamePattern.standard
        revealAfterSave = defaults.bool(forKey: "revealAfterSave")
        fintaraServer = defaults.string(forKey: "fintaraServer") ?? ""
        fintaraAutoSend = defaults.bool(forKey: "fintaraAutoSend")
        suggestTitles = defaults.bool(forKey: "suggestTitles")
    }

    var fintara: FintaraClient? { FintaraClient(server: fintaraServer, token: fintaraToken) }
    /// Cheap check for the UI; the token itself is only read when sending.
    var fintaraConfigured: Bool { !fintaraServer.trimmingCharacters(in: .whitespaces).isEmpty }

    var scanOptions: ScanOptions {
        var options = ScanOptions()
        options.settings.colorMode = colorMode
        options.settings.resolution = resolution
        options.detectBlankPages = detectBlankPages
        options.blankThreshold = blankThreshold
        options.processing = ProcessingOptions(deskew: deskew, autoRotate: autoRotate, recognizeText: recognizeText)
        options.backRotation = backRotation
        return options
    }
}

enum ScannerState: Equatable {
    case searching, ready, waking, busy, stopped, offline

    var label: String {
        switch self {
        case .searching: "Suche Scanner …"
        case .ready: "bereit"
        case .waking: "wacht auf …"
        case .busy: "beschäftigt"
        case .stopped: "Störung am Gerät"
        case .offline: "nicht erreichbar"
        }
    }
}

struct AppAlert: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    var offersFolderChoice = false
}

@MainActor @Observable
final class AppModel {
    let preferences = Preferences()
    let library = LibraryStore()
    let browser = ScannerBrowser()

    private(set) var folder: URL?
    private(set) var scannerState = ScannerState.searching
    private(set) var adfLoaded = false
    private(set) var scannerName: String?

    var session: ScanSession?
    var document: PageModel? {
        didSet {
            guard document !== oldValue else { return }
            namingTask?.cancel()
            namingTask = nil
        }
    }
    /// Reads the open document's letters one after another, see `nameLetters()`.
    @ObservationIgnored private var namingTask: Task<Void, Never>?
    var alert: AppAlert?
    /// Short confirmation shown at the bottom of the window.
    var notice: String?
    /// Folder selected in the library; new scans are filed there.
    var selectedFolder: URL?
    /// Where the open document will be saved if it is new.
    var documentFolder: URL?
    private(set) var isSending = false
    /// Pages written so far while saving, nil when not saving.
    private(set) var saveProgress: (done: Int, total: Int)?
    /// The open document gets the scanned pages appended instead of becoming a new one.
    private(set) var isAppendingScan = false
    /// Raw pages behind the unsaved document; removed once it is saved or discarded.
    private var documentRecorders: [SessionRecorder] = []
    /// Sessions a crash or quit left behind, offered for restoring at launch.
    var pendingSessions: [SessionRecorder.Stored] = []

    init() {
        restoreFolder()
        browser.start()
        pendingSessions = SessionRecorder.pending()
        Task { await monitorScanner() }
    }

    // MARK: Scanner

    /// Manual host wins; otherwise the first scanner found via Bonjour.
    var host: String? {
        let manual = preferences.manualHost.trimmingCharacters(in: .whitespaces)
        return manual.isEmpty ? browser.found.first?.host : manual
    }

    private func monitorScanner() async {
        while !Task.isCancelled {
            if session == nil || session?.phase == .finished { await refreshStatus() }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    func refreshStatus() async {
        guard let host, let client = try? ESCLClient(host: host, timeout: 8, retries: 0) else {
            scannerState = .searching
            return
        }
        let started = ContinuousClock.now
        do {
            let status = try await client.status()
            adfLoaded = status.adfLoaded
            scannerName = browser.found.first { $0.host == host }?.name ?? host
            switch status.state {
            case "Idle": scannerState = ContinuousClock.now - started > .seconds(2) ? .waking : .ready
            case "Processing", "Testing": scannerState = .busy
            default: scannerState = .stopped
            }
        } catch ESCLError.http(503) {
            scannerState = .busy
        } catch {
            scannerState = .offline
        }
    }

    func startScan(_ mode: ScanSession.Mode, appending: Bool = false) {
        guard let host, let client = try? ESCLClient(host: host) else {
            alert = AppAlert(title: "Kein Scanner gefunden",
                             message: "Trag in den Einstellungen unter „Scanner“ die Adresse des Druckers ein.")
            return
        }
        if !appending, document?.hasChanges == true {
            alert = AppAlert(title: "Ungesicherte Änderungen", message: "Sichere oder verwirf das offene Dokument, bevor du einen neuen Scan startest.")
            return
        }
        session?.cancel()
        isAppendingScan = appending && document != nil
        let session = ScanSession(client: client, mode: mode, options: preferences.scanOptions,
                                  recorder: try? SessionRecorder(mode: mode))
        self.session = session
        session.start()
    }

    /// Hands the scanned pages to the editor: a new document, or appended to the open one.
    func finishScan() {
        guard let session else { return }
        if isAppendingScan, let document {
            document.insert(session.result)
        } else {
            discardRecorders()
            document = PageModel(pages: session.result)
            documentFolder = selectedFolder ?? folder
            announceLetters()
        }
        if let recorder = session.recorder { documentRecorders.append(recorder) }
        isAppendingScan = false
        self.session = nil
    }

    /// Marks where letters start in a stack scanned in one go and says how many there are.
    func announceLetters() {
        guard let document else { return }
        let count = document.detectLetters()
        if count > 1 { show("\(count) Briefe erkannt – Grenzen bitte prüfen") }
    }

    /// Has the on-device model suggest a title and date for every letter not read yet. One letter at
    /// a time and in the background: it takes seconds to a minute per letter.
    func nameLetters() {
        guard namingTask == nil, preferences.suggestTitles, LetterNamer.status == .ready else { return }
        namingTask = Task { [weak self] in
            while !Task.isCancelled, let document = self?.document,
                  let letter = document.letters.first(where: { $0.naming == nil && $0.visiblePages.contains { $0.text != nil } }) {
                document.setNaming(.reading, for: letter.id)
                let name = await LetterNamer.name(letter.visiblePages.compactMap(\.text), recipient: NSFullUserName())
                document.setNaming(name.map(LetterNaming.done) ?? .failed, for: letter.id)
            }
            // A cancelled run was already replaced or dropped along with its document.
            if !Task.isCancelled { self?.namingTask = nil }
        }
    }

    private func discardRecorders() {
        documentRecorders.forEach { $0.discard() }
        documentRecorders = []
    }

    /// Rebuilds the documents of interrupted scans into one editor document.
    func restorePendingSessions() async {
        let sessions = pendingSessions
        pendingSessions = []
        var pages: [Page] = []
        for stored in sessions { pages += await ScanSession.restore(stored, options: preferences.scanOptions) }
        guard !pages.isEmpty else { return }
        let restored = PageModel(pages: pages)
        restored.markUnsaved()
        document = restored
        documentFolder = selectedFolder ?? folder
        documentRecorders = sessions.map(\.recorder)
        show("\(pages.count) Seiten wiederhergestellt – bitte prüfen und sichern")
        announceLetters()
    }

    func discardPendingSessions() {
        pendingSessions.forEach { $0.recorder.discard() }
        pendingSessions = []
    }

    func cancelScan() {
        session?.cancel()
        session = nil
        isAppendingScan = false
    }

    // MARK: Folder

    private static let bookmarkKey = "folderBookmark"

    private func restoreFolder() {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, bookmarkDataIsStale: &stale),
              url.startAccessingSecurityScopedResource()
        else { return }
        if stale, let fresh = try? url.bookmarkData(options: .withSecurityScope) {
            UserDefaults.standard.set(fresh, forKey: Self.bookmarkKey)
        }
        useFolder(url)
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Als Ablageordner verwenden"
        panel.message = "Wähle den Ordner, in dem Scanbox die PDFs ablegt, zum Beispiel Dokumente/Scans."
        // The sandbox maps ~ to the container, so point at the real home folder.
        if let home = getpwuid(getuid())?.pointee.pw_dir {
            panel.directoryURL = URL(filePath: String(cString: home)).appending(path: "Documents")
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let bookmark = try url.bookmarkData(options: .withSecurityScope)
            UserDefaults.standard.set(bookmark, forKey: Self.bookmarkKey)
            folder?.stopAccessingSecurityScopedResource()
            _ = url.startAccessingSecurityScopedResource()
            useFolder(url)
        } catch {
            alert = AppAlert(title: "Ordner nicht verwendbar", message: error.localizedDescription)
        }
    }

    private func useFolder(_ url: URL) {
        folder = url
        library.watch(url)
    }

    // MARK: Documents

    func open(_ url: URL) {
        guard document?.sourceURL != url else { return }
        if document?.hasChanges == true {
            alert = AppAlert(title: "Ungesicherte Änderungen", message: "Sichere oder verwirf das offene Dokument zuerst.")
            return
        }
        do {
            document = try PageModel(contentsOf: url)
        } catch {
            alert = AppAlert(title: "PDF lässt sich nicht öffnen", message: error.localizedDescription)
        }
    }

    func closeDocument() {
        document = nil
        discardRecorders()
    }

    /// Saves into the storage folder. An opened file is overwritten unless `asNewFile`.
    @discardableResult
    func save(asNewFile: Bool = false) async -> URL? {
        guard let document, saveProgress == nil else { return nil }
        guard let folder else { chooseFolder(); return nil }
        if document.letters.count > 1 { return await saveLetters(keepingSource: asNewFile)?.first }
        guard !document.visiblePages.isEmpty else {
            alert = AppAlert(title: "Nichts zu sichern", message: "Alle Seiten sind ausgeblendet oder gelöscht.")
            return nil
        }
        let url: URL
        if let source = document.sourceURL, !asNewFile {
            url = source
        } else {
            let name = FileNamePattern.fileName(pattern: preferences.fileNamePattern, title: document.title,
                                                letterDate: document.letters.first?.date)
            let target = (asNewFile ? document.sourceURL?.deletingLastPathComponent() : nil) ?? documentFolder ?? folder
            url = FileNamePattern.uniqueURL(for: name, in: target)
        }
        guard await write(document.exportPages, title: document.title, to: url) else { return nil }
        document.markSaved(as: url)
        discardRecorders()
        if preferences.revealAfterSave { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        if preferences.fintaraAutoSend, preferences.fintaraConfigured { Task { await sendToFintara([url]) } }
        return url
    }

    /// Builds the PDF (rotation baked in, compression and text layer as set) and writes it atomically.
    private func write(_ pages: [ExportPage], title: String, to url: URL) async -> Bool {
        saveProgress = (0, pages.count)
        defer { saveProgress = nil }
        let data = await PDFBuilder.build(pages, title: title, compression: preferences.compression,
                                          recognizeText: preferences.recognizeText) { done in
            Task { @MainActor in self.saveProgress = (done, pages.count) }
        }
        do {
            guard let data else { throw CocoaError(.fileWriteUnknown) }
            try PDFExporter.write(data, to: url)
            // This content is new to Fintara, even if an earlier version was sent.
            FintaraMark.clear(url)
            library.reload()
            return true
        } catch {
            alert = AppAlert(title: "Sichern fehlgeschlagen",
                             message: "\(error.localizedDescription)\nIst der Ablageordner noch vorhanden?",
                             offersFolderChoice: true)
            return false
        }
    }

    /// Saves each letter of the open document as a file of its own and closes the document.
    /// An opened file is overwritten by the first letter, the others go next to it as new files;
    /// with `keepingSource` all letters become new files. Returns the written files.
    func saveLetters(keepingSource: Bool = false) async -> [URL]? {
        guard let document, let folder else { return nil }
        let letters = document.letters.filter { !$0.visiblePages.isEmpty }
        guard !letters.isEmpty else {
            alert = AppAlert(title: "Nichts zu sichern", message: "Alle Seiten sind ausgeblendet oder gelöscht.")
            return nil
        }
        let target = document.sourceURL?.deletingLastPathComponent() ?? documentFolder ?? folder
        let source = keepingSource ? nil : document.sourceURL
        func newURL(_ letter: PageModel.Letter) -> URL {
            let name = FileNamePattern.fileName(pattern: preferences.fileNamePattern, title: letter.title, letterDate: letter.date)
            return FileNamePattern.uniqueURL(for: name, in: target)
        }
        // New files first: the opened file is only overwritten once every other letter is safely written.
        var urls: [URL] = []
        for letter in letters.dropFirst() {
            let url = newURL(letter)
            guard await write(letter.exportPages, title: letter.title, to: url) else { return nil }
            urls.append(url)
        }
        let first = source ?? newURL(letters[0])
        guard await write(letters[0].exportPages, title: letters[0].title, to: first) else { return nil }
        urls.insert(first, at: 0)
        discardRecorders()
        self.document = nil
        if preferences.revealAfterSave { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        if preferences.fintaraAutoSend, preferences.fintaraConfigured { Task { await sendToFintara(urls) } }
        show("\(urls.count) Briefe gesichert")
        return urls
    }

    /// Pages of PDF files for inserting into the open document.
    func pages(of urls: [URL]) -> [Page] {
        urls.filter { $0.pathExtension.lowercased() == "pdf" }.flatMap { url -> [Page] in
            guard let data = try? Data(contentsOf: url) else { return [] }
            return PageDecoder.pages(from: ScannedDocument(data: data, contentType: "application/pdf"), resolution: 300).map { Page(original: $0) }
        }
    }

    func append(_ urls: [URL]) {
        guard let document else { return }
        let pages = pages(of: urls)
        document.insert(pages)
        show("\(pages.count) Seiten angehängt")
    }

    // MARK: Fintara

    /// Saves the open document if needed, then sends it.
    func sendDocumentToFintara() async {
        guard let document else { return }
        if document.letters.count > 1 {
            if let urls = await saveLetters(), !preferences.fintaraAutoSend { await sendToFintara(urls) }
            return
        }
        if document.hasChanges || document.sourceURL == nil {
            // With auto-send on, saving already hands the file over.
            guard await save() != nil, !preferences.fintaraAutoSend else { return }
        }
        if let url = document.sourceURL { await sendToFintara([url]) }
    }

    func sendToFintara(_ urls: [URL]) async {
        guard let client = preferences.fintara else {
            alert = AppAlert(title: "Fintara ist nicht eingerichtet",
                             message: "Trag in den Einstellungen unter „Fintara“ die Adresse und einen Geräte-Schlüssel ein.")
            return
        }
        let files = urls.filter { !LibraryStore.isDirectory($0) }
        guard !files.isEmpty else { return }
        isSending = true
        defer { isSending = false }
        var sent = 0, known = 0
        for url in files {
            do {
                let result = try await client.upload(url)
                FintaraMark.set(url)
                if result.alreadyKnown { known += 1 } else { sent += 1 }
            } catch {
                library.reload()
                alert = AppAlert(title: "Übergabe an Fintara fehlgeschlagen",
                                 message: "\(url.lastPathComponent): \(error.localizedDescription)\nDie Datei bleibt unverändert im Ablageordner.")
                return
            }
        }
        library.reload()
        let parts = [sent > 0 ? "\(sent == 1 ? "Dokument" : "\(sent) Dokumente") an Fintara übergeben" : nil,
                     known > 0 ? "\(known == 1 ? "1 war" : "\(known) waren") schon in Fintara" : nil]
        show(parts.compactMap { $0 }.joined(separator: " · "))
    }

    func show(_ message: String) {
        notice = message
        Task {
            try? await Task.sleep(for: .seconds(4))
            if notice == message { notice = nil }
        }
    }

    // MARK: Library actions

    func rename(_ url: URL, to newName: String) {
        do {
            let target = try library.rename(url, to: newName)
            follow(moves: [(url, target)])
        } catch {
            alert = AppAlert(title: "Umbenennen fehlgeschlagen", message: error.localizedDescription)
        }
    }

    /// Creates a folder in the selected folder (or the storage folder) and returns it.
    func createFolder(in parent: URL? = nil) -> URL? {
        guard let parent = parent ?? selectedFolder ?? folder else { return nil }
        do {
            return try library.createFolder(in: parent)
        } catch {
            alert = AppAlert(title: "Ordner anlegen fehlgeschlagen", message: error.localizedDescription)
            return nil
        }
    }

    func move(_ urls: [URL], into target: URL) {
        do {
            follow(moves: try library.move(urls, into: target))
        } catch {
            alert = AppAlert(title: "Verschieben fehlgeschlagen", message: error.localizedDescription)
        }
    }

    /// Keeps the open document and the scan target pointing at files that moved.
    private func follow(moves: [(from: URL, to: URL)]) {
        for (old, new) in moves {
            if let source = document?.sourceURL, source.path.hasPrefix(old.path) {
                document?.sourceURL = URL(filePath: new.path + source.path.dropFirst(old.path.count))
            }
            if selectedFolder == old { selectedFolder = new }
            if documentFolder == old { documentFolder = new }
        }
    }

    func moveToTrash(_ urls: [URL]) {
        for url in urls {
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                if document?.sourceURL == url, document?.hasChanges == false { document = nil }
                if selectedFolder == url { selectedFolder = nil }
            } catch {
                alert = AppAlert(title: "In den Papierkorb legen fehlgeschlagen", message: "\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        library.reload()
    }

    func openInPreview(_ urls: [URL]) {
        let preview = URL(filePath: "/System/Applications/Preview.app")
        NSWorkspace.shared.open(urls, withApplicationAt: preview, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// The Fintara device token as a generic password in the user's keychain.
enum Keychain {
    private static func query(service: String = "Scanbox Fintara") -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "device-token"]
    }

    static func read() -> String? {
        if let token = read(service: "Scanbox Fintara") { return token }
        // Moves a token saved before the app was renamed from BriefScan.
        guard let legacy = read(service: "BriefScan Fintara") else { return nil }
        write(legacy)
        SecItemDelete(query(service: "BriefScan Fintara") as CFDictionary)
        return legacy
    }

    private static func read(service: String) -> String? {
        var lookup = query(service: service)
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ token: String) {
        SecItemDelete(query() as CFDictionary)
        guard !token.isEmpty else { return }
        var item = query()
        item[kSecValueData as String] = Data(token.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }
}
