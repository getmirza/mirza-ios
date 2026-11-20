import Foundation
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import MirzaCore

func json(_ raw: String) -> NSDictionary {
    (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? NSDictionary ?? [:]
}

func jwt(_ payload: String) -> String {
    "h.\(base64URL(Data(payload.utf8))).s"
}

/// Answers HTTP requests in order and remembers what was asked.
final class MockURLProtocol: URLProtocol {
    struct Asked {
        let url: String
        let method: String
        let headers: [String: String]
        let body: String
        let bodyBytes: Int

        /// The fields of a form body.
        var form: [String: String] {
            var fields: [String: String] = [:]
            for pair in body.split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                fields[String(parts[0]).removingPercentEncoding ?? ""] =
                    parts.count > 1 ? String(parts[1]).removingPercentEncoding ?? "" : ""
            }
            return fields
        }
    }

    enum Answer {
        case response(Int, String)
        case failure(URLError.Code)
    }

    private static let lock = NSLock()
    private static var answers: [Answer] = []
    private static var requests: [Asked] = []
    /// The answer to every request after the listed ones (a task that never finishes).
    private static var everAfter: Answer?

    static func reset(_ answers: [Answer], everAfter: Answer? = nil) {
        lock.lock()
        self.answers = answers
        self.everAfter = everAfter
        requests = []
        lock.unlock()
    }

    static var asked: [Asked] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    static func http(_ answers: [Answer], everAfter: Answer? = nil) -> URLSessionHTTP {
        reset(answers, everAfter: everAfter)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return URLSessionHTTP(session: URLSession(configuration: configuration))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private static func body(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }

    override func startLoading() {
        let body = MockURLProtocol.body(request)
        let asked = Asked(
            url: request.url?.absoluteString ?? "",
            method: request.httpMethod ?? "GET",
            headers: request.allHTTPHeaderFields ?? [:],
            body: String(decoding: body, as: UTF8.self),
            bodyBytes: body.count
        )
        MockURLProtocol.lock.lock()
        MockURLProtocol.requests.append(asked)
        let answer = MockURLProtocol.answers.isEmpty ? MockURLProtocol.everAfter : MockURLProtocol.answers.removeFirst()
        MockURLProtocol.lock.unlock()

        switch answer {
        case .response(let status, let body):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case nil:
            XCTFail("an unexpected request to \(asked.url)")
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
        }
    }
}

final class MemoryStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: Tokens?

    init(access: String? = nil, refresh: String = "") {
        tokens = access.map { Tokens(access: $0, refresh: refresh) }
    }

    var current: Tokens? {
        lock.lock()
        defer { lock.unlock() }
        return tokens
    }

    func load() throws -> Tokens? { current }

    func save(_ tokens: Tokens) throws {
        lock.lock()
        self.tokens = tokens
        lock.unlock()
    }

    func clear() throws {
        lock.lock()
        tokens = nil
        lock.unlock()
    }
}

/// A socket that plays a script: the test pushes what the server says and sees what was sent.
final class FakeSocket: LiveSocket, @unchecked Sendable {
    enum Sent: Equatable {
        case text(String)
        case binary(Int)
    }

    private let lock = NSLock()
    private var incoming: [Result<SocketFrame?, SocketError>] = []
    private var waiting: CheckedContinuation<Result<SocketFrame?, SocketError>, Never>?
    private var sentItems: [Sent] = []
    private var closedFlag = false

    var openError: SocketError?
    /// The socket never finishes opening.
    var openHangs = false
    /// Sends from this one on (counting from 0) fail.
    var failSendsFrom: Int?
    /// Called after each successful send, so the script can answer.
    var onSend: ((Sent, FakeSocket) -> Void)?

    var sent: [Sent] {
        lock.lock()
        defer { lock.unlock() }
        return sentItems
    }

    var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closedFlag
    }

    func push(_ frame: SocketFrame?) { deliver(.success(frame)) }
    func push(text: String) { deliver(.success(.text(text))) }
    func fail(_ error: SocketError) { deliver(.failure(error)) }

    private func deliver(_ item: Result<SocketFrame?, SocketError>) {
        lock.lock()
        if let waiting {
            self.waiting = nil
            lock.unlock()
            waiting.resume(returning: item)
        } else {
            incoming.append(item)
            lock.unlock()
        }
    }

    func open() async throws {
        if openHangs {
            while !isClosed { try? await Task.sleep(nanoseconds: 5_000_000) }
            throw SocketError.transport(.cut, detail: "closed while opening")
        }
        if let openError { throw openError }
    }

    private func record(_ item: Sent) throws {
        lock.lock()
        let index = sentItems.count
        if let failSendsFrom, index >= failSendsFrom {
            lock.unlock()
            throw SocketError.transport(.cut, detail: "broken pipe")
        }
        sentItems.append(item)
        lock.unlock()
        onSend?(item, self)
    }

    func send(text: String) async throws { try record(.text(text)) }
    func send(binary: Data) async throws { try record(.binary(binary.count)) }

    func receive() async throws -> SocketFrame? {
        let item: Result<SocketFrame?, SocketError> = await withCheckedContinuation { continuation in
            lock.lock()
            if !incoming.isEmpty {
                let item = incoming.removeFirst()
                lock.unlock()
                continuation.resume(returning: item)
            } else if closedFlag {
                lock.unlock()
                continuation.resume(returning: .success(nil))
            } else {
                waiting = continuation
                lock.unlock()
            }
        }
        return try item.get()
    }

    func close() {
        lock.lock()
        closedFlag = true
        let waiting = self.waiting
        self.waiting = nil
        lock.unlock()
        waiting?.resume(returning: .success(nil))
    }
}

/// Collects the session's events.
final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [SessionEvent] = []
    private var dictationItems: [DictationEvent] = []

    func add(_ event: SessionEvent) {
        lock.lock()
        items.append(event)
        lock.unlock()
    }

    func add(_ event: DictationEvent) {
        lock.lock()
        dictationItems.append(event)
        if case .session(let event) = event { items.append(event) }
        lock.unlock()
    }

    var all: [SessionEvent] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }

    /// The events that are not the link's own: reconnects and the one-file send.
    var recovery: [DictationEvent] {
        lock.lock()
        defer { lock.unlock() }
        return dictationItems.filter {
            if case .session = $0 { return false }
            return true
        }
    }
}

/// Hands out the sockets of a dictation in order; when they run out, a socket that cannot open.
final class Sockets: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [FakeSocket]
    private(set) var made = 0

    init(_ sockets: [FakeSocket]) {
        waiting = sockets
    }

    static func offline() -> FakeSocket {
        let socket = FakeSocket()
        socket.openError = .transport(.noInternet, detail: "url error -1009")
        return socket
    }

    func next() -> Result<LiveSocket, Failure> {
        lock.lock()
        defer { lock.unlock() }
        made += 1
        return .success(waiting.isEmpty ? Sockets.offline() : waiting.removeFirst())
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return made
    }
}
