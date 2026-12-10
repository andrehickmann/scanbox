import PDFKit
import QuickLook
import ScanboxKit
import SwiftUI

@main
struct ScanboxPhoneApp: App {
    @State private var model = PhoneModel()

    var body: some Scene {
        WindowGroup {
            StartView().environment(model)
        }
    }
}

struct StartView: View {
    @Environment(PhoneModel.self) private var model
    @State private var mode = ScanSession.Mode.duplex
    @State private var showsCamera = false
    @State private var showsSettings = false
    @State private var preview: URL?

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 8) {
                        Circle().fill(model.printer.color).frame(width: 9, height: 9)
                        Text(model.printerName).fontWeight(.semibold).lineLimit(1)
                        Text(model.printer.label).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Picker("Modus", selection: $mode) {
                        Text("Beidseitig").tag(ScanSession.Mode.duplex)
                        Text("Einseitig").tag(ScanSession.Mode.simplex)
                        Text("Vom Glas").tag(ScanSession.Mode.platen)
                    }
                    .pickerStyle(.segmented)
                    Button { model.startScan(mode) } label: {
                        Text("Mit Drucker scannen").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                Section {
                    Button { showsCamera = true } label: {
                        Label("Mit Kamera scannen", systemImage: "camera").frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                    .disabled(model.isImporting)
                    if model.isImporting {
                        HStack { ProgressView(); Text("Texterkennung läuft …").foregroundStyle(.secondary) }
                    }
                }
                Section {
                    if model.recent.isEmpty {
                        Text("Noch nichts gesichert").foregroundStyle(.secondary)
                    }
                    ForEach(model.recent, id: \.self) { url in
                        Button { preview = url } label: {
                            HStack {
                                Text(url.deletingPathExtension().lastPathComponent).lineLimit(2)
                                Spacer()
                                if FintaraMark.date(url) != nil { Image(systemName: "checkmark").foregroundStyle(.green) }
                            }
                        }
                        .tint(.primary)
                        .swipeActions {
                            if model.fintara != nil {
                                Button("Fintara") { Task { await model.send([url]) } }.tint(.blue)
                            }
                        }
                    }
                } header: {
                    Text("Zuletzt gesichert")
                } footer: {
                    Text("Ablage: \(model.folderName). Alle Dateien zeigt die Dateien-App.")
                }
            }
            .navigationTitle("Scanbox")
            .toolbar {
                Button { showsSettings = true } label: { Image(systemName: "gearshape") }
            }
            .refreshable { model.reloadRecent(); await model.refreshPrinter() }
            .overlay(alignment: .bottom) { noticeView }
        }
        .quickLookPreview($preview, in: model.recent)
        // One cover for scanning and reviewing, so a finished scan turns into its review without
        // dismissing one cover while presenting another.
        .fullScreenCover(isPresented: Binding(get: { model.session != nil || model.document != nil },
                                              set: { if !$0 { model.cancelScan(); model.discardDocument() } })) {
            Group {
                if let session = model.session {
                    ScanFlowView(session: session)
                } else if let document = model.document {
                    ReviewView(document: document)
                }
            }
            .environment(model)
            .appAlert(model, when: true)
        }
        .fullScreenCover(isPresented: $showsCamera) {
            DocumentCamera { images in
                showsCamera = false
                if !images.isEmpty { Task { await model.importCamera(images) } }
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showsSettings) { PhoneSettingsView().environment(model) }
        // While the scan cover is up, it shows the alert itself; an alert on the view below would stay hidden.
        .appAlert(model, when: model.session == nil && model.document == nil)
    }

    @ViewBuilder private var noticeView: some View {
        if let notice = model.notice {
            Label(notice, systemImage: "checkmark.circle.fill")
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

extension View {
    func appAlert(_ model: PhoneModel, when shown: Bool) -> some View {
        alert("Scanbox", isPresented: Binding(get: { shown && model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK") { model.alert = nil }
        } message: {
            Text(model.alert ?? "")
        }
    }
}

/// Page thumbnail with the editor's rotation applied.
struct PageImage: View {
    let page: Page
    var width: CGFloat = 64

    var body: some View {
        Image(uiImage: Self.image(for: page, pixelWidth: Int(width * 3)))
            .resizable()
            .scaledToFit()
            .frame(width: width, height: width * 1.42)
            .background(.white)
            .opacity(page.isHidden ? 0.35 : 1)
            .overlay(alignment: .topLeading) {
                if !page.label.isEmpty {
                    Text(page.label).font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 3).background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 3)).padding(3)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.secondary.opacity(0.3)))
    }

    private static let cache = NSCache<NSString, UIImage>()

    static func image(for page: Page, pixelWidth: Int) -> UIImage {
        let key = "\(page.id)-\(page.isStraightened)-\(page.rotation)-\(pixelWidth)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let content = page.content
        let base = withExtendedLifetime(content.document) {
            content.page.thumbnail(of: CGSize(width: pixelWidth, height: Int(Double(pixelWidth) * 1.42)), for: .mediaBox)
        }
        // The image orientation turns it; nothing is redrawn.
        let orientation: UIImage.Orientation = switch page.rotation {
        case 90: .right
        case 180: .down
        case 270: .left
        default: .up
        }
        let image = base.cgImage.map { UIImage(cgImage: $0, scale: base.scale, orientation: orientation) } ?? base
        cache.setObject(image, forKey: key)
        return image
    }
}
