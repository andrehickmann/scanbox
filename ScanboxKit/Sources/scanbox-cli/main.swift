import ScanboxKit
import Foundation

let usage = """
usage: scanbox-cli [--host HOST] status
       scanbox-cli [--host HOST] caps
       scanbox-cli [--host HOST] scan [--platen] [--duplex] [--color | --bw] [--dpi N] [--pdf]
                     [--back-rotation 0|180] [--threshold 0.003] [--force] [--backs-only] [--from-raw]
                     [--no-deskew] [--no-rotate] [--no-ocr] [--compress original|medium|small] -o OUT.pdf

HOST defaults to $SCANBOX_HOST. Every received document is also kept in OUT.raw/.
--force merges a duplex scan even if both passes have different page counts.
Pages are straightened automatically unless --no-deskew is given.
--backs-only repeats pass 2 of a duplex scan, reusing the fronts kept in OUT.raw/.
--from-raw scans nothing and rebuilds OUT.pdf from the files in OUT.raw/.
"""

var args = Array(CommandLine.arguments.dropFirst())

@MainActor func flag(_ name: String) -> Bool {
    guard let index = args.firstIndex(of: name) else { return false }
    args.remove(at: index)
    return true
}

@MainActor func option(_ name: String) -> String? {
    guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
    defer { args.removeSubrange(index...index + 1) }
    return args[index + 1]
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}

func waitForPaper(_ client: ESCLClient, _ prompt: String) async throws {
    if try await !client.status().adfLoaded { print(prompt) }
    try await waitForLoadedFeeder(client)
}

func loadPages(in folder: URL, prefix: String, resolution: Int) throws -> [SinglePagePDF] {
    let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        .filter { $0.lastPathComponent.hasPrefix(prefix) }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    return try files.flatMap { url in
        PageDecoder.pages(from: ScannedDocument(data: try Data(contentsOf: url), contentType: ""), resolution: resolution)
    }
}

func runPass(_ client: ESCLClient, _ settings: ScanSettings, label: String, rawFolder: URL) async throws -> [SinglePagePDF] {
    var pages: [SinglePagePDF] = []
    var count = 0
    let started = Date()
    for try await document in client.documents(settings) {
        count += 1
        let ext = document.contentType.contains("pdf") ? "pdf" : "jpg"
        try document.data.write(to: rawFolder.appending(path: "\(label)-\(count).\(ext)"))
        let decoded = PageDecoder.pages(from: document, resolution: settings.resolution)
        pages += decoded
        print(String(format: "  %@ #%d: %@, %d KB, %d page(s), %.1fs",
                     label, count, document.contentType, document.data.count / 1024, decoded.count, Date().timeIntervalSince(started)))
    }
    return pages
}

guard let host = option("--host") ?? ProcessInfo.processInfo.environment["SCANBOX_HOST"] else { fail(usage) }
guard let command = args.first else { fail(usage) }
args.removeFirst()

do {
    let client = try ESCLClient(host: host)
    switch command {
    case "status":
        let status = try await client.status()
        print("state: \(status.state), adf: \(status.adfState ?? "-")")

    case "caps":
        let caps = try await client.capabilities()
        print("\(caps.makeAndModel), ADF duplex: \(caps.adfDuplex)")
        for (source, info) in caps.sources.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            print("  \(source.rawValue): \(info.minWidth)-\(info.maxWidth) x \(info.minHeight)-\(info.maxHeight), dpi \(info.resolutions), \(info.colorModes), \(info.formats)")
        }

    case "scan":
        guard let outPath = option("-o") else { fail(usage) }
        let fromRaw = flag("--from-raw")
        let backsOnly = flag("--backs-only") || fromRaw
        let processing = ProcessingOptions(deskew: !flag("--no-deskew"), autoRotate: !flag("--no-rotate"), recognizeText: !flag("--no-ocr"))
        let compression = option("--compress").flatMap(Compression.init(rawValue:)) ?? .original
        let duplex = flag("--duplex") || backsOnly
        let force = flag("--force")
        var settings = ScanSettings(source: flag("--platen") ? .platen : .feeder)
        if flag("--pdf") { settings.format = .pdf }
        if flag("--color") { settings.colorMode = .color }
        if flag("--bw") { settings.colorMode = .blackAndWhite }
        if let dpi = option("--dpi").flatMap(Int.init) { settings.resolution = dpi }
        let backRotation = option("--back-rotation").flatMap(Int.init) ?? 0
        let threshold = option("--threshold").flatMap(Double.init) ?? BlankPageDetector.defaultThreshold
        guard args.isEmpty else { fail("unknown arguments: \(args)\n\n\(usage)") }

        let out = URL(filePath: outPath)
        let rawFolder = out.deletingPathExtension().appendingPathExtension("raw")
        try FileManager.default.createDirectory(at: rawFolder, withIntermediateDirectories: true)

        let fronts: [SinglePagePDF]
        if backsOnly {
            fronts = try loadPages(in: rawFolder, prefix: "front-", resolution: settings.resolution)
            for old in try FileManager.default.contentsOfDirectory(at: rawFolder, includingPropertiesForKeys: nil)
            where !fromRaw && old.lastPathComponent.hasPrefix("back-") { try FileManager.default.removeItem(at: old) }
            guard !fronts.isEmpty else { fail("No front pages found in \(rawFolder.path)") }
        } else {
            if settings.source == .feeder {
                try await waitForPaper(client, "Waiting for paper: load the stack face up into the ADF …")
            }
            print("Pass 1 …")
            fronts = try await runPass(client, settings, label: duplex ? "front" : "page", rawFolder: rawFolder)
        }

        var tagged: [(page: SinglePagePDF, isBack: Bool)] = fronts.map { ($0, false) }
        if duplex {
            let backs: [SinglePagePDF]
            if fromRaw {
                backs = try loadPages(in: rawFolder, prefix: "back-", resolution: settings.resolution)
            } else {
                try await waitForPaper(client, "\(fronts.count) front(s). Waiting for paper: flip the stack like a book page and load it again …")
                print("Pass 2 …")
                backs = try await runPass(client, settings, label: "back", rawFolder: rawFolder)
            }
            if backs.count != fronts.count && !force {
                fail("Page count mismatch: \(fronts.count) fronts, \(backs.count) backs. Raw files kept in \(rawFolder.path). Rerun with --force to merge anyway.")
            }
            tagged = interleave(fronts: fronts.map { ($0, false) }, backs: backs.map { ($0, true) })
        }

        let started = Date()
        var pages: [ExportPage] = []
        for (number, item) in tagged.enumerated() {
            guard let data = item.page.document.dataRepresentation(),
                  let result = await PageProcessor.analyse([data], options: processing).first else { continue }
            let blank = item.isBack && result.inkRatio < threshold
            print(String(format: "  page %2d%@: ink %.3f%%, upright %@, skew %+.2f°, %d text lines%@",
                         number + 1, item.isBack ? " (back)" : "", result.inkRatio * 100,
                         result.uprightRotation.map { "\($0)°" } ?? "?", result.skew, result.text?.count ?? 0,
                         blank ? " -> blank, skipped" : ""))
            if blank { continue }
            let rotation = result.uprightRotation ?? (item.isBack ? backRotation : 0)
            pages.append(ExportPage(pdf: result.straightened ?? result.original, rotation: rotation, text: result.text))
        }
        print(String(format: "Analysed in %.1fs", Date().timeIntervalSince(started)))
        guard let pdf = await PDFBuilder.build(pages, title: out.deletingPathExtension().lastPathComponent,
                                               compression: compression, recognizeText: processing.recognizeText) else { fail("Could not build PDF") }
        try PDFExporter.write(pdf, to: out)
        print("Wrote \(pages.count) page(s), \(pdf.count / 1024) KB to \(out.path)")

    default:
        fail(usage)
    }
} catch {
    fail("error: \(error.localizedDescription)")
}
