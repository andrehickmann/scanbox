import Foundation

/// One document as delivered by `NextDocument`: usually one page, but may be a multi-page PDF.
public struct ScannedDocument: Sendable {
    public var data: Data
    public var contentType: String

    public init(data: Data, contentType: String) {
        self.data = data
        self.contentType = contentType
    }
}

/// Abstraction over the scanner so scan logic can be tested without hardware.
public protocol ScannerClient: Sendable {
    func status() async throws -> ScannerStatus
    func capabilities() async throws -> ScannerCapabilities
    /// Runs one scan job and hands each received document to `onDocument`, in order.
    /// Cancelling the calling task cancels the job on the device.
    func scan(_ settings: ScanSettings, onDocument: (ScannedDocument) async throws -> Void) async throws
}

public struct ESCLClient: ScannerClient {
    public let baseURL: URL
    private let session: URLSession
    private let retries: Int
    private let busyDelay: Duration

    /// `host` may be an IP, a Bonjour name or `host:port`.
    public init(host: String, timeout: TimeInterval = 20, retries: Int = 3, busyDelay: Duration = .seconds(3)) throws {
        guard let url = URL(string: "http://\(host)/eSCL/"), url.host() != nil else { throw ESCLError.badHost(host) }
        baseURL = url
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        session = URLSession(configuration: config)
        self.retries = retries
        self.busyDelay = busyDelay
    }

    public func status() async throws -> ScannerStatus {
        try ScannerStatus(xml: try await get("ScannerStatus"))
    }

    public func capabilities() async throws -> ScannerCapabilities {
        try ScannerCapabilities(xml: try await get("ScannerCapabilities"))
    }

    public func scan(_ settings: ScanSettings, onDocument: (ScannedDocument) async throws -> Void) async throws {
        let settings = settings.fitted(to: try await capabilities())
        let jobURL = try await createJob(settings)

        do {
            var first = true
            while true {
                try Task.checkCancellation()
                // Brother ADFs answer 404 (job done) too early if the next page is requested right away.
                if !first, settings.source == .feeder { try await Task.sleep(for: .seconds(1)) }
                first = false
                let (data, response) = try await send(URLRequest(url: jobURL.appending(path: "NextDocument")))
                if response.statusCode == 404 {
                    // A jam also ends the job with 404, so check why it ended.
                    let status = try await self.status()
                    if status.adfState == "ScannerAdfJam" || status.state == "Stopped" { throw ESCLError.stopped(status) }
                    return
                }
                guard response.statusCode == 200 else { throw ESCLError.http(response.statusCode) }
                try await onDocument(ScannedDocument(data: data, contentType: response.mimeType ?? settings.format.rawValue))
            }
        } catch {
            var delete = URLRequest(url: jobURL)
            delete.httpMethod = "DELETE"
            _ = try? await send(delete)
            throw error
        }
    }

    private func createJob(_ settings: ScanSettings) async throws -> URL {
        var request = URLRequest(url: baseURL.appending(path: "ScanJobs"))
        request.httpMethod = "POST"
        request.setValue("text/xml", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(settings.xml.utf8)
        let (_, response) = try await send(request)
        guard response.statusCode == 201,
              let location = response.value(forHTTPHeaderField: "Location"),
              let url = URL(string: location, relativeTo: baseURL)?.absoluteURL
        else { throw ESCLError.jobRejected(response.statusCode) }
        return url
    }

    private func get(_ path: String) async throws -> Data {
        let (data, response) = try await send(URLRequest(url: baseURL.appending(path: path)))
        guard response.statusCode == 200 else { throw ESCLError.http(response.statusCode) }
        return data
    }

    /// Retries network errors (a printer waking from sleep often drops the first request)
    /// and HTTP 503 (busy) after `busyDelay`.
    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            attempt += 1
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                if http.statusCode == 503, attempt <= retries {
                    try await Task.sleep(for: busyDelay)
                    continue
                }
                return (data, http)
            } catch let error as URLError where error.code != .cancelled && attempt <= retries {
                continue
            }
        }
    }
}
