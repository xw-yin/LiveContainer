"""Exercise actual login policies/request builders without credentials or network."""
import pathlib
import subprocess
import sys
import tempfile


def section(text, start, end):
    assert text.count(start) == 1, start
    assert end in text.split(start, 1)[1], end
    return text.split(start, 1)[1].split(end, 1)[0]


def main():
    root = pathlib.Path(sys.argv[1]).resolve()
    provider = (root / "SideStore/Core/Anisette/AnisetteProvider.swift").read_text(encoding="utf-8")
    config = (root / "SideStore/Core/Anisette/AnisetteConfigManager.swift").read_text(encoding="utf-8")
    certificate = (root / "SideStore/Core/Certificates/CertificateManager.swift").read_text(encoding="utf-8")
    auth = (root / "Dependencies/SideSign/Sources/DeveloperPortal/Authentication.swift").read_text(encoding="utf-8")
    replacements = {
        "ADI_STORAGE_SOURCE": "    nonisolated var remoteState:" + section(config, "    nonisolated var remoteState:", "    public func resolveDeviceIdentifier"),
        "ANISETTE_POLICY_SOURCE": section(provider, "// BEGIN APPLE ANISETTE LOGIN POLICY", "// END APPLE ANISETTE LOGIN POLICY"),
        "CERTIFICATE_POLICY_SOURCE": section(certificate, "// BEGIN SIGNING CERTIFICATE IDENTITY POLICY", "// END SIGNING CERTIFICATE IDENTITY POLICY"),
        "REQUEST_POLICY_SOURCE": section(auth, "// BEGIN APPLE LOGIN REQUEST POLICY", "// END APPLE LOGIN REQUEST POLICY"),
        "TWO_FACTOR_FACTORY_SOURCE": "    private func makeTwoFactorAuthRequest" + section(auth, "    private func makeTwoFactorAuthRequest", "    // Retries the original request"),
        "LOGIN_REQUEST_SOURCE": "    private func performLoginRequest" + section(auth, "    private func performLoginRequest", "    private func parsePlistOrJSON"),
        "GSA_HEADERS_SOURCE": "        let userAgent =" + section(auth, "        let userAgent =", "        headers.forEach"),
        "PHONE_REQUEST_SOURCE": "        guard let targetPhoneID =" + section(auth, "        guard let targetPhoneID =", "        if let allHeaders = request.allHTTPHeaderFields"),
    }
    fixture = pathlib.Path(__file__).with_name("AppleLoginTests.swift").read_text(encoding="utf-8")
    for marker, source in replacements.items():
        fixture = fixture.replace("// " + marker, source)
    with tempfile.TemporaryDirectory(prefix="apple-login-tests-") as directory:
        source = pathlib.Path(directory) / "Tests.swift"
        executable = pathlib.Path(directory) / "tests"
        source.write_text(fixture, encoding="utf-8")
        subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", str(source), "-o", str(executable)], check=True)
        subprocess.run([str(executable)], check=True)

    sources = root / "Dependencies/SideSign/Sources"
    manager = (sources / "Anisette/AnisetteDataManager.swift").read_text(encoding="utf-8")
    model = (sources / "Models/AnisetteData.swift").read_text(encoding="utf-8")
    remote = (sources / "Anisette/RemoteAnisetteDataProvider.swift").read_text(encoding="utf-8")
    def fragment(text, start, end):
        return start + section(text, start, end)

    pieces = {
        "MODEL": fragment(model, "public struct AnisetteData:", "    public func toRequestHeaders") + "}",
        "REMOTE": remote.split("import AnisetteKit", 1)[1].replace("URLSession.shared", "FakeTransport.shared")
                                                        .replace("URLSessionWebSocketTask", "FakeSocket"),
        "ERRORS": fragment(manager, "public enum AnisetteError:", "public final class AnisetteDataManager:"),
        "CACHE": fragment(manager, "    private struct RemoteAnisetteCacheEntry", "    public static var defaultBaseDirectory"),
        "FETCH": fragment(manager, "    public func fetchAnisetteData(", "    private func getClient("),
    }
    session = pathlib.Path(__file__).with_name("RemoteSessionTests.swift").read_text(encoding="utf-8")
    for marker, code in pieces.items():
        session = session.replace("// " + marker, code)
    with tempfile.TemporaryDirectory(prefix="remote-session-") as directory:
        source = pathlib.Path(directory) / "Session.swift"
        executable = pathlib.Path(directory) / "session"
        source.write_text(session, encoding="utf-8")
        subprocess.run(["swiftc", "-swift-version", "6", "-parse-as-library", str(source), "-o", str(executable)], check=True)
        subprocess.run([str(executable)], check=True)


if __name__ == "__main__":
    main()
