import ScanboxKit
import SwiftUI

/// Check the scanned letters before saving: titles, boundaries, page order.
struct ReviewView: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @Bindable var document: PageModel
    @State private var confirmDiscard = false
    @State private var zoomed: Page?

    var body: some View {
        let letters = document.letters
        NavigationStack {
            // Not a List: a list row gets a single context menu, so every page in a letter's strip
            // opened the menu of its first page.
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(Array(letters.enumerated()), id: \.element.id) { index, letter in
                        letterCard(letter, number: index + 1, of: letters)
                            .padding(14)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                        if index + 1 < letters.count {
                            Button {
                                document.setStartsLetter(letters[index + 1].id, false)
                            } label: {
                                Label("Trennung aufheben", systemImage: "scissors").font(.footnote)
                            }
                        }
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(letters.count == 1 ? "1 Brief" : "\(letters.count) Briefe")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Verwerfen", role: .destructive) { confirmDiscard = true }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { undoManager?.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                        .disabled(undoManager?.canUndo != true)
                }
            }
            .safeAreaInset(edge: .bottom) { saveBar(letters.count) }
            .confirmationDialog("Scan verwerfen?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Verwerfen", role: .destructive) { model.discardDocument() }
            }
            .sheet(item: $zoomed) { page in
                ScrollView([.horizontal, .vertical]) {
                    Image(uiImage: PageImage.image(for: page, pixelWidth: 1400)).resizable().scaledToFit()
                        .frame(width: UIScreen.main.bounds.width)
                }
                .presentationDragIndicator(.visible)
            }
        }
        .onAppear { document.undoManager = undoManager }
        .onChange(of: letters.map(\.id), initial: true) { model.nameLetters() }
    }

    private static let colors: [Color] = [.blue, .orange, .teal, .purple, .pink, .brown]

    private func letterCard(_ letter: PageModel.Letter, number: Int, of letters: [PageModel.Letter]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Brief \(number)").font(.caption.weight(.bold)).foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Self.colors[(number - 1) % Self.colors.count], in: RoundedRectangle(cornerRadius: 5))
                Group {
                    if letter.naming == .reading {
                        Text("liest den Brief …").foregroundStyle(.purple)
                    } else {
                        Text([letter.date.map { "Brief vom \($0.formatted(date: .numeric, time: .omitted))" },
                              letter.visiblePages.count == 1 ? "1 Seite" : "\(letter.visiblePages.count) Seiten"].compactMap { $0 }.joined(separator: " · "))
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
            }
            let title = Binding(get: { letter.title }, set: { value in
                if number == 1 { document.title = value } else { document.setLetterTitle(value, of: letter.id) }
            })
            TextField("Titel", text: title, prompt: Text("z. B. Stadtwerke"))
                .textFieldStyle(.roundedBorder)
            if let name = letter.naming?.name, name.title != letter.title {
                Button { title.wrappedValue = name.title } label: {
                    Label("Vorschlag: \(name.title)", systemImage: "sparkles")
                        .font(.subheadline).foregroundStyle(.purple).multilineTextAlignment(.leading)
                }
                .buttonStyle(.bordered)
                .tint(.purple)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(letter.pages) { page in
                        PageImage(page: page, width: 64)
                            .onTapGesture { zoomed = page }
                            .draggable(page.id.uuidString) { PageImage(page: page, width: 48) }
                            .dropDestination(for: String.self) { items, _ in
                                let ids = Set(items.compactMap(UUID.init(uuidString:)))
                                document.move(ids, before: page.id)
                                return !ids.isEmpty
                            }
                            .contextMenu { pageMenu(page, in: letter, letters: letters) }
                    }
                }
                .padding(.vertical, 2)
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private func pageMenu(_ page: Page, in letter: PageModel.Letter, letters: [PageModel.Letter]) -> some View {
        if page.id != document.pages.first?.id {
            if page.id == letter.id {
                Button("Trennung aufheben", systemImage: "scissors") { document.setStartsLetter(page.id, false) }
            } else {
                Button("Neuer Brief ab hier", systemImage: "scissors") { document.setStartsLetter(page.id, true) }
            }
        }
        if letters.count > 1 {
            Menu("In Brief verschieben") {
                ForEach(Array(letters.enumerated()), id: \.offset) { index, target in
                    Button("Brief \(index + 1)" + (target.title.isEmpty ? "" : " – \(target.title)")) {
                        if let last = target.pages.last(where: { $0.id != page.id }) { document.move([page.id], after: last.id) }
                    }
                    .disabled(target.id == letter.id)
                }
            }
        }
        Button("Rechts drehen", systemImage: "rotate.right") { document.rotate([page.id], by: 90) }
        Button(page.isHidden ? "Einblenden" : "Ausblenden", systemImage: page.isHidden ? "eye" : "eye.slash") {
            document.setHidden([page.id], !page.isHidden)
        }
        Button("Löschen", systemImage: "trash", role: .destructive) { document.delete([page.id]) }
    }

    private func saveBar(_ count: Int) -> some View {
        VStack(spacing: 10) {
            HStack {
                Text("Ablegen in").foregroundStyle(.secondary)
                Spacer()
                Text(model.folderName).lineLimit(1)
            }
            .font(.footnote)
            Button {
                Task { await model.save() }
            } label: {
                Group {
                    if model.isSaving { ProgressView() } else { Text(count == 1 ? "Sichern" : "\(count) Briefe sichern") }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.isSaving)
        }
        .padding(.horizontal)
        .padding(.top, 10)
        .background(.bar)
    }
}
