import Foundation

/// Hands PDFs to Fintara's document inbox (`POST /api/documents`) with a device token.
/// A device token may only upload; it cannot read anything back.
public struct FintaraClient: Sendable {
    public enum ConnectionCheck: Equatable, Sendable {
        case valid
        case invalidToken
        case unexpected(Int)
    }

    /// One entry of Fintara's `DeviceUploadResultDto`.
    public struct UploadResult: Decodable, Equatable, Sendable {
        public var fileName: String
        public var documentId: String?
        public var alreadyKnown: Bool
        public var error: String?
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case invalidToken
        case tooLarge
        case rateLimited
        case http(Int, String)
        case rejected(String)

        public var errorDescription: String? {
            switch self {
            case .invalidToken: "Fintara lehnt den Geräte-Schlüssel ab."
            case .tooLarge: "Die Datei ist größer, als Fintara annimmt."
            case .rateLimited: "Fintara nimmt gerade keine weiteren Dateien an. Versuche es in einer Minute erneut."
            case .http(let code, let message): "Fintara antwortet mit Fehler \(code)\(message.isEmpty ? "" : ": \(message)")"
            case .rejected(let message): "Fintara hat die Datei nicht angenommen: \(message)"
            }
        }
    }

    public static let tokenHeader = "x-fc-device-token"

    public let endpoint: URL
    private let token: String
    private let session: URLSession

    /// `server` is Fintara's address, e.g. `https://fintara.example.org`.
    public init?(server: String, token: String, session: URLSession = .shared) {
        var trimmed = server.trimmingCharacters(in: .whitespaces)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.hasSuffix("/api") { trimmed.removeLast(4) }
        guard !token.isEmpty, let url = URL(string: trimmed), url.scheme?.hasPrefix("http") == true, url.host() != nil else { return nil }
        endpoint = url.appending(path: "api/documents")
        self.token = token
        self.session = session
    }

    /// Sends an upload without a file: Fintara answers 400 ("Keine Datei erhalten") for a valid
    /// token and 401 otherwise, and stores nothing either way.
    public func checkConnection() async throws -> ConnectionCheck {
        let (_, response) = try await session.data(for: request(body: Self.multipartBody(boundary: boundary, files: [])))
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 400: return .valid
        case 401, 403: return .invalidToken
        case let code: return .unexpected(code)
        }
    }

    public func upload(_ file: URL) async throws -> UploadResult {
        let data = try Data(contentsOf: file)
        let body = Self.multipartBody(boundary: boundary, files: [(file.lastPathComponent, data, "application/pdf")])
        let (responseData, response) = try await session.data(for: request(body: body))
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200..<300:
            guard let result = try JSONDecoder().decode([UploadResult].self, from: responseData).first else {
                throw Failure.http(code, "leere Antwort")
            }
            if let error = result.error, result.documentId == nil { throw Failure.rejected(error) }
            return result
        case 401, 403: throw Failure.invalidToken
        case 413: throw Failure.tooLarge
        case 429: throw Failure.rateLimited
        default: throw Failure.http(code, Self.message(in: responseData))
        }
    }

    private let boundary = "Scanbox-\(UUID().uuidString)"

    private func request(body: Data) -> URLRequest {
        var request = URLRequest(url: endpoint, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue(token, forHTTPHeaderField: Self.tokenHeader)
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    static func multipartBody(boundary: String, files: [(name: String, data: Data, type: String)]) -> Data {
        var body = Data()
        for file in files {
            let name = file.name.replacingOccurrences(of: "\"", with: "'")
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"files\"; filename=\"\(name)\"\r\nContent-Type: \(file.type)\r\n\r\n".utf8))
            body.append(file.data)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        return body
    }

    /// NestJS error bodies look like `{"message": "…", "statusCode": 400}`.
    private static func message(in data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        return (object["message"] as? String) ?? ""
    }
}

/// Remembers on the file itself (extended attribute) when it was handed to Fintara,
/// so the mark survives renaming and moving. Saving a changed version must `clear` it:
/// `replaceItemAt` would carry it over to content Fintara has never seen.
public enum FintaraMark {
    // Name from before the rename to Scanbox, kept so existing marks stay valid.
    private static let name = "local.briefscan.fintara-sent"

    public static func set(_ url: URL, date: Date = Date()) {
        let value = Data(ISO8601DateFormatter().string(from: date).utf8)
        _ = value.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, value.count, 0, 0) }
    }

    public static func clear(_ url: URL) {
        removexattr(url.path, name, 0)
    }

    public static func date(_ url: URL) -> Date? {
        let length = getxattr(url.path, name, nil, 0, 0, 0)
        guard length > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard getxattr(url.path, name, &buffer, length, 0, 0) == length else { return nil }
        return ISO8601DateFormatter().date(from: String(decoding: buffer, as: UTF8.self))
    }
}
