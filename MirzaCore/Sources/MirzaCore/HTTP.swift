import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HTTPResponse: Equatable, Sendable {
    public let status: Int
    public let body: Data

    public init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }

    public var isSuccess: Bool { (200..<300).contains(status) }
}

/// The request did not get an answer.
public struct HTTPError: Error, Equatable, Sendable {
    public let failure: Failure
    /// Technical detail for the log (no user data, no address).
    public let detail: String

    public init(failure: Failure, detail: String) {
        self.failure = failure
        self.detail = detail
    }
}

/// Requests to the Mirza servers. Throws `HTTPError` when no answer came.
public protocol HTTPClient: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResponse
}

/// The real client.
public struct URLSessionHTTP: HTTPClient {
    private let session: URLSession

    public init(session: URLSession = URLSessionHTTP.makeSession()) {
        self.session = session
    }

    public static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.httpAdditionalHeaders = ["User-Agent": MirzaConfig.userAgent]
        return URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> HTTPResponse {
        try await withCheckedThrowingContinuation { continuation in
            let task = session.dataTask(with: request) { data, response, error in
                if let http = response as? HTTPURLResponse, error == nil {
                    continuation.resume(returning: HTTPResponse(status: http.statusCode, body: data ?? Data()))
                    return
                }
                let code = (error as? URLError)?.code ?? .unknown
                continuation.resume(throwing: HTTPError(
                    failure: Failure.from(urlErrorCode: code),
                    detail: "url error \(code.rawValue)"
                ))
            }
            task.resume()
        }
    }
}

/// `a=1&b=2` for a form post, with everything but letters, digits and `-._~` escaped.
public func formBody(_ fields: [(String, String)]) -> Data {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
    return Data(fields.map { "\(escape($0.0))=\(escape($0.1))" }.joined(separator: "&").utf8)
}

func formRequest(url: String, fields: [(String, String)]) -> URLRequest? {
    guard let url = URL(string: url) else { return nil }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    request.httpBody = formBody(fields)
    return request
}

/// A server message is shown only when it is plain Persian written for users: no Latin
/// letters and no digits (the rule of the Android app).
public func serverText(_ message: String?) -> String? {
    guard let message = message?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty else { return nil }
    var hasPersian = false
    for scalar in message.unicodeScalars {
        switch scalar.value {
        case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x06F0...0x06F9, 0x0660...0x0669:
            return nil
        case 0x0600...0x06FF:
            hasPersian = true
        default:
            break
        }
    }
    return hasPersian ? message : nil
}

/// The Persian message of an error answer: `{message: {fa} | string}`.
func errorMessageFa(_ body: Data) -> String? {
    guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return nil }
    if let text = json["message"] as? String { return serverText(text) }
    return serverText((json["message"] as? [String: Any])?["fa"] as? String)
}
