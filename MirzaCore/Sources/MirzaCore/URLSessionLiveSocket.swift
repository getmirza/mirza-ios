#if canImport(Darwin)
import Foundation

/// The live socket over `URLSessionWebSocketTask`, with the access token as a Bearer header.
public final class URLSessionLiveSocket: NSObject, LiveSocket, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let request: URLRequest
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var opening: CheckedContinuation<Void, Error>?
    private var closeCode: Int?

    public init(url: URL, token: String, userAgent: String = MirzaConfig.userAgent) {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        self.request = request
    }

    public func open() async throws {
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        let task = session.webSocketTask(with: request)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.lock()
            self.session = session
            self.task = task
            opening = continuation
            lock.unlock()
            task.resume()
        }
    }

    private func finishOpening(_ result: Result<Void, Error>) {
        lock.lock()
        let waiting = opening
        opening = nil
        lock.unlock()
        waiting?.resume(with: result)
    }

    private func currentTask() throws -> URLSessionWebSocketTask {
        lock.lock()
        defer { lock.unlock() }
        guard let task else { throw SocketError.transport(.cut, detail: "socket not open") }
        return task
    }

    /// The error of a task, as the session logic reads it.
    private func mapped(_ error: Error?, task: URLSessionTask) -> SocketError {
        if let http = task.response as? HTTPURLResponse, http.statusCode != 101 {
            return .http(status: http.statusCode)
        }
        let code = (error as? URLError)?.code ?? .unknown
        return .transport(Failure.from(urlErrorCode: code), detail: "url error \(code.rawValue)")
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol `protocol`: String?) {
        finishOpening(.success(()))
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        lock.lock()
        self.closeCode = closeCode.rawValue
        lock.unlock()
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // Only matters while opening: after that, `receive` reports the end.
        finishOpening(.failure(mapped(error, task: task)))
    }

    public func send(text: String) async throws {
        let task = try currentTask()
        do {
            try await task.send(.string(text))
        } catch {
            throw mapped(error, task: task)
        }
    }

    public func send(binary: Data) async throws {
        let task = try currentTask()
        do {
            try await task.send(.data(binary))
        } catch {
            throw mapped(error, task: task)
        }
    }

    private func knownCloseCode(_ task: URLSessionWebSocketTask) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        if let closeCode { return closeCode }
        return task.closeCode == .invalid ? nil : task.closeCode.rawValue
    }

    public func receive() async throws -> SocketFrame? {
        let task = try currentTask()
        do {
            switch try await task.receive() {
            case .string(let text): return .text(text)
            case .data: return .binary
            @unknown default: return .binary
            }
        } catch {
            // A close ends `receive` with an error; the close code may arrive a moment later.
            for _ in 0..<5 {
                if let code = knownCloseCode(task) { return .close(code: code) }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            throw mapped(error, task: task)
        }
    }

    public func close() {
        lock.lock()
        let session = self.session
        let task = self.task
        self.session = nil
        lock.unlock()
        task?.cancel(with: .normalClosure, reason: nil)
        // The session holds its delegate (this object) until it is invalidated.
        session?.finishTasksAndInvalidate()
        finishOpening(.failure(SocketError.transport(.cut, detail: "closed while opening")))
    }
}
#endif
