import ScanboxKit
import SwiftUI

struct EditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @Bindable var document: PageModel

    @State private var selection: Set<Page.ID> = []
    @State private var anchor: Page.ID?
    @AppStorage("thumbnailWidth") private var thumbnailWidth: Double = 130
    @State private var zoomed: ViewerStart?
    @State private var confirmClose = false
    @State private var working = false
    @State private var hovered: Page.ID?

    private var selectedPages: [Page] { document.pages.filter { selection.contains($0.id) } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            tools
            Divider()
            grid
            Divider()
            footer
        }
        .onAppear { document.undoManager = undoManager }
        .onChange(of: undoManager) { _, manager in document.undoManager = manager }
        .onChange(of: document.pages.map(\.id)) { _, ids in selection.formIntersection(ids) }
        .sheet(item: $zoomed) { start in
            PageViewer(pages: document.pages, startingAt: start.id)
        }
        .confirmationDialog("Änderungen verwerfen?", isPresented: $confirmClose) {
            Button("Verwerfen", role: .destructive) { model.closeDocument() }
        } message: {
            Text("Das Dokument hat ungesicherte Änderungen.")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if letterCount > 1 {
                Label("\(letterCount) Briefe – jeder wird als eigene PDF gesichert", systemImage: "scissors")
                    .foregroundStyle(.secondary)
            } else {
                titleRow
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var letterCount: Int { document.letters.count }

    @ViewBuilder private var titleRow: some View {
            Text("Titel").foregroundStyle(.secondary)
            TextField("z. B. Finanzamt", text: $document.title)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 280)
            if document.title.isEmpty, let suggestion = document.suggestedTitle {
                Button {
                    document.title = suggestion
                } label: {
                    Label("Vorschlag: \(suggestion)", systemImage: "text.badge.plus")
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .help("Aus dem erkannten Text der ersten Seite übernehmen")
            } else {
                Text("→ " + targetName)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
    }

    private var targetName: String {
        if let source = document.sourceURL { return source.lastPathComponent }
        return FileNamePattern.fileName(pattern: model.preferences.fileNamePattern, title: document.title)
    }

    private var tools: some View {
        HStack(spacing: 6) {
            selectionTools
                .disabled(selection.isEmpty || working)
            Divider().frame(height: 18)
            Button { Task { await detectLetters() } } label: {
                Label("Briefe erkennen", systemImage: "scissors")
            }
            .disabled(working)
            .help("Mehrere zusammen gescannte Briefe anhand von Anschriftfeld und Seitenzahl trennen")
            if working { ProgressView().controlSize(.small) }

            Spacer()
            Image(systemName: "photo").imageScale(.small).foregroundStyle(.secondary)
            Slider(value: $thumbnailWidth, in: 80...520).frame(width: 110)
            Image(systemName: "photo").imageScale(.large).foregroundStyle(.secondary)
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(.borderless)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(.bar)
    }

    @ViewBuilder private var selectionTools: some View {
            Group {
                Button { document.rotate(selection, by: -90) } label: { Label("Links", systemImage: "rotate.left") }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .help("90° nach links drehen (⌘⇧R)")
                Button { document.rotate(selection, by: 90) } label: { Label("Rechts", systemImage: "rotate.right") }
                    .keyboardShortcut("r", modifiers: .command)
                    .help("90° nach rechts drehen (⌘R)")
                Button { document.rotate(selection, by: 180) } label: { Text("180°") }
                    .help("Um 180° drehen")
            }
            Divider().frame(height: 18)
            Group {
                let allHidden = !selectedPages.isEmpty && selectedPages.allSatisfy(\.isHidden)
                Button { document.setHidden(selection, !allHidden) } label: {
                    Label(allHidden ? "Einblenden" : "Ausblenden", systemImage: allHidden ? "eye" : "eye.slash")
                }
                .help("Ausgeblendete Seiten bleiben sichtbar, werden aber nicht gesichert")
                Button(role: .destructive) { document.delete(selection) } label: { Label("Löschen", systemImage: "trash") }
                    .keyboardShortcut(.delete, modifiers: .command)
                    .help("Seiten entfernen (⌘⌫)")
            }
            Divider().frame(height: 18)
            Button { Task { await straighten() } } label: {
                Label(allStraightened ? "Begradigung aufheben" : "Begradigen", systemImage: "level")
            }
            .disabled(working)
            .help("Leicht schief eingezogene Seiten gerade stellen")
            Button { Task { await turnUpright() } } label: {
                Label("Aufrichten", systemImage: "arrow.up.doc")
            }
            .help("Seiten anhand des Textes ins Hochformat drehen")
    }

    private var allStraightened: Bool {
        !selectedPages.isEmpty && selectedPages.allSatisfy(\.isStraightened)
    }

    private var grid: some View {
        let letters = document.letters
        let numbers = Dictionary(uniqueKeysWithValues: document.pages.enumerated().map { ($1.id, $0 + 1) })
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(letters.enumerated()), id: \.element.id) { index, letter in
                    if index > 0 { boundary(before: letter.id) }
                    if letters.count > 1 {
                        letterHeader(letter, number: index + 1)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: thumbnailWidth, maximum: thumbnailWidth), spacing: 20)],
                              alignment: .leading, spacing: 20) {
                        ForEach(letter.pages) { page in
                            cell(page, number: numbers[page.id] ?? 0, startsLetter: page.id == letter.id)
                        }
                    }
                    .padding(.vertical, 12)
                }
            }
            .padding(20)
        }
        .dropDestination(for: URL.self) { items, _ in drop(items, before: nil) }
        .background {
            Color(nsColor: .controlBackgroundColor)
                .onTapGesture { selection = [] }
        }
    }

    private static let letterColors: [Color] = [.blue, .orange, .teal, .purple, .pink, .brown]

    private func letterHeader(_ letter: PageModel.Letter, number: Int) -> some View {
        HStack(spacing: 10) {
            Text("Brief \(number)")
                .font(.callout.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Self.letterColors[(number - 1) % Self.letterColors.count], in: RoundedRectangle(cornerRadius: 5))
            TextField("Titel", text: letterTitle(letter, number: number), prompt: Text("z. B. Stadtwerke"))
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 320)
            let visible = letter.visiblePages.count
            Text(visible == letter.pages.count ? "\(visible) Seiten" : "\(visible) von \(letter.pages.count) Seiten werden gesichert")
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    /// The first letter's title is the document title, so a single letter behaves as before.
    private func letterTitle(_ letter: PageModel.Letter, number: Int) -> Binding<String> {
        number == 1 ? $document.title : Binding(get: { letter.title }, set: { document.setLetterTitle($0, of: letter.id) })
    }

    private func boundary(before id: Page.ID) -> some View {
        HStack(spacing: 10) {
            Rectangle().fill(.secondary.opacity(0.5)).frame(height: 1)
            Image(systemName: "scissors").foregroundStyle(.secondary)
            Button("Trennung aufheben") { document.setStartsLetter(id, false) }
                .controlSize(.small)
                .help("Diesen Brief mit dem davor zusammenführen")
            Rectangle().fill(.secondary.opacity(0.5)).frame(height: 1)
        }
        .padding(.vertical, 10)
    }

    private func cell(_ page: Page, number: Int, startsLetter: Bool) -> some View {
        VStack(spacing: 6) {
            PageThumbnail(page: page, width: thumbnailWidth, isSelected: selection.contains(page.id))
            Text("\(number)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .contentShape(Rectangle())
        // Simultaneous, so a single click selects at once instead of waiting
        // to see whether a double click follows.
        .onTapGesture(count: 2) { zoomed = ViewerStart(id: page.id) }
        .simultaneousGesture(TapGesture().onEnded { click(page.id) })
        .onHover { inside in
            if inside { hovered = page.id } else if hovered == page.id { hovered = nil }
        }
        // Scissors in the gap before the page: a new letter starts here.
        .overlay(alignment: .leading) {
            if hovered == page.id, !startsLetter {
                Button { document.setStartsLetter(page.id, true) } label: {
                    Image(systemName: "scissors")
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(Color.accentColor, in: Circle())
                }
                .buttonStyle(.plain)
                .help("Hier trennen: Ab dieser Seite beginnt ein neuer Brief")
                .padding(.leading, 4)
                .offset(y: -10)
            }
        }
        .draggable(Self.dragURL(for: page.id)) {
            PageThumbnail(page: page, width: 80)
        }
        .dropDestination(for: URL.self) { items, _ in
            drop(items, before: page.id)
        }
        .contextMenu {
            Button("Großansicht") { zoomed = ViewerStart(id: page.id) }
            Button(page.isHidden ? "Einblenden" : "Ausblenden") { document.setHidden([page.id], !page.isHidden) }
            if number > 1 {
                Button(startsLetter ? "Trennung aufheben" : "Neuer Brief ab hier") { document.setStartsLetter(page.id, !startsLetter) }
            }
            Divider()
            Button("Löschen", role: .destructive) { document.delete([page.id]) }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            let visible = document.visiblePages.count
            Text("\(document.pages.count) Seiten" + (visible == document.pages.count ? "" : ", \(visible) werden gesichert"))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if let progress = model.saveProgress {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                    .frame(width: 90)
                Text("Sichere … \(progress.done)/\(progress.total)").foregroundStyle(.secondary).monospacedDigit()
            } else if document.hasChanges {
                Text("· ungesichert").foregroundStyle(.orange)
            }
            Spacer()
            Menu {
                Button("Einzug, beidseitig") { model.startScan(.duplex, appending: true) }
                Button("Einzug, einseitig") { model.startScan(.simplex, appending: true) }
                Button("Vom Glas") { model.startScan(.platen, appending: true) }
            } label: {
                Label("Seiten hinzuscannen", systemImage: "plus.rectangle.on.rectangle")
            }
            .fixedSize()
            .help("Weitere Seiten scannen und hinten anhängen. PDFs aus der Liste lassen sich auch direkt hierher ziehen.")
            if document.sourceURL == nil {
                targetPicker
            } else if let folder = document.sourceURL?.deletingLastPathComponent() {
                Label(folder.lastPathComponent, systemImage: "folder")
                    .foregroundStyle(.secondary)
                    .help("Zum Verschieben das Dokument links auf einen Ordner ziehen")
            }
            Button("Schließen") {
                if document.hasChanges { confirmClose = true } else { model.closeDocument() }
            }
            if document.sourceURL != nil {
                Button("Als neue Datei sichern") { Task { await model.save(asNewFile: true) } }
            }
            if model.preferences.fintaraConfigured {
                Button {
                    Task { await model.sendDocumentToFintara() }
                } label: {
                    Label("An Fintara senden", systemImage: "paperplane")
                }
                .disabled(model.isSending)
                .help(document.sourceURL.flatMap(FintaraMark.date).map { "Zuletzt übergeben am \($0.formatted(date: .numeric, time: .shortened))" }
                      ?? "Sichert das Dokument, falls nötig, und legt es in den Posteingang von Fintara")
            }
            Button(letterCount > 1 ? "\(letterCount) Briefe sichern" : "Sichern") { Task { await model.save() } }
                .buttonStyle(.borderedProminent)
                .disabled((!document.hasChanges && document.sourceURL != nil) || model.saveProgress != nil)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    /// Folder a new document is saved into; defaults to the folder selected in the library.
    private var targetPicker: some View {
        @Bindable var model = model
        return Picker("Ablegen in", selection: $model.documentFolder) {
            ForEach(model.library.allFolders, id: \.url) { folder in
                Text(String(repeating: "   ", count: folder.depth) + folder.url.lastPathComponent)
                    .tag(Optional(folder.url))
            }
        }
        .fixedSize()
    }

    private func click(_ id: Page.ID) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
            anchor = id
        } else if flags.contains(.shift), let anchor,
                  let from = document.pages.firstIndex(where: { $0.id == anchor }),
                  let to = document.pages.firstIndex(where: { $0.id == id }) {
            selection = Set(document.pages[min(from, to)...max(from, to)].map(\.id))
        } else {
            selection = [id]
            anchor = id
        }
    }

    /// Pages are dragged as `scanbox-page:<id>`, so one drop target takes both page moves
    /// and PDF files from the library (which get inserted).
    static func dragURL(for id: Page.ID) -> URL { URL(string: "scanbox-page:\(id.uuidString)")! }

    private func drop(_ items: [URL], before target: Page.ID?) -> Bool {
        let dragged = Set(items.filter { $0.scheme == "scanbox-page" }.compactMap { UUID(uuidString: $0.absoluteString.replacingOccurrences(of: "scanbox-page:", with: "")) })
        if !dragged.isEmpty {
            // Dragging a selected page moves the whole selection.
            document.move(dragged.isSubset(of: selection) ? selection : dragged, before: target)
            return true
        }
        let files = items.filter(\.isFileURL)
        let pages = model.pages(of: files)
        guard !pages.isEmpty else { return false }
        document.insert(pages, before: target)
        model.show("\(pages.count) Seiten aus \(files.count == 1 ? files[0].lastPathComponent : "\(files.count) Dateien") eingefügt")
        return true
    }

    private func straighten() async {
        if allStraightened {
            document.setStraightened(selection, false)
            return
        }
        document.setStraightened(selection, true)
        // Pages from existing PDFs have not been analysed yet.
        let pending = selectedPages.filter { !$0.canToggleStraightening }
        guard !pending.isEmpty else { return }
        working = true
        defer { working = false }
        let data = pending.compactMap { $0.original.document.dataRepresentation() }
        // Orientation matters: sideways text must be measured sideways.
        let results = await PageProcessor.analyse(data, options: ProcessingOptions(deskew: true, autoRotate: false, recognizeText: false))
        undoManager?.beginUndoGrouping()
        for (page, result) in zip(pending, results) where result.straightened != nil {
            if var straightened = Page(result) {
                straightened.rotation = page.rotation
                document.replace(page.id, with: straightened)
            }
        }
        undoManager?.endUndoGrouping()
    }

    /// Turns the selected pages upright based on their text.
    private func turnUpright() async {
        let pages = selectedPages
        guard !pages.isEmpty else { return }
        working = true
        defer { working = false }
        let data = pages.compactMap { $0.content.document.dataRepresentation() }
        let results = await PageProcessor.analyse(data, options: ProcessingOptions(deskew: false, autoRotate: true, recognizeText: false))
        var rotations: [Page.ID: Int] = [:]
        for (page, result) in zip(pages, results) {
            if let rotation = result.uprightRotation, rotation != page.rotation { rotations[page.id] = rotation }
        }
        document.setRotations(rotations)
        let unclear = zip(pages, results).filter { $0.1.uprightRotation == nil }.count
        model.show(rotations.isEmpty && unclear == 0 ? "Alle Seiten stehen schon richtig"
                   : "\(rotations.count) Seiten gedreht" + (unclear > 0 ? ", \(unclear) ohne eindeutigen Text" : ""))
    }

    /// Pages opened from a file have no recognised text yet; read it first, then detect.
    private func detectLetters() async {
        let pending = document.pages.filter { $0.text == nil && !$0.isHidden }
        if !pending.isEmpty {
            working = true
            defer { working = false }
            let data = pending.compactMap { $0.content.document.dataRepresentation() }
            let results = await PageProcessor.analyse(data, options: ProcessingOptions(deskew: false, autoRotate: false, recognizeText: true))
            var texts: [Page.ID: [OCRLine]] = [:]
            for (page, result) in zip(pending, results) { texts[page.id] = result.text }
            document.setText(texts)
        }
        let count = document.detectLetters()
        model.show(count > 1 ? "\(count) Briefe erkannt – Grenzen bitte prüfen" : "Kein weiterer Brief erkannt")
    }
}
