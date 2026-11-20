import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Sign-in with the Mirza account: OAuth authorization code with PKCE (RFC 7636, S256) at
/// the sign-in server, the same flow as the Android keyboard, and renewal with the refresh token.

public struct AuthConfig: Equatable, Sendable {
    public var ussoBase: String
    public var clientId: String
    public var redirectURI: String
    public var scopes: String

    public init(
        ussoBase: String = MirzaConfig.ussoBase,
        clientId: String = MirzaConfig.clientId,
        redirectURI: String = MirzaConfig.redirectURI,
        scopes: String = MirzaConfig.scopes
    ) {
        self.ussoBase = ussoBase
        self.clientId = clientId
        self.redirectURI = redirectURI
        self.scopes = scopes
    }

    private var base: String {
        var base = ussoBase
        while base.hasSuffix("/") { base.removeLast() }
        return base
    }

    var authorizeURL: String { base + "/oauth/authorize" }
    var tokenURL: String { base + "/oauth/token" }
}

public struct Tokens: Equatable, Sendable, Codable, CustomStringConvertible, CustomDebugStringConvertible {
    public var access: String
    public var refresh: String

    public init(access: String, refresh: String = "") {
        self.access = access
        self.refresh = refresh
    }

    // Tokens never reach a log through printing.
    public var description: String { "Tokens(..)" }
    public var debugDescription: String { "Tokens(..)" }

    /// Reads tokens from the OAuth answer (`access_token`, `refresh_token`) or the older
    /// shape (`tokens.access`, `tokens.refresh`).
    public static func parse(_ raw: Data) -> Tokens? {
        guard let root = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else { return nil }
        if let access = root["access_token"] as? String, !access.isEmpty {
            return Tokens(access: access, refresh: root["refresh_token"] as? String ?? "")
        }
        guard let tokens = root["tokens"] as? [String: Any],
              let access = tokens["access"] as? String, !access.isEmpty
        else { return nil }
        return Tokens(access: access, refresh: tokens["refresh"] as? String ?? "")
    }
}

func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

func base64URLDecode(_ text: String) -> Data? {
    var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while base64.hasSuffix("=") { base64.removeLast() }
    base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
    return Data(base64Encoded: base64)
}

public enum Pkce {
    private static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    /// 32 random bytes, URL-safe base64 without padding (43 characters).
    public static func generateVerifier() -> String { base64URL(randomBytes(32)) }

    /// 24 random bytes, URL-safe base64 (the sign-in server wants at least 16 characters).
    public static func generateState() -> String { base64URL(randomBytes(24)) }

    /// SHA-256 of the verifier, URL-safe base64 without padding.
    public static func challenge(for verifier: String) -> String {
        base64URL(sha256(Data(verifier.utf8)))
    }
}

func sha256(_ data: Data) -> Data {
    #if canImport(CryptoKit)
    return Data(SHA256.hash(data: data))
    #else
    return portableSHA256(data)
    #endif
}

/// SHA-256 (FIPS 180-4) for systems without CryptoKit: only the Linux test run uses it.
func portableSHA256(_ data: Data) -> Data {
    let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]
    var h: [UInt32] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ]
    var message = [UInt8](data)
    let bitLength = UInt64(message.count) * 8
    message.append(0x80)
    while message.count % 64 != 56 { message.append(0) }
    message.append(contentsOf: (0..<8).map { UInt8(truncatingIfNeeded: bitLength >> UInt64(56 - 8 * $0)) })

    func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
    for chunk in stride(from: 0, to: message.count, by: 64) {
        var w = [UInt32](repeating: 0, count: 64)
        for i in 0..<16 {
            let j = chunk + i * 4
            w[i] = UInt32(message[j]) << 24 | UInt32(message[j + 1]) << 16 | UInt32(message[j + 2]) << 8 | UInt32(message[j + 3])
        }
        for i in 16..<64 {
            let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
            let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
            w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
        }
        var v = h
        for i in 0..<64 {
            let s1 = rotr(v[4], 6) ^ rotr(v[4], 11) ^ rotr(v[4], 25)
            let ch = (v[4] & v[5]) ^ (~v[4] & v[6])
            let t1 = v[7] &+ s1 &+ ch &+ k[i] &+ w[i]
            let s0 = rotr(v[0], 2) ^ rotr(v[0], 13) ^ rotr(v[0], 22)
            let maj = (v[0] & v[1]) ^ (v[0] & v[2]) ^ (v[1] & v[2])
            let t2 = s0 &+ maj
            v = [t1 &+ t2, v[0], v[1], v[2], v[3] &+ t1, v[4], v[5], v[6]]
        }
        for i in 0..<8 { h[i] = h[i] &+ v[i] }
    }
    return Data(h.flatMap { word in (0..<4).map { UInt8(truncatingIfNeeded: word >> UInt32(24 - 8 * $0)) } })
}

/// A sign-in that has been started: kept until the sign-in page comes back.
public struct PendingSignIn: Equatable, Sendable {
    public let verifier: String
    public let state: String
    public let url: URL
}

public enum AuthError: Error, Equatable, Sendable {
    /// No answer from the sign-in server.
    case network(failure: Failure, detail: String)
    /// The server said no. `messageFa` is its Persian message when it has one for users.
    case refused(messageFa: String?)
    /// The sign-in page came back for another sign-in, or too late.
    case expired
    /// The sign-in page came back without a code.
    case noCode
    case badResponse

    public var userMessage: String {
        switch self {
        case .network(let failure, _): return failure.signInMessage
        case .refused(let message?): return message
        case .refused: return "ورود انجام نشد؛ دوباره امتحان کنید."
        case .expired: return "ورود منقضی شد؛ دوباره امتحان کنید."
        case .noCode: return "کد ورود نرسید؛ دوباره امتحان کنید."
        case .badResponse: return "پاسخ ورود معتبر نبود؛ دوباره امتحان کنید."
        }
    }

    /// Stable name for the event log.
    public var code: String {
        switch self {
        case .network: return "network"
        case .refused: return "refused"
        case .expired: return "expired"
        case .noCode: return "no_code"
        case .badResponse: return "bad_response"
        }
    }
}

/// Where the tokens are kept (the Keychain in the app).
public protocol TokenStore: Sendable {
    func load() throws -> Tokens?
    func save(_ tokens: Tokens) throws
    func clear() throws
}

public enum TokenError: Error, Equatable, Sendable {
    /// There is no usable sign-in: the user must sign in again. The store is cleared.
    case signedOut
    /// The renewal did not get through; the sign-in is kept and a later try may work.
    case transient(failure: Failure, detail: String)

    public var failure: Failure {
        switch self {
        case .signedOut: return .signedOut
        case .transient(let failure, _): return failure
        }
    }
}

public enum Auth {
    /// An access token is renewed when it has less than this left.
    public static let refreshMarginSeconds = 60

    /// Step 1: the address of the sign-in page, with a fresh verifier and state.
    public static func beginSignIn(config: AuthConfig = AuthConfig()) -> PendingSignIn? {
        beginSignIn(config: config, verifier: Pkce.generateVerifier(), state: Pkce.generateState())
    }

    static func beginSignIn(config: AuthConfig, verifier: String, state: String) -> PendingSignIn? {
        guard var components = URLComponents(string: config.authorizeURL) else { return nil }
        let query = [
            ("response_type", "code"),
            ("client_id", config.clientId),
            ("redirect_uri", config.redirectURI),
            ("scope", config.scopes),
            ("code_challenge", Pkce.challenge(for: verifier)),
            ("code_challenge_method", "S256"),
            ("state", state),
        ]
        // The same strict escaping as a form: `:` and `/` of the redirect address are escaped too.
        components.percentEncodedQuery = String(decoding: formBody(query), as: UTF8.self)
        guard let url = components.url else { return nil }
        return PendingSignIn(verifier: verifier, state: state, url: url)
    }

    /// Step 2: the code from the address the sign-in page came back to.
    public static func code(fromCallback url: URL, pending: PendingSignIn) -> Result<String, AuthError> {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if value("error") != nil {
            return .failure(.refused(messageFa: serverText(value("error_description"))))
        }
        guard !pending.state.isEmpty, value("state") == pending.state else { return .failure(.expired) }
        guard let code = value("code"), !code.isEmpty else { return .failure(.noCode) }
        return .success(code)
    }

    /// Step 3: the code and the verifier become tokens.
    public static func exchangeCode(
        http: HTTPClient,
        config: AuthConfig = AuthConfig(),
        code: String,
        verifier: String
    ) async -> Result<Tokens, AuthError> {
        let fields = [
            ("grant_type", "authorization_code"),
            ("client_id", config.clientId),
            ("code", code),
            ("redirect_uri", config.redirectURI),
            ("code_verifier", verifier),
        ]
        guard let request = formRequest(url: config.tokenURL, fields: fields) else { return .failure(.badResponse) }
        let response: HTTPResponse
        do {
            response = try await http.send(request)
        } catch {
            let error = error as? HTTPError ?? HTTPError(failure: .unknown, detail: "unexpected")
            return .failure(.network(failure: error.failure, detail: error.detail))
        }
        if response.status >= 500 {
            return .failure(.network(failure: .from(httpStatus: response.status), detail: "token status \(response.status)"))
        }
        guard response.isSuccess else { return .failure(.refused(messageFa: errorMessageFa(response.body))) }
        guard let tokens = Tokens.parse(response.body) else { return .failure(.badResponse) }
        return .success(tokens)
    }

    /// The payload of a JWT, unverified (the server verifies; the app only reads `exp` and a name).
    public static func jwtPayload(_ token: String) -> [String: Any]? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count > 1, let data = base64URLDecode(String(parts[1])) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// The `exp` claim in epoch seconds.
    public static func jwtExpiry(_ token: String) -> Int? {
        guard let exp = jwtPayload(token)?["exp"] as? Int, exp > 0 else { return nil }
        return exp
    }

    /// A label for the signed-in account: name, user name, phone, email or account id.
    public static func displayName(_ token: String) -> String? {
        guard let payload = jwtPayload(token) else { return nil }
        for key in ["name", "preferred_username", "phone_number", "email", "sub"] {
            if let value = (payload[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return nil
    }

    /// An access token good for at least a minute, renewed with the refresh token when needed.
    ///
    /// Only a clear refusal by the sign-in server (400, 401, 403) signs the user out.
    /// Network trouble never does.
    public static func validAccessToken(
        http: HTTPClient,
        config: AuthConfig = AuthConfig(),
        store: TokenStore,
        now: Int = Int(Date().timeIntervalSince1970)
    ) async -> Result<String, TokenError> {
        let saved: Tokens?
        do {
            saved = try store.load()
        } catch {
            return .failure(.transient(failure: .unknown, detail: "token store"))
        }
        guard let tokens = saved else { return .failure(.signedOut) }
        if let exp = jwtExpiry(tokens.access), exp > now + refreshMarginSeconds {
            return .success(tokens.access)
        }
        if tokens.refresh.isEmpty {
            try? store.clear()
            return .failure(.signedOut)
        }
        let fields = [
            ("grant_type", "refresh_token"),
            ("client_id", config.clientId),
            ("refresh_token", tokens.refresh),
        ]
        guard let request = formRequest(url: config.tokenURL, fields: fields) else {
            return .failure(.transient(failure: .unknown, detail: "token address"))
        }
        let response: HTTPResponse
        do {
            response = try await http.send(request)
        } catch {
            let error = error as? HTTPError ?? HTTPError(failure: .unknown, detail: "unexpected")
            return .failure(.transient(failure: error.failure, detail: error.detail))
        }
        if [400, 401, 403].contains(response.status) {
            try? store.clear()
            return .failure(.signedOut)
        }
        guard response.isSuccess else {
            return .failure(.transient(failure: .from(httpStatus: response.status), detail: "token status \(response.status)"))
        }
        guard var renewed = Tokens.parse(response.body) else {
            return .failure(.transient(failure: .serverDown, detail: "token answer without an access token"))
        }
        if renewed.refresh.isEmpty { renewed.refresh = tokens.refresh }
        // A keychain that cannot be written must not stop this dictation: the token is valid.
        try? store.save(renewed)
        return .success(renewed.access)
    }
}
