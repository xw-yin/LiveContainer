import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// ANISETTE_POLICY_SOURCE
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
        // Device->Apple provisioning throttles must stop server rotation:
        // SPIM/PTM never reach the Anisette server.
        check(AppleAnisetteLoginPolicy.isAppleProvisioningThrottle("HTTP error (503): Apple SPIM endpoint returned HTTP 503"))
        check(AppleAnisetteLoginPolicy.isAppleProvisioningThrottle("HTTP error (401): Apple PTM/TK endpoint returned HTTP 401"))
        check(!AppleAnisetteLoginPolicy.isAppleProvisioningThrottle("请求超时。"))
        // A dead server's own bad response must keep rotating to the next
        // candidate; only Apple provisioning throttles stop the loop.
        check(!AppleAnisetteLoginPolicy.isAppleProvisioningThrottle("服务器发出错误的响应。"))
        check(!AppleAnisetteLoginPolicy.isAppleProvisioningThrottle("Anisette server returned HTTP status 502: "))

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
        let headers = factory.gsaHeaders(AnisetteData())
        check(headers["X-MMe-Client-Info"] == AppleAnisetteLoginPolicy.clientInfo)
        check(headers["User-Agent"] == AppleAnisetteLoginPolicy.userAgent)
        let phone = try factory.phoneRequest(phone: "2", mode: "sms")
        check(phone.httpMethod == "PUT")
        check(phone.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try JSONSerialization.jsonObject(with: phone.httpBody!) as! [String: Any]
        check((body["phoneNumber"] as? [String: Int])?["id"] == 2)
        for request in [phone, factory.trustedDeviceRequest()] {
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
