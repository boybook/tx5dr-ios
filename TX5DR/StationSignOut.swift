import StationKit
import WebKit

/// A pending local sign-out blocks both page restoration and automatic login.
/// The editor is presented only after the station's pages have closed.
@MainActor
enum StationSignOut {
    private static func marker(_ id: UUID) -> URL {
        URL.applicationSupportDirectory.appending(path: "sign-out-\(id.uuidString)")
    }

    static func pending(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: marker(id).path)
    }

    static func begin(_ id: UUID) throws {
        try Data().write(to: marker(id), options: .atomic)
        try CredentialVault.store(nil, for: id)
    }

    static func finish(_ id: UUID) throws {
        if pending(id) { try FileManager.default.removeItem(at: marker(id)) }
    }

    static func clear(_ profile: StationProfile) async throws {
        try begin(profile.id)
        // Load only a local blank document. No connection, certificate or remote script
        // is needed to access the saved station's loopback origin.
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: profile.id)
        let view = WKWebView(frame: .zero, configuration: configuration)
        let origin = "http://127.0.0.1:\(profile.gatewayPort)"
        view.loadHTMLString("<!doctype html><title>Sign out</title>", baseURL: URL(string: origin + "/"))
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(50))
            if !view.isLoading, view.url?.port == Int(profile.gatewayPort) {
                let cleared = try await view.evaluateJavaScript("""
                (() => {
                  if (location.origin !== "\(origin)") return false;
                  localStorage.removeItem("tx5dr_jwt");
                  localStorage.removeItem("tx5dr_shell_sign_in");
                  return localStorage.getItem("tx5dr_jwt") === null;
                })()
                """)
                guard cleared as? Bool == true else { break }
                try finish(profile.id)
                return
            }
        }
        throw StationProblem.signOutFailed
    }
}
