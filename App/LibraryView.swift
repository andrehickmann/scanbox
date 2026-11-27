import BriefScanKit
import QuickLookThumbnailing
import SwiftUI

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var renaming: LibraryStore.Item?
    @State private var newName = ""

    private var items: [LibraryStore.Item] {
        search.isEmpty ? model.library.items : model.library.items.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        let selection = Binding<URL?>(
            get: { model.document?.sourceURL },
            set: { url in if let url { model.open(url) } }
        )
        List(selection: selection) {
            Section(header: Text(header)) {
                ForEach(items) { item in
                    LibraryRow(item: item)
                        .tag(item.url)
                        .contextMenu { menu(for: item) }
                }
            }
        }
        .searchable(text: $search, placement: .sidebar, prompt: "Dateiname durchsuchen")
        .overlay {
            if model.folder != nil && model.library.items.isEmpty {
                ContentUnavailableView("Noch keine Scans", systemImage: "tray", description: Text("Gesicherte PDFs erscheinen hier."))
            }
        }
        .alert("Umbenennen", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Umbenennen") { if let renaming { model.rename(renaming, to: newName) } }
            Button("Abbrechen", role: .cancel) {}
        }
    }

    private var header: String {
        guard let folder = model.folder else { return "Kein Ablageordner" }
        return "\(folder.lastPathComponent) · \(model.library.items.count) Dokumente"
    }

    @ViewBuilder
    private func menu(for item: LibraryStore.Item) -> some View {
        Button("Umbenennen …") {
            newName = (item.name as NSString).deletingPathExtension
            renaming = item
        }
        Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        Button("In Vorschau öffnen") { model.openInPreview(item) }
        Divider()
        Button("In den Papierkorb legen", role: .destructive) { model.moveToTrash(item) }
    }
}

struct LibraryRow: View {
    let item: LibraryStore.Item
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
            .frame(width: 34, height: 46)
            .shadow(radius: 0.5)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(item.modified.formatted(date: .numeric, time: .shortened)) · \(item.pageCount) S. · \(item.size.formatted(.byteCount(style: .file)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 2)
        .task(id: item) {
            let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: 34, height: 46),
                                                       scale: 2, representationTypes: .thumbnail)
            thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
        }
    }
}
