import ScanboxKit
import SwiftUI

@main
struct ScanboxApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Scanbox", id: "main") {
            MainView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Neuer Scan") { model.startScan(model.preferences.duplexByDefault ? .duplex : .simplex) }
                    .keyboardShortcut("n")
                Button("Neuer Duplex-Scan") { model.startScan(.duplex) }
                Button("Neuer Simplex-Scan") { model.startScan(.simplex) }
                Button("Vom Glas scannen") { model.startScan(.platen) }
            }
            CommandGroup(replacing: .saveItem) {
                Button("Sichern") { Task { await model.save() } }
                    .keyboardShortcut("s")
                    .disabled(model.document == nil)
                Button("Als neue Datei sichern") { Task { await model.save(asNewFile: true) } }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(model.document == nil)
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var offerRestore = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            LibraryView()
                .navigationSplitViewColumnWidth(min: 240, ideal: 290, max: 400)
        } detail: {
            if model.folder == nil {
                FolderOnboardingView()
            } else if let session = model.session {
                ScanView(session: session)
            } else if let document = model.document {
                EditorView(document: document)
            } else {
                ContentUnavailableView("Kein Dokument geöffnet",
                                       systemImage: "doc.viewfinder",
                                       description: Text("Wähle links ein PDF oder starte mit ⌘N einen neuen Scan."))
            }
        }
        .overlay(alignment: .bottom) {
            if let notice = model.notice {
                Label(notice, systemImage: "checkmark.circle.fill")
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(radius: 6, y: 2)
                    .padding(.bottom, 64)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.notice)
        .toolbar {
            ToolbarItem(placement: .status) { ScannerStatusView() }
            ToolbarItem(placement: .primaryAction) { NewScanButton() }
        }
        .alert(item: $model.alert) { alert in
            if alert.offersFolderChoice {
                Alert(title: Text(alert.title), message: Text(alert.message),
                      primaryButton: .default(Text("Ordner neu wählen")) { model.chooseFolder() },
                      secondaryButton: .cancel(Text("Abbrechen")))
            } else {
                Alert(title: Text(alert.title), message: Text(alert.message))
            }
        }
        .task { offerRestore = !model.pendingSessions.isEmpty }
        .confirmationDialog("Nicht gesicherten Scan wiederherstellen?", isPresented: $offerRestore) {
            Button("Wiederherstellen") { Task { await model.restorePendingSessions() } }
            Button("Verwerfen", role: .destructive) { model.discardPendingSessions() }
            Button("Später", role: .cancel) {}
        } message: {
            let pages = model.pendingSessions.reduce(0) { $0 + $1.pageCount }
            let date = model.pendingSessions.last?.info.created.formatted(date: .abbreviated, time: .shortened) ?? ""
            Text("Ein Scan vom \(date) mit \(pages) Seiten wurde nicht gesichert, vermutlich weil Scanbox beendet wurde. Die Seiten liegen noch vor.")
        }
        .onChange(of: model.library.error != nil) { _, failed in
            if failed {
                model.alert = AppAlert(title: "Ablageordner nicht erreichbar",
                                       message: "Der Ordner wurde gelöscht, verschoben oder ist nicht mehr freigegeben.",
                                       offersFolderChoice: true)
            }
        }
    }
}

struct NewScanButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            Button("Duplex (beidseitig)") { model.startScan(.duplex) }
            Button("Simplex (einseitig)") { model.startScan(.simplex) }
            Button("Vom Glas") { model.startScan(.platen) }
        } label: {
            Label("Neuer Scan", systemImage: "doc.viewfinder")
        } primaryAction: {
            model.startScan(model.preferences.duplexByDefault ? .duplex : .simplex)
        }
        .help("Neuer Scan (⌘N)")
        .disabled(model.session != nil)
    }
}

struct ScannerStatusView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(model.scannerName ?? "Scanner")
                .fontWeight(.medium)
            Text("·").foregroundStyle(.secondary)
            Text(model.scannerState.label)
            if model.scannerState == .ready || model.scannerState == .busy {
                Text("·").foregroundStyle(.secondary)
                Text(model.adfLoaded ? "Einzug belegt" : "Einzug leer")
            }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .help("Status wird alle 5 Sekunden abgefragt")
    }

    private var color: Color {
        switch model.scannerState {
        case .ready: .green
        case .waking, .busy, .searching: .orange
        case .stopped, .offline: .red
        }
    }
}

struct FolderOnboardingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label("Ablageordner wählen", systemImage: "folder.badge.plus")
        } description: {
            Text("Scanbox legt alle PDFs in einem Ordner deiner Wahl ab, zum Beispiel Dokumente/Scans. Den Ordner kannst du später in den Einstellungen ändern.")
        } actions: {
            Button("Ordner wählen …") { model.chooseFolder() }
                .buttonStyle(.borderedProminent)
        }
    }
}
