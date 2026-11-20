import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import MirzaCore

final class AuthTests: XCTestCase {
    private let config = AuthConfig(
        ussoBase: "https://sso.example/api/sso/v1/",
        clientId: "client",
        redirectURI: "app.example:/oauth",
        scopes: "openid profile"
    )
    private let now = 1_700_000_000

    private func tokenExpiring(in seconds: Int) -> String {
        jwt(#"{"exp":\#(now + seconds)}"#)
    }

    // MARK: PKCE and the sign-in page

    func testTheChallengeIsTheRFCExample() {
        // RFC 7636, appendix B.
        XCTAssertEqual(
            Pkce.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        )
    }

    func testThePortableHashMatchesKnownAnswers() {
        func hex(_ text: String) -> String { portableSHA256(Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
        XCTAssertEqual(hex(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(
            hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
            "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
        )
        XCTAssertEqual(sha256(Data("abc".utf8)), portableSHA256(Data("abc".utf8)))
    }

    func testVerifierAndStateAreFreshAndURLSafe() {
        let verifier = Pkce.generateVerifier()
        XCTAssertEqual(verifier.count, 43)
        XCTAssertNotEqual(verifier, Pkce.generateVerifier())
        XCTAssertGreaterThanOrEqual(Pkce.generateState().count, 16)
        XCTAssertNil(verifier.rangeOfCharacter(from: CharacterSet(charactersIn: "+/=")))
    }

    func testTheSignInPageAddressHasEveryField() throws {
        let pending = try XCTUnwrap(Auth.beginSignIn(config: config, verifier: "verifier-1", state: "state-1"))
        let components = try XCTUnwrap(URLComponents(url: pending.url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.host, "sso.example")
        XCTAssertEqual(components.path, "/api/sso/v1/oauth/authorize")
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] { query[item.name] = item.value }
        XCTAssertEqual(query, [
            "response_type": "code",
            "client_id": "client",
            "redirect_uri": "app.example:/oauth",
            "scope": "openid profile",
            "code_challenge": Pkce.challenge(for: "verifier-1"),
            "code_challenge_method": "S256",
            "state": "state-1",
        ])
        XCTAssertTrue(pending.url.absoluteString.contains("scope=openid%20profile"))
    }

    func testTheRealSignInPageIsMirzas() throws {
        let pending = try XCTUnwrap(Auth.beginSignIn())
        let address = pending.url.absoluteString
        XCTAssertTrue(address.hasPrefix("https://sso.getmirza.ir/api/sso/v1/oauth/authorize?response_type=code&client_id=mirza-keyboard&"))
        XCTAssertTrue(address.contains("scope=openid%20profile%20read%20write"))
        let items = URLComponents(string: address)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "redirect_uri" }?.value, "app.getmirza.keyboard:/oauth")
    }

    func testTheCallbackGivesTheCodeOnlyForThisSignIn() throws {
        let pending = try XCTUnwrap(Auth.beginSignIn(config: config, verifier: "v", state: "state-1"))
        func code(_ address: String) -> Result<String, AuthError> {
            Auth.code(fromCallback: URL(string: address)!, pending: pending)
        }
        XCTAssertEqual(code("app.example:/oauth?code=abc&state=state-1"), .success("abc"))
        XCTAssertEqual(code("app.example:/oauth?code=abc&state=other"), .failure(.expired))
        XCTAssertEqual(code("app.example:/oauth?code=abc"), .failure(.expired))
        XCTAssertEqual(code("app.example:/oauth?state=state-1"), .failure(.noCode))
        XCTAssertEqual(code("app.example:/oauth?error=access_denied&error_description=Denied"), .failure(.refused(messageFa: nil)))
        XCTAssertEqual(AuthError.refused(messageFa: nil).userMessage, "ورود انجام نشد؛ دوباره امتحان کنید.")
    }

    // MARK: code for tokens

    func testTheCodeIsExchangedWithTheVerifier() async {
        let http = MockURLProtocol.http([.response(200, #"{"access_token":"a","refresh_token":"r","token_type":"Bearer"}"#)])
        let result = await Auth.exchangeCode(http: http, config: config, code: "code-1", verifier: "verifier-1")
        XCTAssertEqual(result, .success(Tokens(access: "a", refresh: "r")))
        let asked = MockURLProtocol.asked[0]
        XCTAssertEqual(asked.url, "https://sso.example/api/sso/v1/oauth/token")
        XCTAssertEqual(asked.method, "POST")
        XCTAssertEqual(asked.form, [
            "grant_type": "authorization_code",
            "client_id": "client",
            "code": "code-1",
            "redirect_uri": "app.example:/oauth",
            "code_verifier": "verifier-1",
        ])
    }

    func testARefusedExchangeCarriesThePersianMessage() async {
        var http = MockURLProtocol.http([.response(400, #"{"message":{"en":"Bad code","fa":"کد ورود پذیرفته نشد."},"error_code":"invalid_grant"}"#)])
        var result = await Auth.exchangeCode(http: http, config: config, code: "c", verifier: "v")
        XCTAssertEqual(result, .failure(.refused(messageFa: "کد ورود پذیرفته نشد.")))

        http = MockURLProtocol.http([.response(400, #"{"error":"invalid_grant","detail":"Invalid code"}"#)])
        result = await Auth.exchangeCode(http: http, config: config, code: "c", verifier: "v")
        XCTAssertEqual(result, .failure(.refused(messageFa: nil)))
    }

    func testExchangeTroubleIsNamed() async {
        var http = MockURLProtocol.http([.failure(.notConnectedToInternet)])
        var result = await Auth.exchangeCode(http: http, config: config, code: "c", verifier: "v")
        guard case .failure(let offline) = result else { return XCTFail("no failure") }
        XCTAssertEqual(offline.userMessage, "ورود انجام نشد. اینترنت وصل نیست؛ وقتی وصل شد دوباره امتحان کنید.")
        XCTAssertEqual(offline.code, "network")

        http = MockURLProtocol.http([.response(503, "")])
        result = await Auth.exchangeCode(http: http, config: config, code: "c", verifier: "v")
        XCTAssertEqual(result, .failure(.network(failure: .serverDown, detail: "token status 503")))

        http = MockURLProtocol.http([.response(200, "<html>")])
        result = await Auth.exchangeCode(http: http, config: config, code: "c", verifier: "v")
        XCTAssertEqual(result, .failure(.badResponse))
    }

    // MARK: reading tokens

    func testOnlyPlainPersianServerTextIsShown() {
        XCTAssertEqual(serverText(" ورود رد شد. "), "ورود رد شد.")
        XCTAssertNil(serverText("Invalid client_id"))
        XCTAssertNil(serverText("خطای سرور (۴۰۳)"))
        XCTAssertNil(serverText(""))
        XCTAssertNil(serverText(nil))
    }

    func testReadsBothTokenShapes() {
        XCTAssertEqual(Tokens.parse(Data(#"{"tokens":{"access":"a","refresh":"r"}}"#.utf8)), Tokens(access: "a", refresh: "r"))
        XCTAssertEqual(Tokens.parse(Data(#"{"access_token":"a"}"#.utf8)), Tokens(access: "a", refresh: ""))
        XCTAssertNil(Tokens.parse(Data(#"{"detail":"no"}"#.utf8)))
        XCTAssertNil(Tokens.parse(Data("<html>".utf8)))
    }

    func testReadsExpiryAndANameFromTheToken() {
        let token = jwt(#"{"exp":1800000000,"sub":"u_1","name":" مهسا ","email":"m@example.com"}"#)
        XCTAssertEqual(Auth.jwtExpiry(token), 1_800_000_000)
        XCTAssertEqual(Auth.displayName(token), "مهسا")
        // name, then user name, phone, email, account id.
        XCTAssertEqual(Auth.displayName(jwt(#"{"sub":"u_1","email":"m@example.com","preferred_username":"mahsa"}"#)), "mahsa")
        XCTAssertEqual(Auth.displayName(jwt(#"{"sub":"u_1","phone_number":"+98912","email":"m@example.com"}"#)), "+98912")
        XCTAssertEqual(Auth.displayName(jwt(#"{"sub":"u_1","email":"m@example.com","name":"  "}"#)), "m@example.com")
        XCTAssertEqual(Auth.displayName(jwt(#"{"sub":"u_1"}"#)), "u_1")
        XCTAssertNil(Auth.displayName(jwt("{}")))
        XCTAssertNil(Auth.jwtExpiry("not-a-token"))
    }

    func testTokensDoNotPrint() {
        let tokens = Tokens(access: "secret-a", refresh: "secret-r")
        XCTAssertEqual("\(tokens)", "Tokens(..)")
        XCTAssertEqual(String(reflecting: tokens), "Tokens(..)")
    }

    // MARK: renewal

    func testAFreshTokenIsUsedWithoutARequest() async {
        let access = tokenExpiring(in: 600)
        let store = MemoryStore(access: access, refresh: "r")
        let http = MockURLProtocol.http([])
        let result = await Auth.validAccessToken(http: http, config: config, store: store, now: now)
        XCTAssertEqual(result, .success(access))
        XCTAssertEqual(MockURLProtocol.asked.count, 0)
    }

    func testATokenAboutToExpireIsRenewedAndSaved() async {
        let store = MemoryStore(access: tokenExpiring(in: 30), refresh: "r-old")
        let renewed = tokenExpiring(in: 3600)
        let http = MockURLProtocol.http([.response(200, #"{"access_token":"\#(renewed)"}"#)])
        let result = await Auth.validAccessToken(http: http, config: config, store: store, now: now)
        XCTAssertEqual(result, .success(renewed))
        // The server sent no new refresh token: the old one is kept.
        XCTAssertEqual(store.current, Tokens(access: renewed, refresh: "r-old"))
        let asked = MockURLProtocol.asked[0]
        XCTAssertEqual(asked.url, "https://sso.example/api/sso/v1/oauth/token")
        XCTAssertEqual(asked.form, ["grant_type": "refresh_token", "client_id": "client", "refresh_token": "r-old"])
    }

    func testARefusedRenewalSignsOut() async {
        for status in [400, 401, 403] {
            let store = MemoryStore(access: tokenExpiring(in: -10), refresh: "r")
            let http = MockURLProtocol.http([.response(status, #"{"error":"invalid_grant"}"#)])
            let result = await Auth.validAccessToken(http: http, config: config, store: store, now: now)
            XCTAssertEqual(result, .failure(.signedOut))
            XCTAssertNil(store.current)
        }
    }

    func testNetworkTroubleKeepsTheSignIn() async {
        let store = MemoryStore(access: tokenExpiring(in: -10), refresh: "r")
        var http = MockURLProtocol.http([.failure(.notConnectedToInternet)])
        var result = await Auth.validAccessToken(http: http, config: config, store: store, now: now)
        guard case .failure(.transient(failure: .noInternet, _)) = result else { return XCTFail("\(result)") }

        http = MockURLProtocol.http([.response(503, "")])
        result = await Auth.validAccessToken(http: http, config: config, store: store, now: now)
        XCTAssertEqual(result, .failure(.transient(failure: .serverDown, detail: "token status 503")))
        XCTAssertNotNil(store.current)
    }

    func testNoTokensOrNoRefreshTokenMeansSignedOut() async {
        let http = MockURLProtocol.http([])
        var result = await Auth.validAccessToken(http: http, config: config, store: MemoryStore(), now: now)
        XCTAssertEqual(result, .failure(.signedOut))
        let noRefresh = MemoryStore(access: tokenExpiring(in: -10))
        result = await Auth.validAccessToken(http: http, config: config, store: noRefresh, now: now)
        XCTAssertEqual(result, .failure(.signedOut))
        XCTAssertNil(noRefresh.current)
    }
}
