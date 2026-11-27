import BriefScanKit
import PDFKit
import SwiftUI

/// Page thumbnails with the editor's rotation applied, cached per state.
@MainActor
enum Thumbnails {
    private static let cache = NSCache<NSString, NSImage>()

    static func image(for page: Page, width: CGFloat) -> NSImage {
        let pixelWidth = Int(width * 2 / 40 + 1) * 40  // bucket sizes so the slider doesn't flood the cache
        let key = "\(page.id)-\(page.isStraightened)-\(page.rotation)-\(pixelWidth)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let content = page.content
        let base = withExtendedLifetime(content.document) {
            content.page.thumbnail(of: NSSize(width: pixelWidth, height: Int(Double(pixelWidth) * 1.42)), for: .mediaBox)
        }
        let image = rotated(base, clockwise: page.rotation)
        cache.setObject(image, forKey: key)
        return image
    }

    private static func rotated(_ image: NSImage, clockwise degrees: Int) -> NSImage {
        guard degrees % 360 != 0, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        let quarter = degrees % 180 != 0
        let width = quarter ? cg.height : cg.width, height = quarter ? cg.width : cg.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return image }
        context.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        context.rotate(by: -CGFloat(degrees) * .pi / 180)
        context.draw(cg, in: CGRect(x: -CGFloat(cg.width) / 2, y: -CGFloat(cg.height) / 2, width: CGFloat(cg.width), height: CGFloat(cg.height)))
        guard let result = context.makeImage() else { return image }
        return NSImage(cgImage: result, size: NSSize(width: width, height: height))
    }
}

struct PageThumbnail: View {
    let page: Page
    var width: CGFloat = 120
    var isSelected = false

    var body: some View {
        Image(nsImage: Thumbnails.image(for: page, width: width))
            .resizable()
            .scaledToFit()
            .frame(width: width, height: width * 1.42)
            .background(.white)
            .opacity(page.isHidden ? 0.4 : 1)
            .overlay(alignment: .topTrailing) {
                if page.isBlank && page.isHidden {
                    badge("leer", color: .orange)
                } else if page.isHidden {
                    badge("ausgeblendet", color: .gray)
                }
            }
            .overlay(alignment: .topLeading) {
                if !page.label.isEmpty { badge(page.label, color: .black.opacity(0.6)) }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: isSelected ? 3 : 1)
            }
            .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
            .help(page.isStraightened ? String(format: "begradigt %+.1f°", page.skew) : "")
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color, in: RoundedRectangle(cornerRadius: 4))
            .padding(5)
    }
}

/// Sheet with one large, zoomable page; ← → (or the buttons) page through `pages`.
struct PageViewer: View {
    let pages: [Page]
    @State private var index: Int
    /// 0 = whole page, -1 = page width, otherwise a scale factor (1 = 100 %).
    @AppStorage("viewerZoom") private var zoom: Double = 0
    @State private var actualScale: Double = 1
    @Environment(\.dismiss) private var dismiss

    private static let levels: [Double] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4]

    init(pages: [Page], startingAt id: Page.ID) {
        self.pages = pages
        _index = State(initialValue: pages.firstIndex { $0.id == id } ?? 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            if pages.indices.contains(index) {
                PageZoomView(page: pages[index], zoom: zoom, onArrow: step) { actualScale = $0 }
            }
            Divider()
            HStack(spacing: 12) {
                Button { step(-1) } label: { Image(systemName: "chevron.left") }
                    .disabled(index == 0)
                Text("Seite \(index + 1) von \(pages.count)")
                    .monospacedDigit()
                    .frame(minWidth: 110)
                Button { step(1) } label: { Image(systemName: "chevron.right") }
                    .disabled(index >= pages.count - 1)
                if pages.indices.contains(index), !pages[index].label.isEmpty || pages[index].isHidden {
                    Text([pages[index].label, pages[index].isHidden ? "wird nicht gesichert" : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                zoomControls
                Button("Schließen") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .controlSize(.large)
            .padding(12)
        }
        .frame(minWidth: 680, idealWidth: 800, minHeight: 760, idealHeight: 940)
    }

    private func step(_ delta: Int) {
        index = min(max(index + delta, 0), pages.count - 1)
    }

    private var zoomControls: some View {
        HStack(spacing: 4) {
            Button { zoom = Self.levels.last { $0 < actualScale - 0.01 } ?? Self.levels[0] } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .keyboardShortcut("-", modifiers: .command)
            .help("Verkleinern (⌘−)")
            Menu {
                Button("Ganze Seite") { zoom = 0 }.keyboardShortcut("0", modifiers: .command)
                Button("Seitenbreite") { zoom = -1 }
                Divider()
                ForEach(Self.levels, id: \.self) { level in
                    Button("\(Int(level * 100)) %") { zoom = level }
                }
            } label: {
                Text(zoom == 0 ? "Ganze Seite" : zoom < 0 ? "Seitenbreite" : "\(Int((actualScale * 100).rounded())) %")
                    .monospacedDigit()
                    .frame(minWidth: 90)
            }
            .fixedSize()
            Button { zoom = Self.levels.first { $0 > actualScale + 0.01 } ?? Self.levels.last! } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .keyboardShortcut("+", modifiers: .command)
            .help("Vergrößern (⌘+)")
        }
        .help("← → blättert, Zoomen auch mit dem Trackpad")
    }
}

/// PDFView that reports ← and → instead of scrolling sideways.
final class ArrowKeyPDFView: PDFView {
    var onArrow: ((Int) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .leftArrow?: onArrow?(-1)
        case .rightArrow?: onArrow?(1)
        default: super.keyDown(with: event)
        }
    }
}

/// Large zoomable view of one page.
struct PageZoomView: NSViewRepresentable {
    let page: Page
    var zoom: Double = 0
    var onArrow: (Int) -> Void = { _ in }
    var onScale: (Double) -> Void = { _ in }

    func makeNSView(context: Context) -> ArrowKeyPDFView {
        let view = ArrowKeyPDFView()
        view.autoScales = true
        view.displayMode = .singlePage
        view.backgroundColor = .windowBackgroundColor
        context.coordinator.observe(view)
        return view
    }

    func updateNSView(_ view: ArrowKeyPDFView, context: Context) {
        view.onArrow = onArrow
        context.coordinator.onScale = onScale
        let coordinator = context.coordinator
        let pageChanged = coordinator.shownPage != page.id || coordinator.shownRotation != page.rotation
        if pageChanged {
            coordinator.shownPage = page.id
            coordinator.shownRotation = page.rotation
            view.document = PDFExporter.document([PDFExporter.Item(page: page.content, rotation: page.rotation)], title: nil)
        }
        if pageChanged || coordinator.appliedZoom != zoom {
            coordinator.appliedZoom = zoom
            // After layout, so "page width" knows the view's size.
            DispatchQueue.main.async { Self.apply(zoom, to: view) }
        }
        // Take keyboard focus so the arrow keys work without clicking first.
        DispatchQueue.main.async { if view.window?.firstResponder !== view { view.window?.makeFirstResponder(view) } }
    }

    private static func apply(_ zoom: Double, to view: PDFView) {
        if zoom == 0 {
            view.autoScales = true
        } else if zoom < 0, let page = view.document?.page(at: 0) {
            let box = page.bounds(for: view.displayBox)
            let width = page.rotation % 180 == 0 ? box.width : box.height
            view.autoScales = false
            view.scaleFactor = max((view.bounds.width - 24) / width, 0.1)
        } else {
            view.autoScales = false
            view.scaleFactor = zoom
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator: NSObject {
        var shownPage: Page.ID?
        var shownRotation: Int?
        var appliedZoom: Double?
        var onScale: (Double) -> Void = { _ in }

        func observe(_ view: PDFView) {
            NotificationCenter.default.addObserver(self, selector: #selector(scaleChanged(_:)), name: .PDFViewScaleChanged, object: view)
        }

        @objc private func scaleChanged(_ notification: Notification) {
            guard let view = notification.object as? PDFView else { return }
            onScale(Double(view.scaleFactor))
        }
    }
}

/// Identifies which page a viewer sheet opens on.
struct ViewerStart: Identifiable {
    let id: Page.ID
}
