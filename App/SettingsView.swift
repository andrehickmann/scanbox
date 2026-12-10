import ScanboxKit
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("Allgemein", systemImage: "gearshape") }
            ScannerSettings().tabItem { Label("Scanner", systemImage: "printer") }
            ScanSettingsTab().tabItem { Label("Scannen", systemImage: "doc.viewfinder") }
            SaveSettings().tabItem { Label("Sichern", systemImage: "square.and.arrow.down") }
            FintaraSettings().tabItem { Label("Fintara", systemImage: "paperplane") }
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
                Text("Ohne manuelle Adresse verwendet Scanbox den ersten gefundenen Scanner.")
            }
            Section {
                TextField("Adresse", text: $preferences.manualHost, prompt: Text("z. B. 192.168.1.20 oder drucker.local"))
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
            Section {
                Toggle("Schief eingezogene Seiten automatisch begradigen", isOn: $preferences.deskew)
                Toggle("Seiten automatisch aufrichten (Hochformat)", isOn: $preferences.autoRotate)
                Toggle("Text erkennen und durchsuchbar machen", isOn: $preferences.recognizeText)
            } footer: {
                Text("Aufrichten dreht nur, wenn der Text eindeutig anders herum steht. Die Texterkennung legt eine unsichtbare Textebene ins PDF; Spotlight, Vorschau und die Suche in Scanbox finden den Inhalt dann.")
            }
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
                Text("Platzhalter: {briefdatum} (Datum im Brief, sonst Scandatum), {datum}, {uhrzeit}, {titel}")
            }
            Section {
                Toggle(isOn: $preferences.suggestTitles) {
                    HStack {
                        Text("Titel mit Apple Intelligence vorschlagen")
                        Text(Self.statusText).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(LetterNamer.status == .unsupported)
            } footer: {
                Text("Liest Absender, Thema und Datum jedes Briefs auf diesem Mac, nichts verlässt das Gerät. Ein Vorschlag wird erst per Klick übernommen; das Briefdatum nutzt {briefdatum}.")
            }
            Section {
                Picker("Komprimierung", selection: $preferences.compression) {
                    Text("Original").tag(Compression.original)
                    Text("Mittel · 200 dpi, JPEG 70 %").tag(Compression.medium)
                    Text("Klein · 150 dpi, Graustufen, JPEG 50 %").tag(Compression.small)
                }
            } footer: {
                Text("Gilt beim Sichern. Am meisten spart schon das Scannen in Graustufen mit 200–300 dpi. Vorhandene PDFs verkleinerst du per Rechtsklick → „Verkleinern …“.")
            }
        }
        .formStyle(.grouped)
    }
}

extension SaveSettings {
    static var statusText: String {
        switch LetterNamer.status {
        case .ready: "● bereit"
        case .preparing: "Modell wird geladen …"
        case .appleIntelligenceOff: "Apple Intelligence ist aus"
        case .unsupported: "auf diesem Mac nicht verfügbar"
        }
    }
}

private struct FintaraSettings: View {
    @Environment(AppModel.self) private var model
    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        @Bindable var preferences = model.preferences
        Form {
            Section {
                TextField("Adresse", text: $preferences.fintaraServer, prompt: Text("https://fintara.example.org"))
                SecureField("Geräte-Schlüssel", text: $preferences.fintaraToken)
                HStack {
                    Button("Verbindung testen") { Task { await test() } }
                        .disabled(testing || preferences.fintara == nil)
                    if testing { ProgressView().controlSize(.small) }
                    if let testResult { Text(testResult).foregroundStyle(.secondary) }
                }
            } footer: {
                Text("Den Geräte-Schlüssel legst du in Fintara unter Profil → Geräte an, zum Beispiel „Scanbox“. Er darf nur Dokumente einliefern und liegt hier im Schlüsselbund. Der Test schickt einen leeren Upload, Fintara legt dabei nichts an.")
            }
            Toggle("Nach dem Sichern automatisch an Fintara senden", isOn: $preferences.fintaraAutoSend)
                .disabled(preferences.fintara == nil)
        }
        .formStyle(.grouped)
    }

    private func test() async {
        guard let client = model.preferences.fintara else { return }
        testing = true
        defer { testing = false }
        do {
            switch try await client.checkConnection() {
            case .valid: testResult = "✓ Schlüssel gültig"
            case .invalidToken: testResult = "✗ Fintara lehnt den Schlüssel ab"
            case .unexpected(let code): testResult = "✗ Unerwartete Antwort \(code) – stimmt die Adresse?"
            }
        } catch {
            testResult = "✗ \(error.localizedDescription)"
        }
    }
}
