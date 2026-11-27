import AppKit
import BriefScanKit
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
    }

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
        panel.message = "Wähle den Ordner, in dem BriefScan die PDFs ablegt, zum Beispiel Dokumente/Scans."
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
    func save(asNewFile: Bool = false) {
        guard let document else { return }
        guard let folder else { return chooseFolder() }
        guard !document.visiblePages.isEmpty else {
            alert = AppAlert(title: "Nichts zu sichern", message: "Alle Seiten sind ausgeblendet oder gelöscht.")
            return
        }
        let url: URL
        if let source = document.sourceURL, !asNewFile {
            url = source
        } else {
            let name = FileNamePattern.fileName(pattern: preferences.fileNamePattern, title: document.title)
            url = FileNamePattern.uniqueURL(for: name, in: folder)
        }
        do {
            try PDFExporter.write(PDFExporter.document(document.exportItems, title: document.title), to: url)
            document.markSaved(as: url)
            library.reload()
            if preferences.revealAfterSave { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        } catch {
            alert = AppAlert(title: "Sichern fehlgeschlagen",
                             message: "\(error.localizedDescription)\nIst der Ablageordner noch vorhanden?",
                             offersFolderChoice: true)
        }
    }

    // MARK: Library actions

    func rename(_ item: LibraryStore.Item, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        let target = item.url.deletingLastPathComponent().appending(path: trimmed.hasSuffix(".pdf") ? trimmed : trimmed + ".pdf")
        do {
            try FileManager.default.moveItem(at: item.url, to: target)
            if document?.sourceURL == item.url { document?.sourceURL = target }
        } catch {
            alert = AppAlert(title: "Umbenennen fehlgeschlagen", message: error.localizedDescription)
        }
    }

    func moveToTrash(_ item: LibraryStore.Item) {
        do {
            try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
            if document?.sourceURL == item.url, document?.hasChanges == false { document = nil }
        } catch {
            alert = AppAlert(title: "Löschen fehlgeschlagen", message: error.localizedDescription)
        }
    }

    func openInPreview(_ item: LibraryStore.Item) {
        let preview = URL(filePath: "/System/Applications/Preview.app")
        NSWorkspace.shared.open([item.url], withApplicationAt: preview, configuration: NSWorkspace.OpenConfiguration())
    }
}
