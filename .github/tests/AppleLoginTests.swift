import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// ANISETTE_POLICY_SOURCE
enum RemoteLoginFailure: Error { case storage }
typealias ALTAnisetteData = AnisetteData
final class Keychain {
    static let shared = Keychain()
    var identifier: String?
    var adiPb: String?
    var remoteADI: Data?
    var previousRemoteADI: Data?
}
actor TestConfig {
    // ADI_STORAGE_SOURCE
}
// CERTIFICATE_POLICY_SOURCE
// REQUEST_POLICY_SOURCE

struct HeaderSection { var userAgent = "fallback"; var authApp = "com.apple.gs.xcode.auth" }
struct Headers { var grandSlam = HeaderSection(); var appleAuth = HeaderSection() }
struct AnisetteData {
    var clientInfo = AppleAnisetteLoginPolicy.clientInfo
    var userAgent = AppleAnisetteLoginPolicy.userAgent
    var oneTimePassword = "test"; var machineID = "test"; var deviceID = "test"
    var localUserID = "test"; var routingInfo = "0"; var serialNumber = "test"
    var clientTime = "test"; var locale = "en_US"; var timeZone = "UTC"
}
struct TwoFactorAuthContext {
    var dsid = "test"; var idmsToken = "test"; var xcodeVersion = "26.0"
    var anisetteData = AnisetteData()
}
enum ServerError: Error { case badServerResponse(reason: String, jsonPayload: String) }
func debugLog(_ message: String) {}

final class FakeSession {
    var requests: [URLRequest] = []
    var statusCodes = [503, 200]
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        let code = statusCodes.removeFirst()
        return (Data(), HTTPURLResponse(url: request.url!, statusCode: code,
                                       httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "0"])!)
    }
}
struct Requests {
    var customHeaders = Headers()
    let session = FakeSession()
    // TWO_FACTOR_FACTORY_SOURCE
    // LOGIN_REQUEST_SOURCE
    func run(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await performLoginRequest(request)
    }
    func gsaHeaders(_ anisetteData: AnisetteData) -> [String: String] {
        let h = customHeaders
        // GSA_HEADERS_SOURCE
        return headers
    }
    func phoneRequest(phone: String, mode: String) throws -> URLRequest {
        let sanitizedPhoneID = phone
        let requestedMode = mode
        let context = TwoFactorAuthContext()
        // PHONE_REQUEST_SOURCE
        return request
    }
    func trustedDeviceRequest() -> URLRequest {
        var request = makeTwoFactorAuthRequest(url: URL(string: "https://gsa.apple.com/auth/verify/trusteddevice")!, context: TwoFactorAuthContext())
        request.setValue("123456", forHTTPHeaderField: "security-code")
        return request
    }
}

@main struct AppleLoginTests {
    static func main() async throws {
        var checks = 0
        func check(_ predicate: Bool) { precondition(predicate); checks += 1 }
        // One fixed iLoader identity regardless of server advertisement:
        // stale Mac/Android advertisements and missing client_info alike
        // resolve to the hardcoded current-Mac identity.
        for advertised in ["", "<Mac15,7> <macOS;27.0;build>", "<Pixel 7> <Android;14>",
                           "<PC> <Windows;10.0(0,0);19045> <com.apple.AuthKit/1 (com.apple.iTunes/12.12.4.1)>"] {
            let identity = AppleAnisetteLoginPolicy.identity(clientInfo: advertised, userAgent: "old")
            check(identity.clientInfo == AppleAnisetteLoginPolicy.clientInfo)
            check(identity.userAgent == AppleAnisetteLoginPolicy.userAgent)
        }
        let current = AppleAnisetteLoginPolicy.identity(clientInfo: "", userAgent: "")
        // Server switches must not change the identity fingerprint:
        // discarding the ADI blob on rotation re-provisions a new machine
        // identity and invalidates the stored Xcode token.
        check(current.cacheKey(server: URL(string: "https://a.example")!) == current.cacheKey(server: URL(string: "https://b.example")!))
        check(AppleAnisetteLoginPolicy.isLegacyIdentity("<Pixel 7> <Android;14>"))
        check(AppleAnisetteLoginPolicy.isLegacyIdentity("<PC> <Windows;6.2(0,0);9200>"))
        check(!AppleAnisetteLoginPolicy.isLegacyIdentity(current.clientInfo))
        var recovery = AppleAnisetteLoginPolicy.Recovery()
        check(!recovery.consume(hasStoredBlob: false))
        check(recovery.consume(hasStoredBlob: true))
        check(!recovery.consume(hasStoredBlob: true))

        check(SigningCertificateIdentity.preferredSerials(running: "AA", active: "BB", portal: ["aa", "bb"]) == ["AA", "BB"])
        check(SigningCertificateIdentity.preferredSerials(running: "REVOKED", active: "BB", portal: ["bb"]) == ["BB"])
        check(SigningCertificateIdentity.preferredSerials(running: "AA", active: "aa", portal: ["AA"]) == ["AA"])
        check(SigningCertificateIdentity.preferredSerials(running: "AA", active: nil, portal: []).isEmpty)
        check(!SigningCertificateIdentity.matches("", ""))
        check(!SigningCertificateIdentity.matches("AA", "BB"))

        for status in [200, 400, 401, 403, 500] {
            check(AppleLoginRequestPolicy.retryDelay(statusCode: status, attempt: 0, retryAfter: nil) == nil)
        }
        for status in [429, 503] {
            check(AppleLoginRequestPolicy.retryDelay(statusCode: status, attempt: 0, retryAfter: "0") == 0)
            check(AppleLoginRequestPolicy.retryDelay(statusCode: status, attempt: 2, retryAfter: nil) == nil)
            check(AppleLoginRequestPolicy.retryDelay(statusCode: status, attempt: 0, retryAfter: "60") == nil)
            check(AppleLoginRequestPolicy.retryDelay(statusCode: status, attempt: 0, retryAfter: "-1") == nil)
            check(AppleLoginRequestPolicy.retryDelay(statusCode: status, attempt: 0, retryAfter: "Wed, 21 Oct 2026 07:28:00 GMT") == nil)
        }
        let factory = Requests()
        let serial = AppleAnisetteLoginPolicy.serialNumber(nil)
        check(serial == "C02000000000")
        check(AppleAnisetteLoginPolicy.serialNumber("0") == serial)
        check(AppleAnisetteLoginPolicy.serialNumber("  ") == serial)
        check(AppleAnisetteLoginPolicy.serialNumber("TEST") == "TEST")
        var sample = AnisetteData()
        sample.serialNumber = serial
        let headers = factory.gsaHeaders(sample)
        check(headers["X-Apple-I-SRL-NO"] == serial)
        check(headers["X-Apple-Client-App-Name"] == "Xcode")
        check(headers["X-Apple-I-Client-Bundle-Id"] == "com.apple.dt.Xcode")
        sample.serialNumber = "TEST"
        check(factory.gsaHeaders(sample)["X-Apple-I-SRL-NO"] == "TEST")
        let id = UUID()
        let state = AppleAnisetteLoginPolicy.State(identifier: id, serial: serial, blob: Data([1]), active: false)
        let restored = try JSONDecoder().decode(AppleAnisetteLoginPolicy.State.self, from: JSONEncoder().encode(state))
        check(restored == state)
        check(restored.matchingBlob(identifier: id, serial: serial) == Data([1]))
        check(restored.matchingBlob(identifier: UUID(), serial: serial) == nil)
        check(restored.matchingBlob(identifier: id, serial: "TEST") == nil)
        check(headers["X-MMe-Client-Info"] == AppleAnisetteLoginPolicy.clientInfo)
        check(headers["User-Agent"] == AppleAnisetteLoginPolicy.userAgent)
        let config = TestConfig()
        config.anisetteIdentifier = "legacy"
        config.anisetteAdiBlob = "legacyBlob"
        try config.saveRemoteState(state)
        check(config.anisetteIdentifier == "legacy" && config.anisetteAdiBlob == "legacyBlob")
        var old = AppleAnisetteLoginPolicy.State(identifier: UUID(), serial: serial, blob: Data([2]), active: false)
        Keychain.shared.previousRemoteADI = try JSONEncoder().encode(old)
        check(config.activeRemoteState == nil)
        old.active = true
        Keychain.shared.previousRemoteADI = try JSONEncoder().encode(old)
        check(config.activeRemoteState == old && config.remoteState == state)
        check(config.anisetteIdentifier == old.identifier.uuidString)
        check(config.anisetteAdiBlob == old.blob.base64EncodedString())
        sample.deviceID = id.uuidString
        try config.activateRemoteState(for: sample)
        check(config.remoteState?.active == false)
        sample.serialNumber = serial
        try config.activateRemoteState(for: sample)
        check(config.anisetteIdentifier == id.uuidString)
        check(config.anisetteAdiBlob == state.blob.base64EncodedString())
        config.anisetteAdiBlob = "import"
        config.anisetteIdentifier = "imported"
        check(config.remoteState == nil && config.anisetteAdiBlob == "import")
        check(config.activeRemoteState == nil && Keychain.shared.previousRemoteADI == nil)
        let phone = try factory.phoneRequest(phone: "2", mode: "sms")
        check(phone.httpMethod == "PUT")
        check(phone.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try JSONSerialization.jsonObject(with: phone.httpBody!) as! [String: Any]
        check((body["phoneNumber"] as? [String: Int])?["id"] == 2)
        for request in [phone, factory.trustedDeviceRequest()] {
            check(request.value(forHTTPHeaderField: "X-Apple-Client-App-Name") == "Xcode")
            check(request.value(forHTTPHeaderField: "X-Apple-I-Client-Bundle-Id") == "com.apple.dt.Xcode")
            let executor = Requests()
            _ = try await executor.run(request)
            check(executor.session.requests.count == 2)
            for retry in executor.session.requests {
                check(retry.allHTTPHeaderFields == request.allHTTPHeaderFields)
                check(retry.httpBody == request.httpBody)
                check(retry.httpMethod == request.httpMethod)
                check(retry.url == request.url)
            }
        }
        let rejected = Requests()
        rejected.session.statusCodes = [403]
        _ = try await rejected.run(phone)
        check(rejected.session.requests.count == 1)
        print("Apple login/identity regression tests passed (\(checks) checks; no Apple authentication performed).")
    }
}
