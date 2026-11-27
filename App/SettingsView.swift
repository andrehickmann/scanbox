import BriefScanKit
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("Allgemein", systemImage: "gearshape") }
            ScannerSettings().tabItem { Label("Scanner", systemImage: "printer") }
            ScanSettingsTab().tabItem { Label("Scannen", systemImage: "doc.viewfinder") }
            SaveSettings().tabItem { Label("Sichern", systemImage: "square.and.arrow.down") }
        }
        .frame(width: 560)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var preferences = model.preferences
        Form {
            LabeledContent("Ablageordner") {
                HStack {
                    Text(model.folder?.path(percentEncoded: false) ?? "nicht gewählt")
                        .lineLimit(1).truncationMode(.head)
                        .foregroundStyle(.secondary)
                    Button("Wählen …") { model.chooseFolder() }
                }
            }
            Toggle("Nach dem Sichern im Finder zeigen", isOn: $preferences.revealAfterSave)
        }
        .formStyle(.grouped)
    }
}

private struct ScannerSettings: View {
    @Environment(AppModel.self) private var model
    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        @Bindable var preferences = model.preferences
        Form {
            Section {
                if model.browser.found.isEmpty {
                    Text("Kein Scanner per Bonjour gefunden.").foregroundStyle(.secondary)
                } else {
                    ForEach(model.browser.found) { scanner in
                        LabeledContent(scanner.name, value: scanner.host)
                    }
                }
            } header: {
                Text("Im Netzwerk gefunden")
            } footer: {
                Text("Ohne manuelle Adresse verwendet BriefScan den ersten gefundenen Scanner.")
            }
            Section {
                TextField("Adresse", text: $preferences.manualHost, prompt: Text("z. B. 192.168.178.194"))
                HStack {
                    Button("Verbindung testen") { Task { await test() } }
                        .disabled(testing || model.host == nil)
                    if testing { ProgressView().controlSize(.small) }
                    if let testResult { Text(testResult).foregroundStyle(.secondary) }
                }
            } header: {
                Text("Manuell")
            } footer: {
                Text("Tipp: Gib dem Drucker in der FRITZ!Box immer dieselbe IP-Adresse.")
            }
        }
        .formStyle(.grouped)
    }

    private func test() async {
        guard let host = model.host else { return }
        testing = true
        defer { testing = false }
        do {
            let client = try ESCLClient(host: host, timeout: 10, retries: 1)
            let caps = try await client.capabilities()
            let status = try await client.status()
            testResult = "✓ \(caps.makeAndModel), \(status.state), Einzug \(caps.adfDuplex ? "beidseitig" : "nur einseitig")"
        } catch {
            testResult = "✗ \(error.localizedDescription)"
        }
        await model.refreshStatus()
    }
}

private struct ScanSettingsTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var preferences = model.preferences
        Form {
            Picker("Farbmodus", selection: $preferences.colorMode) {
                Text("Schwarzweiß").tag(ColorMode.blackAndWhite)
                Text("Graustufen").tag(ColorMode.grayscale)
                Text("Farbe").tag(ColorMode.color)
            }
            Picker("Auflösung", selection: $preferences.resolution) {
                ForEach([100, 200, 300, 600], id: \.self) { Text("\($0) dpi").tag($0) }
            }
            Picker("Standardmodus", selection: $preferences.duplexByDefault) {
                Text("Duplex (beidseitig)").tag(true)
                Text("Simplex (einseitig)").tag(false)
            }
            Picker("Rückseiten drehen", selection: $preferences.backRotation) {
                Text("0°").tag(0)
                Text("180°").tag(180)
            }
            .help("0°, wenn der Stapel wie eine Buchseite gewendet wird")
            Section {
                Toggle("Leere Rückseiten erkennen", isOn: $preferences.detectBlankPages)
                LabeledContent("Empfindlichkeit") {
                    HStack {
                        Text("streng").font(.caption).foregroundStyle(.secondary)
                        Slider(value: $preferences.blankThreshold, in: 0.0005...0.01)
                        Text("großzügig").font(.caption).foregroundStyle(.secondary)
                        Text(String(format: "%.2f %%", preferences.blankThreshold * 100)).monospacedDigit().frame(width: 56)
                    }
                }
                .disabled(!preferences.detectBlankPages)
            } footer: {
                Text("Großzügiger stellen, wenn die Vorderseite durch dünnes Papier scheint. Leere Seiten werden nur markiert, nicht gelöscht.")
            }
            Toggle("Schief eingezogene Seiten automatisch begradigen", isOn: $preferences.deskew)
        }
        .formStyle(.grouped)
    }
}

private struct SaveSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var preferences = model.preferences
        Form {
            Section {
                TextField("Dateiname", text: $preferences.fileNamePattern)
                LabeledContent("Beispiel", value: FileNamePattern.fileName(pattern: preferences.fileNamePattern, title: "Finanzamt"))
            } footer: {
                Text("Platzhalter: {datum}, {uhrzeit}, {titel}")
            }
        }
        .formStyle(.grouped)
    }
}
