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

/// Large zoomable view of one page.
struct PageZoomView: NSViewRepresentable {
    let page: Page

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePage
        view.backgroundColor = .windowBackgroundColor
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        view.document = PDFExporter.document([PDFExporter.Item(page: page.content, rotation: page.rotation)], title: nil)
    }
}
