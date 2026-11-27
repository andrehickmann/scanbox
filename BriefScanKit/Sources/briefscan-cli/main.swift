import BriefScanKit
import Foundation

let usage = """
usage: briefscan-cli [--host HOST] status
       briefscan-cli [--host HOST] caps
       briefscan-cli [--host HOST] scan [--platen] [--duplex] [--color | --bw] [--dpi N] [--pdf]
                     [--back-rotation 0|180] [--threshold 0.003] [--force] [--backs-only] [--no-deskew] -o OUT.pdf

HOST defaults to $BRIEFSCAN_HOST. Every received document is also kept in OUT.raw/.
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

/// Polls the scanner until paper has been in the ADF for 3 s in a row, so the feeder
/// does not grab a stack that is still being pushed in (that caused a jam).
func waitForPaper(_ client: ESCLClient, _ prompt: String) async throws {
    var loadedSince: Date?
    var prompted = false
    while true {
        if try await client.status().adfLoaded {
            loadedSince = loadedSince ?? Date()
            if Date().timeIntervalSince(loadedSince!) >= 3 { break }
        } else {
            loadedSince = nil
            if !prompted { print(prompt); prompted = true }
        }
        try await Task.sleep(for: .milliseconds(500))
    }
    if prompted { print("Paper detected.") }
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
    try await client.scan(settings) { document in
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

guard let host = option("--host") ?? ProcessInfo.processInfo.environment["BRIEFSCAN_HOST"] else { fail(usage) }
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
        let deskew = !flag("--no-deskew")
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

        var items = fronts.map { PDFExporter.Item(page: $0) }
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
            let tagged: [(SinglePagePDF, Bool)] = interleave(fronts: fronts.map { ($0, false) }, backs: backs.map { ($0, true) })
            items = []
            for (number, (page, isBack)) in tagged.enumerated() {
                guard isBack else { items.append(.init(page: page)); continue }
                let ratio = BlankPageDetector.inkRatio(of: page)
                let blank = ratio < threshold
                print(String(format: "  page %d (back): ink %.4f%%%@", number + 1, ratio * 100, blank ? " -> blank, skipped" : ""))
                if !blank { items.append(.init(page: page, rotation: backRotation)) }
            }
        }

        if deskew {
            items = items.enumerated().map { number, item in
                let result = Deskew.straighten(item.page)
                print(String(format: "  page %d: skew %+.2f°%@", number + 1, result.angle, result.angle == 0 ? " (left as is)" : ""))
                return PDFExporter.Item(page: result.page, rotation: item.rotation)
            }
        }

        let document = PDFExporter.document(items, title: out.deletingPathExtension().lastPathComponent)
        try PDFExporter.write(document, to: out)
        print("Wrote \(document.pageCount) page(s) to \(out.path)")

    default:
        fail(usage)
    }
} catch {
    fail("error: \(error.localizedDescription)")
}
