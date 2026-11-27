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
    var fileNamePattern: String { didSet { defaults.set(fileNamePattern, forKey: "fileNamePattern") } }
    var revealAfterSave: Bool { didSet { defaults.set(revealAfterSave, forKey: "revealAfterSave") } }
    var fintaraServer: String { didSet { defaults.set(fintaraServer, forKey: "fintaraServer") } }
    var fintaraAutoSend: Bool { didSet { defaults.set(fintaraAutoSend, forKey: "fintaraAutoSend") } }
    /// Device token, kept in the keychain rather than in UserDefaults.
    var fintaraToken: String { didSet { Keychain.write(fintaraToken) } }

    init() {
        defaults.register(defaults: [
            "colorMode": ColorMode.grayscale.rawValue, "resolution": 300, "duplexByDefault": true,
            "backRotation": 0, "detectBlankPages": true, "blankThreshold": BlankPageDetector.defaultThreshold,
            "deskew": true, "fileNamePattern": FileNamePattern.standard, "revealAfterSave": false,
        ])
        manualHost = defaults.string(forKey: "manualHost") ?? ""
        colorMode = ColorMode(rawValue: defaults.string(forKey: "colorMode") ?? "") ?? .grayscale
        resolution = defaults.integer(forKey: "resolution")
        duplexByDefault = defaults.bool(forKey: "duplexByDefault")
        backRotation = defaults.integer(forKey: "backRotation")
        detectBlankPages = defaults.bool(forKey: "detectBlankPages")
        blankThreshold = defaults.double(forKey: "blankThreshold")
        deskew = defaults.bool(forKey: "deskew")
        fileNamePattern = defaults.string(forKey: "fileNamePattern") ?? FileNamePattern.standard
        revealAfterSave = defaults.bool(forKey: "revealAfterSave")
        fintaraServer = defaults.string(forKey: "fintaraServer") ?? ""
        fintaraAutoSend = defaults.bool(forKey: "fintaraAutoSend")
        fintaraToken = Keychain.read() ?? ""
    }

    var fintara: FintaraClient? { FintaraClient(server: fintaraServer, token: fintaraToken) }

    var scanOptions: ScanOptions {
        var options = ScanOptions()
        options.settings.colorMode = colorMode
        options.settings.resolution = resolution
        options.detectBlankPages = detectBlankPages
        options.blankThreshold = blankThreshold
        options.deskew = deskew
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
    var document: PageModel?
    var alert: AppAlert?
    /// Short confirmation shown at the bottom of the window.
    var notice: String?
    /// Folder selected in the library; new scans are filed there.
    var selectedFolder: URL?
    /// Where the open document will be saved if it is new.
    var documentFolder: URL?
    private(set) var isSending = false

    init() {
        restoreFolder()
        browser.start()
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

    func startScan(_ mode: ScanSession.Mode) {
        guard let host, let client = try? ESCLClient(host: host) else {
            alert = AppAlert(title: "Kein Scanner gefunden",
                             message: "Trag in den Einstellungen unter „Scanner“ die Adresse des Druckers ein.")
            return
        }
        if document?.hasChanges == true {
            alert = AppAlert(title: "Ungesicherte Änderungen", message: "Sichere oder verwirf das offene Dokument, bevor du einen neuen Scan startest.")
            return
        }
        session?.cancel()
        let session = ScanSession(client: client, mode: mode, options: preferences.scanOptions)
        self.session = session
        session.start()
    }

    /// Hands the scanned pages to the editor.
    func finishScan() {
        guard let session else { return }
        document = PageModel(pages: session.result)
        documentFolder = selectedFolder ?? folder
        self.session = nil
    }

    func cancelScan() {
        session?.cancel()
        session = nil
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

    func closeDocument() { document = nil }

    /// Saves into the storage folder. An opened file is overwritten unless `asNewFile`.
    @discardableResult
    func save(asNewFile: Bool = false) -> URL? {
        guard let document else { return nil }
        guard let folder else { chooseFolder(); return nil }
        guard !document.visiblePages.isEmpty else {
            alert = AppAlert(title: "Nichts zu sichern", message: "Alle Seiten sind ausgeblendet oder gelöscht.")
            return nil
        }
        let url: URL
        if let source = document.sourceURL, !asNewFile {
            url = source
        } else {
            let name = FileNamePattern.fileName(pattern: preferences.fileNamePattern, title: document.title)
            let target = (asNewFile ? document.sourceURL?.deletingLastPathComponent() : nil) ?? documentFolder ?? folder
            url = FileNamePattern.uniqueURL(for: name, in: target)
        }
        do {
            try PDFExporter.write(PDFExporter.document(document.exportItems, title: document.title), to: url)
            // This content is new to Fintara, even if an earlier version was sent.
            FintaraMark.clear(url)
            document.markSaved(as: url)
            library.reload()
            if preferences.revealAfterSave { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            if preferences.fintaraAutoSend, preferences.fintara != nil { Task { await sendToFintara([url]) } }
            return url
        } catch {
            alert = AppAlert(title: "Sichern fehlgeschlagen",
                             message: "\(error.localizedDescription)\nIst der Ablageordner noch vorhanden?",
                             offersFolderChoice: true)
            return nil
        }
    }

    // MARK: Fintara

    /// Saves the open document if needed, then sends it.
    func sendDocumentToFintara() async {
        guard let document else { return }
        if document.hasChanges || document.sourceURL == nil {
            // With auto-send on, saving already hands the file over.
            guard save() != nil, !preferences.fintaraAutoSend else { return }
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
