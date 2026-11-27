import BriefScanKit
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
    @State private var straightening = false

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
            Text("Titel").foregroundStyle(.secondary)
            TextField("z. B. Finanzamt", text: $document.title)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 280)
            Text("→ " + targetName)
                .font(.callout.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var targetName: String {
        if let source = document.sourceURL { return source.lastPathComponent }
        return FileNamePattern.fileName(pattern: model.preferences.fileNamePattern, title: document.title)
    }

    private var tools: some View {
        HStack(spacing: 6) {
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
            .disabled(straightening)
            .help("Leicht schief eingezogene Seiten gerade stellen")
            if straightening { ProgressView().controlSize(.small) }

            Spacer()
            Image(systemName: "photo").imageScale(.small).foregroundStyle(.secondary)
            Slider(value: $thumbnailWidth, in: 80...520).frame(width: 110)
            Image(systemName: "photo").imageScale(.large).foregroundStyle(.secondary)
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(.borderless)
        .disabled(selection.isEmpty && !straightening)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(.bar)
    }

    private var allStraightened: Bool {
        !selectedPages.isEmpty && selectedPages.allSatisfy(\.isStraightened)
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: thumbnailWidth, maximum: thumbnailWidth), spacing: 20)], spacing: 20) {
                ForEach(Array(document.pages.enumerated()), id: \.element.id) { index, page in
                    VStack(spacing: 6) {
                        PageThumbnail(page: page, width: thumbnailWidth, isSelected: selection.contains(page.id))
                        Text("\(index + 1)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .contentShape(Rectangle())
                    // Simultaneous, so a single click selects at once instead of waiting
                    // to see whether a double click follows.
                    .onTapGesture(count: 2) { zoomed = ViewerStart(id: page.id) }
                    .simultaneousGesture(TapGesture().onEnded { click(page.id) })
                    .draggable(page.id.uuidString) {
                        PageThumbnail(page: page, width: 80)
                    }
                    .dropDestination(for: String.self) { items, _ in
                        drop(items, before: page.id)
                    }
                    .contextMenu {
                        Button("Großansicht") { zoomed = ViewerStart(id: page.id) }
                        Button(page.isHidden ? "Einblenden" : "Ausblenden") { document.setHidden([page.id], !page.isHidden) }
                        Button("Löschen", role: .destructive) { document.delete([page.id]) }
                    }
                }
            }
            .padding(20)
        }
        .dropDestination(for: String.self) { items, _ in drop(items, before: nil) }
        .background {
            Color(nsColor: .controlBackgroundColor)
                .onTapGesture { selection = [] }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            let visible = document.visiblePages.count
            Text("\(document.pages.count) Seiten" + (visible == document.pages.count ? "" : ", \(visible) werden gesichert"))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if document.hasChanges { Text("· ungesichert").foregroundStyle(.orange) }
            Spacer()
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
                Button("Als neue Datei sichern") { model.save(asNewFile: true) }
            }
            if model.preferences.fintara != nil {
                Button {
                    Task { await model.sendDocumentToFintara() }
                } label: {
                    Label("An Fintara senden", systemImage: "paperplane")
                }
                .disabled(model.isSending)
                .help(document.sourceURL.flatMap(FintaraMark.date).map { "Zuletzt übergeben am \($0.formatted(date: .numeric, time: .shortened))" }
                      ?? "Sichert das Dokument, falls nötig, und legt es in den Posteingang von Fintara")
            }
            Button("Sichern") { model.save() }
                .buttonStyle(.borderedProminent)
                .disabled(!document.hasChanges && document.sourceURL != nil)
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

    /// Dragging a selected page moves the whole selection.
    private func drop(_ items: [String], before target: Page.ID?) -> Bool {
        let dragged = Set(items.compactMap(UUID.init(uuidString:)))
        guard !dragged.isEmpty else { return false }
        let moving = dragged.isSubset(of: selection) ? selection : dragged
        document.move(moving, before: target)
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
        straightening = true
        defer { straightening = false }
        let data = pending.compactMap { $0.original.document.dataRepresentation() }
        let results = await PageProcessor.straighten(data)
        undoManager?.beginUndoGrouping()
        for (page, result) in zip(pending, results) where result.straightened != nil {
            if let straightened = Page(result) { document.replace(page.id, with: straightened) }
        }
        undoManager?.endUndoGrouping()
    }
}
