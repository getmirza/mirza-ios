import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A request to the Mirza service failed.
public struct ApiError: Error, Equatable, Sendable {
    public let failure: Failure
    /// The server's own Persian sentence, when it wrote one for users.
    public let messageFa: String?
    /// Technical detail for the log.
    public let detail: String

    public init(failure: Failure, messageFa: String? = nil, detail: String = "") {
        self.failure = failure
        self.messageFa = messageFa
        self.detail = detail
    }

    public var why: String { messageFa ?? failure.whyFa }
}

/// The dictation requests of the Mirza service, with the user's access token.
public struct MirzaApi: Sendable {
    private let http: HTTPClient
    private let apiBase: String
    private let token: @Sendable () async -> Result<String, TokenError>

    public init(
        http: HTTPClient,
        apiBase: String = MirzaConfig.apiBase,
        token: @escaping @Sendable () async -> Result<String, TokenError>
    ) {
        self.http = http
        var base = apiBase
        while base.hasSuffix("/") { base.removeLast() }
        self.apiBase = base
        self.token = token
    }

    private func send(path: String, json: [String: Any]? = nil, timeout: TimeInterval) async throws -> Data {
        let access: String
        switch await token() {
        case .success(let value): access = value
        case .failure(let error): throw ApiError(failure: error.failure, detail: "token")
        }
        guard let url = URL(string: apiBase + path) else { throw ApiError(failure: .unknown, detail: "address") }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        if let json {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: json)
        }
        let response: HTTPResponse
        do {
            response = try await http.send(request)
        } catch {
            let error = error as? HTTPError ?? HTTPError(failure: .unknown, detail: "unexpected")
            throw ApiError(failure: error.failure, detail: error.detail)
        }
        guard response.isSuccess else {
            throw ApiError(
                failure: .from(httpStatus: response.status),
                messageFa: errorMessageFa(response.body),
                detail: "\(path) status \(response.status)"
            )
        }
        return response.body
    }

    /// The keyboard subscription: hours left and live dictations.
    public func subscription() async throws -> DictationSubscription {
        let body = try await send(path: "/dictation/subscription", timeout: 20)
        guard let subscription = DictationSubscription.parse(body) else {
            throw ApiError(failure: .serverDown, detail: "subscription answer not read")
        }
        return subscription
    }

    /// The dictated text with its spelling and sentences put right.
    public func cleanup(text: String, mode: CleanupMode, transcribeTaskUid: String?) async throws -> String {
        var json: [String: Any] = ["text": text, "mode": mode.rawValue]
        if let transcribeTaskUid { json["transcribe_task_uid"] = transcribeTaskUid }
        let body = try await send(path: "/dictation/cleanup", json: json, timeout: 20)
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let cleaned = object["text"] as? String
        else { throw ApiError(failure: .serverDown, detail: "cleanup answer not read") }
        return cleaned
    }
}
