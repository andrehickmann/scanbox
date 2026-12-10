import ScanboxKit
import SwiftUI

struct PhoneSettingsView: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var choosingFolder = false

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section {
                    ForEach(model.browser.found) { scanner in
                        LabeledContent(scanner.name, value: scanner.host)
                    }
                    TextField("Adresse", text: $model.manualHost, prompt: Text("z. B. 192.168.1.20"))
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: {
                    Text("Drucker")
                } footer: {
                    Text("Ohne Adresse nimmt Scanbox den ersten Drucker, den es im WLAN findet.")
                }
                Section {
                    LabeledContent("Ablage", value: model.folderName)
                    Button("Ordner wählen …") { choosingFolder = true }
                    if model.chosenFolder != nil {
                        Button("Auf meinem iPhone ablegen") { model.useFolder(nil) }
                    }
                    TextField("Dateiname", text: $model.fileNamePattern)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .font(.body.monospaced())
                } header: {
                    Text("Sichern")
                } footer: {
                    Text("Ohne gewählten Ordner liegen die PDFs in der Dateien-App unter „Auf meinem iPhone › Scanbox“. Ein Ordner in iCloud Drive geht auch. Platzhalter: {briefdatum}, {datum}, {uhrzeit}, {titel}")
                }
                Section {
                    Toggle(isOn: $model.suggestTitles) {
                        VStack(alignment: .leading) {
                            Text("Titel mit Apple Intelligence vorschlagen")
                            Text(statusText).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(LetterNamer.status == .unsupported)
                } footer: {
                    Text("Liest Absender, Thema und Datum auf dem iPhone, nichts verlässt das Gerät.")
                }
                Section {
                    TextField("Adresse", text: $model.fintaraServer, prompt: Text("https://fintara.example.org"))
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Geräte-Schlüssel", text: $model.fintaraToken)
                    Toggle("Nach dem Sichern automatisch senden", isOn: $model.fintaraAutoSend)
                        .disabled(model.fintara == nil)
                } header: {
                    Text("Fintara")
                }
            }
            .navigationTitle("Einstellungen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Fertig") { dismiss() } }
            .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { model.useFolder(url) }
            }
        }
    }

    private var statusText: String {
        switch LetterNamer.status {
        case .ready: "bereit"
        case .preparing: "Modell wird geladen …"
        case .appleIntelligenceOff: "Apple Intelligence ist aus"
        case .unsupported: "auf diesem iPhone nicht verfügbar"
        }
    }
}
