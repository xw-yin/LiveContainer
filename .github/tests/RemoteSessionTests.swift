import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Only transport and the external AnisetteKit boundary are simulated.
func debugLog(_ message: String) {}
enum Constants {
    enum URLs {
        static let v3GetHeaders = "v3/get_headers"
        static let v3ProvisioningSession = "v3/provisioning_session"
    }
    enum Anisette {
        static let remoteRequestTimeout = 15.0, serverValidationTimeout = 3.0, remoteCacheDuration = 30.0
        static let defaultClientInfo = "default", defaultUserAgent = "default"
    }
}
extension HTTPURLResponse { var isSuccess: Bool { (200..<300).contains(statusCode) } }
enum AnisetteKit {
    enum AnisetteError: Error { case httpError(statusCode: Int, message: String) }
}
public enum AnisetteMode { case remote(server: URL) }
public struct AnisetteRequestHeaders {
    var clientInfo: String? = "fixed"
    var userAgent: String? = "agent"
    var serialNumber: String? = "0"
    func with(_ update: (inout Self) -> Void) -> Self {
        var value = self
        update(&value)
        return value
    }
}
protocol AnisetteDataProvider {}
public struct AnisetteDataResponse {
    let oneTimePassword: String
    let machineID: String
    init(from fields: [String:String]) throws {
        guard let otp = fields["otp"], let id = fields["mid"] else { throw AnisetteError.invalidAnisetteData }
        oneTimePassword = otp
        machineID = id
    }
}

// MODEL
// REMOTE
// ERRORS

final class FakeSocket: @unchecked Sendable {
    enum Message { case string(String), data(Data) }
    enum CloseCode { case normalClosure, goingAway }
    func resume() {}
    func cancel(with: CloseCode, reason: Data?) { FakeTransport.shared.closed = true }
    func send(_ message: Message) async throws {
        guard case .string(let body) = message else { fatalError() }
        FakeTransport.shared.sent.append(body)
    }
    func receive() async throws -> Message {
        let mock = FakeTransport.shared
        guard !mock.steps.isEmpty else { throw URLError(.cannotConnectToHost) }
        return .string(mock.steps.removeFirst())
    }
}

final class FakeTransport: @unchecked Sendable {
    static let shared = FakeTransport()
    var steps: [String] = []
    var sent: [String] = []
    var requests: [URLRequest] = []
    var saved: Data?
    var closed = false
    var status = 200
    var appleFailure = false
    var starts = 0
    func webSocketTask(with url: URL) -> FakeSocket {
        precondition(url.path == "/v3/provisioning_session")
        closed = false
        return FakeSocket()
    }
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        precondition(request.url?.path == "/v3/get_headers")
        requests.append(request)
        let routing = requests.count == 3 ? "43" : "42"
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(#"{"otp":"otp","mid":"machine","X-Apple-I-MD-RINFO":"\#(routing)"}"#.utf8), response)
    }
    func ready() {
        steps = [#"{"result":"GiveIdentifier"}"#, #"{"result":"GiveStartProvisioningData"}"#,
                 #"{"result":"GiveEndProvisioningData","cpim":"AQ=="}"#,
                 #"{"result":"ProvisioningSuccess","adi_pb":"Ag=="}"#]
    }
}

enum Storage { case memory(existingBlob: Data?) }
struct FakeKit {
    let provider: RemoteAnisetteDataProvider
    func getAnisetteData(identifier: UUID, storage: Storage, headers: AnisetteRequestHeaders)
        async throws -> ([String:String], Data?) {
        guard case .memory(let input) = storage else { fatalError() }
        var fresh: Data?
        let mock = FakeTransport.shared
        if input == nil {
            mock.starts += 1
            precondition(mock.steps.count == 2)
            let result = try await provider.startProvision(libDir: "", provisioningDir: "", identifier: [], spim: [1])
            if mock.appleFailure {
                throw AnisetteKit.AnisetteError.httpError(statusCode: 401, message: "Apple PTM/TK endpoint returned HTTP 401")
            }
            fresh = try await provider.endProvision(libDir: "", provisioningDir: "", identifier: [],
                                                    session: result.session, ptm: [1], tk: [2])
            precondition(mock.saved == fresh)
        }
        let result = try await provider.getAnisetteHeaders(libDir: "", provisioningDir: "", identifier: [],
                                                           adiPb: Array((fresh ?? input)!))
        return (["id": identifier.uuidString.lowercased(), "otp": result.oneTimePassword], fresh)
    }
}

final class Manager: @unchecked Sendable {
    var activeMode: AnisetteMode?
    let provisioningDir = URL(fileURLWithPath: "/tmp")
    func getClient(for mode: AnisetteMode, clientInfo: String, userAgent: String,
                   remote: RemoteAnisetteDataProvider?) async throws -> FakeKit { FakeKit(provider: remote!) }
    static func validateAndCreateAnisetteData(from fields: [String:String]) throws -> AnisetteData {
        AnisetteData(machineID: "machine", oneTimePassword: fields["otp"]!, localUserID: "lu", routingInfo: "0",
                     deviceID: fields["id"]!, serialNumber: "0", clientInfo: "fixed", userAgent: "agent",
                     clientTime: "", locale: "", timeZone: "")
    }
    // CACHE
    // FETCH
}

@main struct Tests {
    static func main() async throws {
        let mock = FakeTransport.shared
        let id = UUID()
        let manager = Manager()
        let server = URL(string: "https://test.invalid")!
        func fetch(_ blob: Data? = nil) async throws -> AnisetteData {
            try await manager.fetchAnisetteData(mode: .remote(server: server), identifier: id,
                existingAdiBlob: blob, headers: AnisetteRequestHeaders(), persist: { mock.saved = $0 }).data
        }

        do { _ = try await fetch(); fatalError() } catch is URLError {}
        precondition(mock.starts == 0 && mock.closed)
        mock.ready()
        mock.appleFailure = true
        do { _ = try await fetch(); fatalError() }
        catch RemoteLoginFailure.apple("PTM/TK", 401) {}
        precondition(mock.closed && mock.saved == nil)
        mock.ready()
        mock.appleFailure = false
        mock.status = 502
        do { _ = try await fetch(); fatalError() }
        catch AnisetteError.badServerResponse(502, _) {}
        precondition(mock.saved == Data([2]) && mock.requests.count == 1 && mock.closed)
        mock.status = 200
        let existing = try await fetch(mock.saved)
        _ = try await fetch(mock.saved)
        precondition(mock.requests.count == 2 && mock.starts == 2)
        let encoded = try JSONEncoder().encode(existing)
        let decoded = try JSONDecoder().decode(AnisetteData.self, from: encoded)
        precondition(decoded.remoteSession == nil)
        manager.clearCache()
        let synced = try await manager.resync(sim: "challenge", currentData: existing)
        precondition(existing.routingInfo == "42" && synced.routingInfo == "43")
        let body = try JSONDecoder().decode([String:String].self, from: mock.requests.last!.httpBody!)
        precondition(body["sim"] == "challenge" && body["adi_pb"] == "Ag==" && body["device_id"] == existing.deviceID)
        do { _ = try await manager.resync(sim: "challenge", currentData: decoded); fatalError() }
        catch AnisetteError.invalidAnisetteData {}
        do { _ = try await manager.resync(sim: "challenge", currentData: existing, existingAdiBlob: Data([3])); fatalError() }
        catch AnisetteError.invalidAnisetteData {}
        precondition(mock.requests.count == 3)
        print("Remote ADI session, persistence, cache and SIM resync tests passed")
    }
}
