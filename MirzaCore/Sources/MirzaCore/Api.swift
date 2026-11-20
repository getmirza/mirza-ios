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

    private let mediaBase: String

    public init(
        http: HTTPClient,
        apiBase: String = MirzaConfig.apiBase,
        mediaBase: String = MirzaConfig.mediaBase,
        token: @escaping @Sendable () async -> Result<String, TokenError>
    ) {
        func trimmed(_ base: String) -> String {
            var base = base
            while base.hasSuffix("/") { base.removeLast() }
            return base
        }
        self.http = http
        self.apiBase = trimmed(apiBase)
        self.mediaBase = trimmed(mediaBase)
        self.token = token
    }

    /// Sends `request` with the user's token. `name` is what the log calls the request.
    private func perform(_ request: URLRequest, name: String) async throws -> Data {
        var request = request
        switch await token() {
        case .success(let access): request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        case .failure(let error): throw ApiError(failure: error.failure, detail: "token")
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
                detail: "\(name) status \(response.status)"
            )
        }
        return response.body
    }

    private func send(path: String, json: [String: Any]? = nil, timeout: TimeInterval) async throws -> Data {
        guard let url = URL(string: apiBase + path) else { throw ApiError(failure: .unknown, detail: "address") }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        if let json {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: json)
        }
        return try await perform(request, name: path)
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

    // MARK: the whole recording as one file

    /// How the whole-recording request waits for its text.
    public struct BatchTiming: Equatable, Sendable {
        public var pollEvery: TimeInterval = 1.5
        public var longestWait: TimeInterval = 180

        public init() {}
    }

    /// The fallback of a dictation whose live link failed: uploads the recording (16 kHz mono
    /// 16-bit PCM) as a WAV file, asks for its transcription and waits for the text.
    /// `attemptId` is the dictation's id, so the server charges the dictation once.
    public func transcribeWholeAudio(
        pcm: Data,
        attemptId: String,
        appVersion: String,
        timing: BatchTiming = BatchTiming()
    ) async throws -> String {
        let fileURL = try await upload(wav: wavFile(pcm: pcm))
        let created = try await send(path: "/transcribes", json: [
            "file_url": fileURL,
            "audio_duration_seconds": Double(pcm.count) / Double(LiveProtocol.bytesPerSecond),
            "meta_data": ["source": "ios", "app_version": appVersion, "attempt_id": attemptId],
        ], timeout: 30)
        guard let uid = ((try? JSONSerialization.jsonObject(with: created)) as? [String: Any])?["uid"] as? String, !uid.isEmpty else {
            throw ApiError(failure: .serverDown, detail: "transcribe answer without a uid")
        }
        let deadline = Date().addingTimeInterval(timing.longestWait)
        while true {
            let body = try await send(path: "/transcribes/\(uid)", timeout: 20)
            let status = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            switch (status["task_status"] as? String)?.lowercased() {
            case "completed", "done":
                return status["result"] as? String ?? ""
            case "error", "failed", "cancelled", "canceled":
                throw ApiError(
                    failure: .unknown,
                    messageFa: serverText(status["failure_detail"] as? String),
                    detail: "transcribe task failed"
                )
            default:
                if Date() > deadline {
                    throw ApiError(failure: .slow, messageFa: "رونویسی طول کشید؛ دوباره امتحان کنید.", detail: "transcribe task not done in time")
                }
            }
            try? await Task.sleep(nanoseconds: UInt64(max(timing.pollEvery, 0) * 1_000_000_000))
        }
    }

    /// Uploads to the media service; returns the file's address.
    private func upload(wav: Data) async throws -> String {
        guard let url = URL(string: mediaBase + "/f/upload") else { throw ApiError(failure: .unknown, detail: "address") }
        let boundary = "mirza-\(UUID().uuidString)"
        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let answer = try await perform(request, name: "upload")
        let json = (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any] ?? [:]
        if let address = json["url"] as? String, !address.isEmpty { return address }
        if let uid = json["uid"] as? String, !uid.isEmpty { return "\(mediaBase)/f/\(uid)" }
        throw ApiError(failure: .serverDown, detail: "upload answer without an address")
    }
}

/// A WAV file (44-byte header, then the samples) of 16-bit little-endian PCM.
public func wavFile(pcm: Data, sampleRate: Int = LiveProtocol.sampleRate, channels: Int = 1) -> Data {
    func le32(_ value: Int) -> Data { Data((0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
    func le16(_ value: Int) -> Data { Data((0..<2).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
    let size = min(pcm.count, 0xFFFF_FFFF - 36)
    var file = Data("RIFF".utf8) + le32(36 + size) + Data("WAVEfmt ".utf8)
    file += le32(16) + le16(1) + le16(channels)
    file += le32(sampleRate) + le32(sampleRate * channels * 2) + le16(channels * 2) + le16(16)
    file += Data("data".utf8) + le32(size)
    return file + pcm
}
