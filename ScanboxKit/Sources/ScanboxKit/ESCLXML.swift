import Foundation

public enum InputSource: String, Sendable, CaseIterable {
    case feeder = "Feeder"
    case platen = "Platen"
}

public enum ColorMode: String, Sendable, CaseIterable {
    case blackAndWhite = "BlackAndWhite1"
    case grayscale = "Grayscale8"
    case color = "RGB24"
}

public enum DocumentFormat: String, Sendable {
    case pdf = "application/pdf"
    case jpeg = "image/jpeg"
}

/// Settings for one eSCL scan job. Region units are 1/300 inch.
public struct ScanSettings: Sendable, Equatable {
    public var source: InputSource
    public var colorMode: ColorMode
    public var resolution: Int
    public var format: DocumentFormat
    public var width: Int
    public var height: Int

    /// Defaults to A4 (2480 × 3508), grayscale, 300 dpi, JPEG. JPEG because the ADF then delivers
    /// one page per `NextDocument` (live preview, pages survive a jam); with PDF it sends the whole
    /// pass as one document at the very end. The resulting PDF is about the same size.
    public init(source: InputSource = .feeder, colorMode: ColorMode = .grayscale, resolution: Int = 300,
                format: DocumentFormat = .jpeg, width: Int = 2480, height: Int = 3508) {
        self.source = source
        self.colorMode = colorMode
        self.resolution = resolution
        self.format = format
        self.width = width
        self.height = height
    }

    /// Clamps the scan region to what the chosen input source supports
    /// (e.g. the MFC-L2800DW platen stops at 3507, one short of A4).
    public func fitted(to caps: ScannerCapabilities) -> ScanSettings {
        guard let source = caps.sources[source] else { return self }
        var copy = self
        copy.width = min(max(width, source.minWidth), source.maxWidth)
        copy.height = min(max(height, source.minHeight), source.maxHeight)
        return copy
    }

    /// Compact on purpose: the MFC-L2800DW silently ignores settings (and scans with its
    /// defaults: JPEG, colour, 200 dpi, Letter) as soon as there is whitespace between elements.
    public var xml: String {
        [
            #"<?xml version="1.0" encoding="UTF-8"?>"#,
            #"<scan:ScanSettings xmlns:scan="http://schemas.hp.com/imaging/escl/2011/05/03" xmlns:pwg="http://www.pwg.org/schemas/2010/12/sm">"#,
            "<pwg:Version>2.0</pwg:Version>",
            "<scan:Intent>Document</scan:Intent>",
            "<pwg:ScanRegions><pwg:ScanRegion>",
            "<pwg:ContentRegionUnits>escl:ThreeHundredthsOfInches</pwg:ContentRegionUnits>",
            "<pwg:XOffset>0</pwg:XOffset><pwg:YOffset>0</pwg:YOffset>",
            "<pwg:Width>\(width)</pwg:Width><pwg:Height>\(height)</pwg:Height>",
            "</pwg:ScanRegion></pwg:ScanRegions>",
            "<pwg:InputSource>\(source.rawValue)</pwg:InputSource>",
            "<scan:ColorMode>\(colorMode.rawValue)</scan:ColorMode>",
            "<pwg:DocumentFormat>\(format.rawValue)</pwg:DocumentFormat>",
            "<scan:DocumentFormatExt>\(format.rawValue)</scan:DocumentFormatExt>",
            "<scan:XResolution>\(resolution)</scan:XResolution>",
            "<scan:YResolution>\(resolution)</scan:YResolution>",
            "</scan:ScanSettings>",
        ].joined()
    }
}

public struct ScannerStatus: Sendable, Equatable {
    /// `Idle`, `Processing`, `Testing`, `Stopped` or `Down`.
    public var state: String
    /// e.g. `ScannerAdfLoaded`, `ScannerAdfEmpty`, `ScannerAdfJam`; nil if the device has no ADF.
    public var adfState: String?

    public var isIdle: Bool { state == "Idle" }
    public var adfLoaded: Bool { adfState == "ScannerAdfLoaded" }

    public init(state: String, adfState: String?) {
        self.state = state
        self.adfState = adfState
    }

    public init(xml: Data) throws {
        let root = try XMLNode.parse(xml)
        guard let state = root.first("State")?.text else { throw ESCLError.malformedXML("State missing") }
        self.init(state: state, adfState: root.first("AdfState")?.text)
    }
}

public struct ScannerCapabilities: Sendable, Equatable {
    public struct Source: Sendable, Equatable {
        public var minWidth: Int, maxWidth: Int, minHeight: Int, maxHeight: Int
        public var resolutions: [Int]
        public var colorModes: [String]
        public var formats: [String]
    }

    public var makeAndModel: String
    public var sources: [InputSource: Source]
    public var adfDuplex: Bool

    public init(xml: Data) throws {
        let root = try XMLNode.parse(xml)
        makeAndModel = root.first("MakeAndModel")?.text ?? "eSCL scanner"
        adfDuplex = root.first("AdfDuplexInputCaps") != nil
        sources = [:]
        if let platen = root.first("PlatenInputCaps") { sources[.platen] = Self.source(platen) }
        if let adf = root.first("AdfSimplexInputCaps") { sources[.feeder] = Self.source(adf) }
    }

    private static func source(_ node: XMLNode) -> Source {
        func int(_ name: String) -> Int { Int(node.first(name)?.text ?? "") ?? 0 }
        let resolutions = node.all("XResolution").compactMap { Int($0.text) }
        return Source(
            minWidth: int("MinWidth"), maxWidth: int("MaxWidth"),
            minHeight: int("MinHeight"), maxHeight: int("MaxHeight"),
            resolutions: Array(Set(resolutions)).sorted(),
            colorModes: node.all("ColorMode").map(\.text),
            formats: Array(Set(node.all("DocumentFormat").map(\.text))).sorted()
        )
    }
}

public enum ESCLError: Error, Equatable, LocalizedError {
    case malformedXML(String)
    case http(Int)
    case jobRejected(Int)
    case badHost(String)
    /// The device stopped mid-job, e.g. paper jam. Pages received so far stay valid.
    case stopped(ScannerStatus)

    public var errorDescription: String? {
        switch self {
        case .malformedXML(let detail): "Malformed eSCL XML: \(detail)"
        case .http(let code): "Scanner answered HTTP \(code)"
        case .jobRejected(let code): "Scanner rejected the scan job (HTTP \(code))"
        case .badHost(let host): "Invalid scanner host: \(host)"
        case .stopped(let status): "Scanner stopped (\(status.state), \(status.adfState ?? "-"))"
        }
    }
}

/// Minimal element tree. Names are local names, so `scan:` vs `pwg:` prefixes never matter.
final class XMLNode {
    let name: String
    var text = ""
    var children: [XMLNode] = []

    init(name: String) { self.name = name }

    /// Depth-first search for the first element with this local name.
    func first(_ name: String) -> XMLNode? {
        for child in children {
            if child.name == name { return child }
            if let hit = child.first(name) { return hit }
        }
        return nil
    }

    func all(_ name: String) -> [XMLNode] {
        children.flatMap { ($0.name == name ? [$0] : []) + $0.all(name) }
    }

    static func parse(_ data: Data) throws -> XMLNode {
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = builder
        guard parser.parse(), let root = builder.root else {
            throw ESCLError.malformedXML(parser.parserError?.localizedDescription ?? "empty document")
        }
        return root
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var root: XMLNode?
        var stack: [XMLNode] = []

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            let node = XMLNode(name: elementName)
            stack.last?.children.append(node)
            if root == nil { root = node }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            stack.last?.text += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            if let node = stack.popLast() { node.text = node.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
    }
}
