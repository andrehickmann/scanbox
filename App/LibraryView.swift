import BriefScanKit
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
                    Section("Treffer in allen Ordnern") {
                        ForEach(matches) { node in
                            FileRow(node: node, folderPath: relativeFolder(of: node.url))
                                .tag(node.url)
                                .draggable(node.url)
                        }
                    }
                }
            }
        }
        .searchable(text: $search, placement: .sidebar, prompt: "In allen Ordnern suchen")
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

    private var matches: [LibraryStore.Node] {
        model.library.allFiles.filter { $0.name.localizedCaseInsensitiveContains(search) }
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
