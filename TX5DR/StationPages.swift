import Observation
import StationKit
import UIKit
import WebKit

/// The pages of one open station: its main page and the windows the page opened.
///
/// A window opened by the page stays a real window. The main page keeps running
/// underneath, so its connection and audio continue.
@MainActor @Observable
final class StationPages: NSObject {
    struct Page: Identifiable {
        let webView: WKWebView
        var edges: PageEdges?
        /// The page declares `viewport-fit=cover`: it is made for the whole window.
        var fillsWindow = false
        var canGoBack = false
        var hasLoaded = false
        nonisolated var id: ObjectIdentifier { ObjectIdentifier(webView) }
    }

    struct Dialog: Identifiable {
        let id = UUID()
        let message: String
        let isQuestion: Bool
        fileprivate let answer: (Bool) -> Void
    }

    struct ExportedFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    struct Link: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private(set) var stack: [Page] = []
    private(set) var dialog: Dialog?
    var exported: ExportedFile?
    var link: Link?
    var exportFailed = false
    /// The page asked for the station list.
    private(set) var wantsStationList = false
    /// The main page finished loading and offers no way to the station list itself.
    private(set) var needsStationsButton = false

    /// The main page could not be loaded.
    enum SessionEvent: String { case signedIn, signedOut, invalidated }
    @ObservationIgnored var onSessionEvent: ((SessionEvent) throws -> Bool)?
    @ObservationIgnored var onFailure: (StationProblem) -> Void = { _ in }
    /// The system took the microphone away, for a call or Siri, while a page was using it.
    @ObservationIgnored var onMicrophoneLost: () -> Void = {}

    @ObservationIgnored private let origin: String
    @ObservationIgnored private let port: UInt16
    @ObservationIgnored private var observations: [ObjectIdentifier: [NSKeyValueObservation]] = [:]
    @ObservationIgnored private var downloads: [ObjectIdentifier: URL] = [:]
    @ObservationIgnored private var capture: [ObjectIdentifier: WKMediaCaptureState] = [:]
    /// Pages whose microphone was muted by the system or by `muteMicrophones`, and is theirs again later.
    @ObservationIgnored private var muted: Set<ObjectIdentifier> = []

    nonisolated static let exportsDirectory = URL.temporaryDirectory.appending(path: "exports")

    /// What the station's own menu shows about this connection.
    @ObservationIgnored private let station: StationProfile
    @ObservationIgnored private var offersStations = false

    init(gateway: LocalGateway, station: StationProfile) {
        self.station = station
        origin = gateway.origin
        port = gateway.port
    }

    var top: Page? { stack.last }
    var canGoBack: Bool { top.map(canGoBack(on:)) ?? false }

    // MARK: Lifecycle

    func open(storage: UUID, accessCookie: String, session: StationSession?) async {
        let configuration = WKWebViewConfiguration()
        // Each station keeps its own cookies, sign-in and preferences.
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: storage)
        configuration.allowsInlineMediaPlayback = true
        // The Web UI takes an iPad's desktop user agent for a Mac window and draws a title bar.
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.userContentController.add(EdgeReceiver(pages: self), contentWorld: .defaultClient, name: "edges")
        configuration.userContentController.addScriptMessageHandler(StationReceiver(pages: self), contentWorld: .page, name: "stations")
        let header = "\(LocalGateway.accessCookieName)=\(accessCookie); Path=/; HttpOnly; SameSite=Strict"
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: URL(string: origin)!) {
            await configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
        }
        guard !Task.isCancelled else { return }
        let webView = add(configuration)
        setSignIn(session)
        webView.load(URLRequest(url: URL(string: origin + "/")!))
    }

    @discardableResult
    private func add(_ configuration: WKWebViewConfiguration) -> WKWebView {
        let webView = WKWebView(frame: top?.webView.frame ?? .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        // The page fills the screen like an app; rubber-banding would tear it off the colored edges.
        webView.scrollView.bounces = false
        if #available(iOS 26, *) {
            // Pages draw what is behind the status bar themselves; the system would blur it.
            let view = webView.scrollView
            for effect in [view.topEdgeEffect, view.bottomEdgeEffect, view.leftEdgeEffect, view.rightEdgeEffect] { effect.isHidden = true }
        }
        webView.allowsBackForwardNavigationGestures = true
        #if DEBUG
        webView.isInspectable = true
        #endif
        let id = ObjectIdentifier(webView)
        observations[id] = [
            webView.observe(\.canGoBack) { [weak self] view, _ in
                MainActor.assumeIsolated {
                    self?.update(id) { $0.canGoBack = view.canGoBack }
                    self?.applyWindowShape(to: id)
                }
            },
            // The change carries no values for this property, so the state is read from the view.
            webView.observe(\.microphoneCaptureState) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.captureChanged(id, to: view.microphoneCaptureState) }
            },
        ]
        stack.append(Page(webView: webView))
        return webView
    }

    private func captureChanged(_ id: ObjectIdentifier, to state: WKMediaCaptureState) {
        let previous = capture.updateValue(state, forKey: id)
        if previous == .active, state == .muted {
            muted.insert(id)
            onMicrophoneLost()
        }
    }

    private func update(_ id: ObjectIdentifier, _ change: (inout Page) -> Void) {
        guard let index = stack.firstIndex(where: { $0.id == id }) else { return }
        change(&stack[index])
    }

    fileprivate func setEdges(_ edges: PageEdges, of webView: WKWebView) {
        update(ObjectIdentifier(webView)) { $0.edges = edges }
    }

    /// What pages filling the window have to know about it.
    struct WindowShape: Equatable {
        /// The top left corner that the app's and the system's controls take.
        var corner = CGSize.zero
        var cornerWithBack = CGSize.zero
        /// How round the window or the screen is, if known.
        var radii: WindowRadii?
    }

    @ObservationIgnored var windowShape = WindowShape() {
        didSet { if windowShape != oldValue { for page in stack { applyWindowShape(to: page.id) } } }
    }

    /// The Web UI reads these variables, see `:root` in its `index.css`.
    private func applyWindowShape(to id: ObjectIdentifier) {
        guard let page = stack.first(where: { $0.id == id }), page.fillsWindow else { return }
        let corner = canGoBack(on: page) ? windowShape.cornerWithBack : windowShape.corner
        func px(_ value: CGFloat) -> String { "\(Int(value.rounded(.up)))px" }
        let radii = windowShape.radii
        let values = [
            "width": px(corner.width), "height": px(corner.height),
            // In the order of the CSS border-radius property.
            "radii": radii.map { [$0.topLeft, $0.topRight, $0.bottomRight, $0.bottomLeft].map(px).joined(separator: " ") },
            "radius-top": radii.map { px($0.topLeft) },
            "radius-bottom": radii.map { px(max($0.bottomLeft, $0.bottomRight)) },
        ]
        page.webView.evaluateJavaScript(values.map { name, value in
            value.map { "document.documentElement.style.setProperty('--window-corner-\(name)', '\($0)');" }
                ?? "document.documentElement.style.removeProperty('--window-corner-\(name)');"
        }.joined())
    }

    fileprivate func setFillsWindow(_ fills: Bool, of webView: WKWebView) {
        let id = ObjectIdentifier(webView)
        update(id) { $0.fillsWindow = fills }
        applyWindowShape(to: id)
    }

    func canGoBack(on page: Page) -> Bool { page.canGoBack || page.id != stack.first?.id }

    func goBack() {
        guard let top else { return }
        if top.canGoBack { top.webView.goBack() } else { closeTop() }
    }

    func closeTop() {
        if stack.count > 1, let id = top?.id { close(id) }
    }

    private func close(_ id: ObjectIdentifier) {
        guard let index = stack.firstIndex(where: { $0.id == id }), index > 0 else { return }
        observations[id] = nil
        capture[id] = nil
        muted.remove(id)
        let webView = stack.remove(at: index).webView
        webView.stopLoading()
        // Ends the page now, with its connections, and tells its opener that the window is gone.
        webView.evaluateJavaScript("window.close()")
    }

    func closeAll() {
        answerDialog(false)
        observations.removeAll()
        for page in stack {
            page.webView.stopLoading()
            page.webView.setMicrophoneCaptureState(.none)
        }
        stack.removeAll()
    }

    /// Update only the session the app originally injected. A simultaneous
    /// web sign-in or sign-out wins even before its message reaches Swift.
    func replaceSession(_ old: StationSession, with renewed: StationSession) async -> Bool {
        guard let view = stack.first?.webView, let url = view.url, isStation(url) else { return false }
        let replaced = try? await view.callAsyncJavaScript("""
            if (location.origin !== originURL || localStorage.getItem('tx5dr_jwt') !== previous) return false;
            localStorage.setItem('tx5dr_jwt', fresh);
            return true;
            """, arguments: ["originURL": origin, "previous": old.jwt, "fresh": renewed.jwt], in: nil, contentWorld: .defaultClient)
        return replaced as? Bool == true
    }

    func reloadAll() {
        for page in stack { page.webView.reload() }
    }

    /// The microphone is muted, not ended: pages keep using the stream they
    /// have, and an ended one would transmit silence after the app returned.
    func muteMicrophones() {
        for page in stack where page.webView.microphoneCaptureState == .active {
            muted.insert(page.id)
            page.webView.setMicrophoneCaptureState(.muted)
        }
    }

    /// Gives pages their audio back. WebKit leaves both the microphone and
    /// playback silent after a call or Siri, even once the app is active again.
    func restoreAudio() {
        for page in stack {
            if muted.contains(page.id) { page.webView.setMicrophoneCaptureState(.active) }
            page.webView.evaluateJavaScript("window.dispatchEvent(new Event('tx5dr-active'))")
        }
        muted.removeAll()
    }

    /// Hands a fresh sign-in to the pages under the key their own login uses. It is
    /// applied once, so signing out on the page is not undone by a reload.
    func setSignIn(_ session: StationSession?) {
        // Pages opened by the main page share its content controller.
        guard let controller = stack.first?.webView.configuration.userContentController else { return }
        controller.removeAllUserScripts()
        controller.addUserScript(Self.edgeSampler)
        controller.addUserScript(Self.pageAudio)
        controller.addUserScript(Self.stationBridge)
        guard let session, let jwt = try? JSONEncoder().encode(session.jwt), let text = String(data: jwt, encoding: .utf8) else { return }
        let marker = UUID().uuidString
        controller.addUserScript(WKUserScript(source: """
        if (location.origin === "\(origin)" && localStorage.getItem("tx5dr_shell_sign_in") !== "\(marker)") {
          localStorage.setItem("tx5dr_jwt", \(text));
          localStorage.setItem("tx5dr_shell_sign_in", "\(marker)");
        }
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }

    private static let edgeSampler = WKUserScript(source: script("edge-sampler"), injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)
    /// Runs in the page's own world, because it has to see the audio contexts the page creates.
    private static let pageAudio = WKUserScript(source: script("page-audio"), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)

    private static let stationBridge = WKUserScript(source: script("station-bridge"), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)

    private static func script(_ name: String) -> String {
        try! String(contentsOf: Bundle.main.url(forResource: name, withExtension: "js")!, encoding: .utf8)
    }

    // MARK: Dialogs

    func answerDialog(_ accepted: Bool) {
        let answered = dialog
        dialog = nil
        answered?.answer(accepted)
    }

    private func ask(_ message: String, isQuestion: Bool) async -> Bool {
        // WebKit requires an answer to every dialog, so a replaced one is declined.
        answerDialog(false)
        return await withCheckedContinuation { continuation in
            dialog = Dialog(message: message, isQuestion: isQuestion) { continuation.resume(returning: $0) }
        }
    }

    // MARK: Addresses

    private func isStation(_ url: URL) -> Bool {
        url.scheme == "http" && url.host() == "127.0.0.1" && url.port == Int(port)
    }

    /// Web links open on top of the station. Leaving for Safari would put the app
    /// in the background, which ends the connection.
    private func openOutside(_ url: URL) {
        switch url.scheme?.lowercased() {
        case "http", "https": link = Link(url: url)
        case "mailto", "tel": UIApplication.shared.open(url)
        default: break
        }
    }
}

extension StationPages {
    /// Commands of `station-bridge.js`. A page that asks which station it belongs to has a station menu.
    fileprivate func handleStationCommand(_ command: String, message: WKScriptMessage) -> [String: Any]? {
        let source = message.frameInfo.securityOrigin
        guard source.protocol == "http", source.host == "127.0.0.1", source.port == Int(port),
              let view = message.webView, stack.contains(where: { $0.webView === view }),
              let url = view.url, isStation(url) else { return nil }
        if let event = SessionEvent(rawValue: command) {
            guard let sourceURL = message.frameInfo.request.url, isStation(sourceURL),
                  ["/", "/index.html"].contains(sourceURL.path), url.path == sourceURL.path, let onSessionEvent,
                  let automatic = try? onSessionEvent(event) else { return nil }
            return ["automaticSignIn": automatic]
        }
        switch command {
        case "getCurrent":
            offersStations = true
            needsStationsButton = false
            return ["stationId": station.id.uuidString.lowercased(), "kind": "remote", "label": station.label, "url": station.address.origin]
        case "openManager":
            wantsStationList = true
            return [:]
        default:
            return nil
        }
    }

    /// Gives the page time to start before deciding that it has no station menu.
    fileprivate func checkForStationMenu() {
        Task {
            try? await Task.sleep(for: .seconds(4))
            if !offersStations { needsStationsButton = true }
        }
    }
}

private final class StationReceiver: NSObject, WKScriptMessageHandlerWithReply {
    private weak var pages: StationPages?
    init(pages: StationPages) { self.pages = pages }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard message.frameInfo.isMainFrame, let command = message.body as? String,
              let reply = pages?.handleStationCommand(command, message: message) else { return (nil, "unsupported") }
        return (reply, nil)
    }
}

/// Keeps the content controller from retaining the pages.
private final class EdgeReceiver: NSObject, WKScriptMessageHandler {
    private weak var pages: StationPages?
    init(pages: StationPages) { self.pages = pages }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let webView = message.webView else { return }
        if let fills = (message.body as? [String: Any])?["fillsWindow"] as? Bool {
            pages?.setFillsWindow(fills, of: webView)
        } else if let edges = PageEdges(message: message.body) {
            pages?.setEdges(edges, of: webView)
        }
    }
}

// MARK: - Navigation

extension StationPages: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if action.shouldPerformDownload { return .download }
        // Embedded frames are the station's and its plugins' business; only the page itself is bound to the station.
        guard action.targetFrame?.isMainFrame ?? false else { return .allow }
        if isStation(url) || url.scheme == "blob" || url.absoluteString == "about:blank" { return .allow }
        openOutside(url)
        closeIfEmpty(webView)
        return .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let http = response.response as? HTTPURLResponse
        if response.isForMainFrame, let reason = http?.value(forHTTPHeaderField: LocalGateway.errorHeader) {
            onFailure(reason == "BACKEND_OFFLINE" ? .unreachable : .unexpected)
            return .cancel
        }
        let disposition = http?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        return response.canShowMIMEType && !disposition.hasPrefix("attachment") ? .allow : .download
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        update(ObjectIdentifier(webView)) { $0.hasLoaded = true }
        if webView === stack.first?.webView { checkForStationMenu() }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // Cancelled loads, and loads that became a download or an outside link, are not failures.
        let error = error as NSError
        guard error.domain == NSURLErrorDomain, error.code != NSURLErrorCancelled else { return }
        onFailure(.unreachable)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    /// Closes a window whose only content went elsewhere, to a download or another app.
    private func closeIfEmpty(_ webView: WKWebView) {
        if webView.backForwardList.currentItem == nil { close(ObjectIdentifier(webView)) }
    }
}

// MARK: - Windows, permissions and dialogs

extension StationPages: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = action.request.url else { return nil }
        guard isStation(url) || url.scheme == "blob" || ["", "about:blank"].contains(url.absoluteString) else {
            openOutside(url)
            return nil
        }
        return add(configuration)
    }

    func webViewDidClose(_ webView: WKWebView) {
        close(ObjectIdentifier(webView))
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo,
                 type: WKMediaCaptureType) async -> WKPermissionDecision {
        origin.host == "127.0.0.1" && origin.port == Int(port) && type == .microphone ? .grant : .deny
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        _ = await ask(message, isQuestion: false)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await ask(message, isQuestion: true)
    }
}

// MARK: - Downloads

extension StationPages: WKDownloadDelegate {
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
        closeIfEmpty(webView)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
        closeIfEmpty(webView)
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let folder = Self.exportsDirectory.appending(path: UUID().uuidString)
        let name = (suggestedFilename as NSString).lastPathComponent
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            exportFailed = true
            return nil
        }
        let file = folder.appending(path: name.isEmpty || name == "/" ? "export" : name)
        downloads[ObjectIdentifier(download)] = file
        return file
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        exported = ExportedFile(url: file)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloads[ObjectIdentifier(download)] = nil
        exportFailed = true
    }

    /// Removes exported files the user is done with.
    nonisolated static func removeExports() {
        try? FileManager.default.removeItem(at: exportsDirectory)
    }
}
