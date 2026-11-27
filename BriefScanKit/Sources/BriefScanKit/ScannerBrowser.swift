import Foundation
import Network

/// Finds eSCL scanners on the local network via Bonjour (`_uscan._tcp`).
@MainActor @Observable
public final class ScannerBrowser {
    public struct Found: Identifiable, Hashable, Sendable {
        public var name: String
        /// Host for `ESCLClient`, taken from the TXT record's `adminurl` (e.g. `BRW….local.`).
        public var host: String
        public var id: String { name }
    }

    public private(set) var found: [Found] = []
    @ObservationIgnored private var browser: NWBrowser?

    public init() {}

    public func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_uscan._tcp", domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap(Self.scanner(from:)).sorted { $0.name < $1.name }
            Task { @MainActor in self?.found = found }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    public func stop() {
        browser?.cancel()
        browser = nil
    }

    // ponytail: relies on `adminurl` in the TXT record (Brother, HP, Canon set it); devices
    // without it need the manual host field. Resolve the service via NWConnection if that matters.
    nonisolated private static func scanner(from result: NWBrowser.Result) -> Found? {
        guard case .service(let name, _, _, _) = result.endpoint,
              case .bonjour(let txt) = result.metadata,
              let admin = txt["adminurl"].flatMap(URL.init(string:)),
              let host = admin.host()
        else { return nil }
        let port = admin.port.map { ":\($0)" } ?? ""
        return Found(name: name, host: host + port)
    }
}
