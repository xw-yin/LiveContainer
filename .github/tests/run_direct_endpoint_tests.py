"""Exercise production address ordering and port retry without connecting to a device."""
from pathlib import Path
import subprocess
import sys
import tempfile

src = (Path(sys.argv[1]) / "Dependencies/minimuxer/Sources/Services/DeviceConnectionManager.swift").read_text()
tunnels = src[src.index("    static func resolveCandidateTunnels"):src.index("    static func resolveCandidatePeers")]
config = (Path(sys.argv[1]) / "SideStore/Views/Settings/Advanced/Connection/ConnectionConfig.swift").read_text()
formatters = config[config.index("    var formattedTunnelIface"):config.index("extension UserDefaults")]
order = src[src.index("    static func wifiDirectCandidates"):src.index("    private func resolveLocalVPNTunnel")]
probe = src[src.index("    private func firstReachable"):src.index("    @discardableResult", src.index("    private func firstReachable"))]
retry = src[src.index("    private var failedDirectPeers"):src.index("    private let lock")]
impl = (Path(sys.argv[1]) / "Dependencies/minimuxer/Sources/MinimuxerImpl.swift").read_text()
fetch = impl[impl.index("    func fetchUDID()"):impl.index("    private func fetchUDIDOnce")]
bonjour = (Path(sys.argv[1]) / "SideStore/Core/Bonjour/BonjourDiscoveryManager.swift").read_text()
selection = bonjour[bonjour.index("                let preferred = isPreferredCandidate"):bonjour.index("                let exactMatch = matched.first")]
fixture = """
import Foundation
struct Config {
    var tunnelIfaceIp, tunnelPeerIp, tunnelIfaceSubnetMask, tunnelPeerSubnetMask: String?
    var useLocalVPN = true, wifiDirectEnabled = true, tunnelPeerReachable = false
""" + formatters + """
struct V4 { let host: String; let mask = "255.255.255.0" }
typealias IPv4Info = V4
struct Addresses { let v4: [V4]; let v6: [String] }
class NetInfo: Hashable {
    let name: String, isUp: Bool, isPointToPoint: Bool, interfaceAddresses: Addresses
    init(_ name: String, _ v4: [String], _ v6: [String] = [], up: Bool = true, p2p: Bool = false) {
        self.name = name
        self.isUp = up
        self.isPointToPoint = p2p
        self.interfaceAddresses = Addresses(v4: v4.map { V4(host: $0) }, v6: v6)
    }
    static func == (a: NetInfo, b: NetInfo) -> Bool { a === b }
    func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(self)) }
}
final class TunnelNetInfo: NetInfo {
    enum Kind { case utun, other }
    var tunnelType: Kind { name.hasPrefix("utun") ? .utun : .other }
}
func debugLog(_ line: String) {}
struct DirectCandidate: Equatable, Sendable { let ip: String; let iface: String }
final class LockdowndFakeUsbmuxd { var port: UInt16 = 0; func stop() {} }
enum LockdowndDirect { static func classify(_ err: Int32) -> String { "" }; static func probe(sourceV4: String, timeoutMs: Int) -> Int32 { 0 } }
struct ServicePort { let protocolType: Int; let port: UInt16 }
enum NetworkUtils {
    static func testTCP(ip: String, port: UInt16, timeoutMs: Int) -> Bool {
        ip == "fe80::42%en0" && port == 55555
    }
}
func select(_ matched: [String], requirePreferredCandidate: Bool, result: inout String?) {
    let isPreferredCandidate: ((String) -> Bool)? = { $0 == "lo0" }
""" + selection + """
    result = preferred ?? matched.first
}
enum MinimuxerError: Error { case notReachable(String), invalid }
enum Mode { case wifiDirect }
extension Int { static let rppairing = 1 }
class Harness {
    var hasActiveTransportBatch = false
    var effectivePeerIp: String? = "wifi"
    var effectivePeerIsWifiDirect = true
    var connectionManager: Harness { self }
    var network: Harness { self }
    var endpoint: Harness { self }
    var attempts = [String]()
    func ip() async throws -> String { effectivePeerIp! }
    func getPreferredConnectionMode() -> Mode { .wifiDirect }
    func refreshEndpoint() async {
        effectivePeerIp = eligibleDirectPeers(["wifi", "link"]).first ?? "vpn"
        effectivePeerIsWifiDirect = effectivePeerIp != "vpn"
    }
    func fetchUDIDOnce() async throws(MinimuxerError) -> String {
        attempts.append(effectivePeerIp!)
        if effectivePeerIp == "invalid" { throw .invalid }
        guard effectivePeerIp == "vpn" else { throw .notReachable("reset") }
        return "verified"
    }
""" + retry + fetch + """
    var gateway: Harness { self }
    var connectionConfigCache: Harness? { self }
    var pairingFileType = 1, servicePort: UInt16 = 49152, deviceProbeTimeout = 250, retries = 0
    func setPort(_ port: UInt16, for proto: Int) { servicePort = port }
    func resolveServicePort(_ current: ServicePort) async -> ServicePort {
        retries += 1
        return ServicePort(protocolType: current.protocolType, port: 55555)
    }
""" + tunnels + order + probe + """
    func run() async {
        var selected: String?
        select(["en0"], requirePreferredCandidate: true, result: &selected)
        precondition(selected == nil)
        select(["en0", "lo0"], requirePreferredCandidate: true, result: &selected)
        precondition(selected == "lo0")
        let id = try? await fetchUDID()
        precondition(id == "verified" && attempts == ["wifi", "link", "vpn"])
        effectivePeerIp = "invalid"
        effectivePeerIsWifiDirect = true
        _ = try? await fetchUDID()
        precondition(attempts.count == 4 && failedDirectPeers["invalid"] == nil)
        let ips = Self.wifiDirectCandidates(from: [
            NetInfo("en0", ["192.0.2.1", "192.0.2.1"], ["fe80::42"]),
            NetInfo("bridge100", ["192.0.2.2"]), NetInfo("en1", ["192.0.2.3"]),
            NetInfo("en4", ["169.254.1.1"]), NetInfo("utun0", ["192.0.2.4"]), NetInfo("en2", ["192.0.2.5"], up: false),
            TunnelNetInfo("en3", ["192.0.2.6"]), NetInfo("ap1", ["192.0.2.7"]),
            NetInfo("en5", ["192.0.2.8"], p2p: true), NetInfo("lo0", ["127.0.0.1"])
        ])
        precondition(ips == ["192.0.2.1", "fe80::42%en0", "192.0.2.2", "192.0.2.3", "169.254.1.1"])
        let dual = TunnelNetInfo("utun1", ["198.19.0.1"], ["fd00::2"])
        let tunnels = Self.resolveCandidateTunnels(from: [
            dual, TunnelNetInfo("utun0", ["192.0.2.2"]), TunnelNetInfo("utun2", [], ["fd00::1"]),
            TunnelNetInfo("ipsec0", ["192.0.2.3"]), TunnelNetInfo("utun3", ["192.0.2.4"], up: false)
        ])
        precondition(tunnels.map { $0.name } == ["utun0", "utun1"])
        let only6 = Self.wifiDirectCandidates(from: [NetInfo("en0", [], ["fe80::42"])])
        func offline(_ addresses: [String]) -> DirectDisplay {
            DirectDisplay(candidates: addresses, peer: nil, viaDirect: false, tunnel: nil,
                          peerMask: nil, overrideReachable: false)
        }
        let down = offline(ips)
        precondition(down.host == "192.0.2.1" && down.peer == nil && down != offline(only6))
        var config = Config(tunnelIfaceIp: offline(only6).host)
        precondition(config.formattedTunnelPeer == "fe80::42%en0" && config.tunnelPeerIp == nil)
        config.wifiDirectEnabled = false
        precondition(config.formattedTunnelPeer == nil)
        config.wifiDirectEnabled = true
        config.tunnelIfaceIp = offline([]).host
        precondition(config.formattedTunnelPeer == nil && config.formattedTunnelIface == nil)
        let vpn = DirectDisplay(candidates: ips, peer: "10.7.0.1", viaDirect: false,
                                tunnel: dual.interfaceAddresses.v4.first, peerMask: "255.255.255.255", overrideReachable: false)
        precondition(vpn.host == "198.19.0.1" && vpn.peer == "10.7.0.1" && vpn.mask != nil)
        let empty = await firstReachable([])
        precondition(empty == nil && retries == 0)
        let unavailable = await firstReachable(["192.0.2.1"])
        precondition(unavailable == nil && retries == 1 && servicePort == 49152)
        let found = await firstReachable(ips)
        precondition(found == "fe80::42%en0" && retries == 2 && servicePort == 55555)
        let cached = await firstReachable(ips)
        precondition(cached == found && retries == 2)
    }
}
await Harness().run()
"""
with tempfile.TemporaryDirectory() as path:
    main = Path(path) / "main.swift"
    main.write_text(fixture)
    subprocess.run(["swift", str(main)], check=True)
