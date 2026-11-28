import ScanboxKit
import QuickLookThumbnailing
import SwiftUI

/// Sidebar mirroring the storage folder as a tree. Click a PDF to open it, a folder to file
/// new scans there; drag PDFs and folders onto folders to sort them.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var selection: Set<URL> = []
    @State private var renaming: URL?
    @State private var newName = ""
    @State private var compressing: URL?

    var body: some View {
        List(selection: $selection) {
            if let root = model.folder {
                if search.isEmpty {
                    FolderRow(name: root.lastPathComponent, count: model.library.allFiles.count, isRoot: true)
                        .tag(root)
                        .dropDestination(for: URL.self) { urls, _ in drop(urls, into: root) }
                    OutlineGroup(model.library.nodes, children: \.children) { node in
                        row(node)
                    }
                } else {
                    Section("Treffer in Namen und Text") {
                        ForEach(matches) { match in
                            FileRow(node: match.node, folderPath: relativeFolder(of: match.node.url), excerpt: match.excerpt)
                                .tag(match.node.url)
                                .draggable(match.node.url)
                        }
                    }
                }
            }
        }
        .searchable(text: $search, placement: .sidebar, prompt: "Name oder Text suchen")
        .task(id: search.isEmpty) {
            // Reads the text layers once a search starts; results refresh as it goes.
            if !search.isEmpty { await model.library.indexText() }
        }
        .sheet(item: Binding(get: { compressing.map(CompressTarget.init) }, set: { compressing = $0?.url })) { target in
            CompressSheet(url: target.url)
        }
        .contextMenu(forSelectionType: URL.self) { urls in
            menu(for: Array(urls))
        } primaryAction: { urls in
            if urls.count == 1, let url = urls.first, !LibraryStore.isDirectory(url) { model.openInPreview([url]) }
        }
        .onChange(of: selection) { _, selection in select(selection) }
        .onChange(of: model.document?.sourceURL) { _, url in
            if let url, !selection.contains(url) { selection = [url] }
        }
        .overlay {
            if model.folder != nil, model.library.nodes.isEmpty, search.isEmpty {
                ContentUnavailableView("Noch keine Scans", systemImage: "tray", description: Text("Gesicherte PDFs erscheinen hier."))
            }
        }
        .safeAreaInset(edge: .bottom) { footer }
        .alert("Umbenennen", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Umbenennen") { if let renaming { model.rename(renaming, to: newName) } }
            Button("Abbrechen", role: .cancel) {}
        }
    }

    @ViewBuilder
    private func row(_ node: LibraryStore.Node) -> some View {
        if node.isFolder {
            FolderRow(name: node.name, count: node.documentCount)
                .tag(node.url)
                .draggable(node.url)
                .dropDestination(for: URL.self) { urls, _ in drop(urls, into: node.url) }
        } else {
            FileRow(node: node)
                .tag(node.url)
                .draggable(node.url)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                if let url = model.createFolder() { startRenaming(url) }
            } label: {
                Label("Ordner", systemImage: "folder.badge.plus")
            }
            .help("Neuer Ordner im ausgewählten Ordner")
            .disabled(model.folder == nil)
            Text("Neue Scans: \((model.selectedFolder ?? model.folder)?.lastPathComponent ?? "–")")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var matches: [LibraryStore.Match] {
        _ = model.library.indexVersion  // re-run when more text has been read
        return model.library.search(search)
    }

    private func relativeFolder(of url: URL) -> String {
        guard let root = model.folder else { return "" }
        let folder = url.deletingLastPathComponent().standardizedFileURL.path
        let base = root.standardizedFileURL.path
        return folder.hasPrefix(base) ? String(folder.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/")) : ""
    }

    private func select(_ selection: Set<URL>) {
        guard selection.count == 1, let url = selection.first else { return }
        if LibraryStore.isDirectory(url) {
            model.selectedFolder = url == model.folder ? nil : url
        } else {
            model.selectedFolder = url.deletingLastPathComponent() == model.folder ? nil : url.deletingLastPathComponent()
            model.open(url)
        }
    }

    /// Dropping one of several selected items moves the whole selection.
    private func drop(_ urls: [URL], into folder: URL) -> Bool {
        guard !urls.isEmpty else { return false }
        let moving = Set(urls).isSubset(of: selection) ? Array(selection) : urls
        model.move(moving.filter { $0 != model.folder }, into: folder)
        return true
    }

    private func startRenaming(_ url: URL) {
        newName = LibraryStore.isDirectory(url) ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        renaming = url
    }

    @ViewBuilder
    private func menu(for urls: [URL]) -> some View {
        let files = urls.filter { !LibraryStore.isDirectory($0) }
        let folders = urls.filter { LibraryStore.isDirectory($0) }
        let isRoot = urls == [model.folder]
        if urls.count <= 1, folders.count == 1 || urls.isEmpty {
            Button("Neuer Ordner") {
                if let url = model.createFolder(in: folders.first ?? model.folder) { startRenaming(url) }
            }
        }
        if urls.count == 1, !isRoot {
            Button("Umbenennen …") { startRenaming(urls[0]) }
        }
        if !urls.isEmpty {
            Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        }
        if !files.isEmpty {
            Button(files.count == 1 ? "In Vorschau öffnen" : "In Vorschau öffnen (\(files.count))") { model.openInPreview(files) }
            if files.count == 1 {
                Button("Verkleinern …") { compressing = files[0] }
            }
            if let document = model.document, !files.contains(where: { $0 == document.sourceURL }) {
                Button(files.count == 1 ? "An offenes Dokument anhängen" : "\(files.count) Dateien an offenes Dokument anhängen") {
                    model.append(files)
                }
            }
            Divider()
            Button(files.count == 1 ? "An Fintara senden" : "\(files.count) Dokumente an Fintara senden") {
                Task { await model.sendToFintara(files) }
            }
            .disabled(model.isSending)
        }
        if !urls.isEmpty, !isRoot {
            Divider()
            Button("In den Papierkorb legen", role: .destructive) { model.moveToTrash(urls) }
        }
    }
}

private struct FolderRow: View {
    let name: String
    let count: Int
    var isRoot = false

    var body: some View {
        HStack {
            Label(name, systemImage: isRoot ? "tray.full" : "folder")
                .fontWeight(isRoot ? .semibold : .regular)
                .lineLimit(1)
            Spacer()
            Text("\(count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

private struct FileRow: View {
    let node: LibraryStore.Node
    var folderPath: String?
    var excerpt: String?
    @State private var thumbnail: NSImage?

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail).resizable().scaledToFit()
                } else {
                    Rectangle().fill(.quaternary)
                }
            }
            .frame(width: 30, height: 42)
            .shadow(radius: 0.5)

            VStack(alignment: .leading, spacing: 2) {
                Text(node.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                if let excerpt {
                    Text(excerpt)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .italic()
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if let sent = node.sentToFintara {
                Image(systemName: "paperplane.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
                    .help("An Fintara übergeben am \(sent.formatted(date: .numeric, time: .shortened))")
            }
        }
        .padding(.vertical, 1)
        .task(id: node) {
            let request = QLThumbnailGenerator.Request(fileAt: node.url, size: CGSize(width: 30, height: 42),
                                                       scale: 2, representationTypes: .thumbnail)
            thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
        }
    }

    private var details: String {
        var parts = ["\(node.modified.formatted(date: .numeric, time: .shortened))", "\(node.pageCount) S.", node.size.formatted(.byteCount(style: .file))]
        if let folderPath, !folderPath.isEmpty { parts.insert(folderPath, at: 0) }
        return parts.joined(separator: " · ")
    }
}

private struct CompressTarget: Identifiable {
    let url: URL
    var id: URL { url }
}

/// "Verkleinern …": shows the size before and after, then saves as `<name>_klein.pdf` or replaces.
private struct CompressSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let url: URL
    @State private var compression = Compression.medium
    @State private var result: Data?
    @State private var originalSize: Int64 = 0
    @State private var replace = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("„\(url.lastPathComponent)“ verkleinern").font(.title3.weight(.semibold)).lineLimit(2)
            Picker("Stufe", selection: $compression) {
                Text("Mittel · 200 dpi").tag(Compression.medium)
                Text("Klein · 150 dpi, Graustufen").tag(Compression.small)
            }
            .pickerStyle(.radioGroup)
            HStack(spacing: 8) {
                Text("Vorher \(originalSize.formatted(.byteCount(style: .file)))")
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                if let result {
                    let saving = originalSize > 0 ? 100 - Int(Double(result.count) * 100 / Double(originalSize)) : 0
                    Text("Nachher \(Int64(result.count).formatted(.byteCount(style: .file)))").fontWeight(.semibold)
                    Text(saving > 0 ? "(−\(saving) %)" : "(nicht kleiner)").foregroundStyle(saving > 0 ? .green : .orange)
                } else {
                    ProgressView().controlSize(.small)
                    Text("wird berechnet …").foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
            Text(model.preferences.recognizeText
                 ? "Die Seiten werden neu gerendert. Die Textebene wird dabei neu erkannt."
                 : "Die Seiten werden neu gerendert. Eine vorhandene Textebene geht dabei verloren.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Toggle("Original ersetzen statt neue Datei „…_klein.pdf“", isOn: $replace)
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(replace ? "Ersetzen" : "Als neue Datei sichern") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(result == nil)
            }
        }
        .padding(22)
        .frame(width: 460)
        .task(id: compression) {
            result = nil
            originalSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            guard let data = try? Data(contentsOf: url) else { return }
            result = await PDFBuilder.compress(data, compression: compression, recognizeText: model.preferences.recognizeText)
        }
    }

    private func save() {
        guard let result else { return }
        let target = replace ? url : FileNamePattern.uniqueURL(for: url.deletingPathExtension().lastPathComponent + "_klein.pdf",
                                                                  in: url.deletingLastPathComponent())
        do {
            try PDFExporter.write(result, to: target)
            FintaraMark.clear(target)
            model.library.reload()
            model.show("Verkleinert: \(target.lastPathComponent)")
            dismiss()
        } catch {
            model.alert = AppAlert(title: "Verkleinern fehlgeschlagen", message: error.localizedDescription)
        }
    }
}
