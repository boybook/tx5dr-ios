import Network
import Observation
import StationKit
import UIKit
import WebKit

/// One open station: its gateway, its pages and its sign-in.
@MainActor @Observable
final class StationConnection {
    enum Phase: Equatable { case connecting, ready, failed(StationProblem) }

    private(set) var phase = Phase.connecting
    /// The page can still restore its own session after automatic sign-in fails.
    var signInProblem: StationProblem?
    private(set) var pages: StationPages?
    /// The station stopped answering while its page is open.
    private(set) var isCutOff = false
    private(set) var profile: StationProfile

    @ObservationIgnored private var gateway: LocalGateway?
    @ObservationIgnored private var session: StationSession?
    @ObservationIgnored private var access: StationIdentity.Access?
    @ObservationIgnored private var renewal: Task<Void, Never>?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var suspended = false
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var route: String?
    @ObservationIgnored private let library: StationLibrary

    init(profile: StationProfile, library: StationLibrary) {
        self.profile = profile
        self.library = library
    }

    func open() {
        closePages()
        phase = .connecting
        signInProblem = nil
        watchNetwork()
        work = Task {
            do {
                try await connect()
                phase = .ready
            } catch {
                fail(error)
            }
        }
    }

    private func fail(_ error: Error) {
        guard !Task.isCancelled else { return }
        closePages()
        phase = .failed(StationProblem(error))
    }

    private func connect() async throws {
        guard !StationSignOut.pending(profile.id) else { throw StationProblem.signOutFailed }
        let client = StationClient(address: profile.address, pinned: profile.pinnedFingerprint)
        let identity = try await verify(client)
        try Task.checkCancellation()
        if profile.instanceID != identity.instanceID || profile.hostVersion != identity.hostVersion {
            profile.instanceID = identity.instanceID
            profile.hostVersion = identity.hostVersion
            try? library.save(profile)
        }
        access = identity.access
        let initial = try await logIn(client, identity: identity)
        try Task.checkCancellation()
        session = initial

        let gateway = LocalGateway(address: profile.address, pinned: profile.pinnedFingerprint, port: profile.gatewayPort)
        self.gateway = gateway
        isCutOff = false
        gateway.onReachabilityChange = { [weak self] reachable in
            Task { @MainActor in if self?.gateway === gateway { self?.isCutOff = !reachable } }
        }
        try await gateway.start()
        try Task.checkCancellation()

        let pages = StationPages(gateway: gateway, station: profile)
        pages.onSessionEvent = { [weak self, weak pages] event in
            guard let self, let pages, self.pages === pages else { throw CancellationError() }
            // The page now owns the session. Neither a pending renewal nor a
            // future page load may reapply our previous sign-in.
            let wasAutomatic = self.session != nil
            self.endAutomaticSession()
            if event == .signedOut {
                try StationSignOut.begin(self.profile.id)
                try StationSignOut.finish(self.profile.id)
                return false
            }
            let automatic = try CredentialVault.credential(for: self.profile.id) != nil
            if event == .invalidated && wasAutomatic {
                self.signInProblem = .automaticLoginRejected(guestAvailable: self.access == .guestAvailable)
            }
            return automatic
        }
        pages.onFailure = { [weak self] problem in
            self?.work?.cancel()
            self?.closePages()
            self?.phase = .failed(problem)
        }
        pages.onMicrophoneLost = { [weak self] in
            // The page does not notice and would keep the radio keyed with silence;
            // the station stops transmitting when we disconnect.
            if self?.suspended == false { self?.relink() }
        }
        await pages.open(storage: profile.id, accessCookie: gateway.accessCookie, session: session)
        try Task.checkCancellation()
        self.pages = pages
        scheduleRenewal()
    }

    /// Checks who answers before anything else is sent: whoever took over the
    /// address, here or on another network, must not get the credential.
    private func verify(_ client: StationClient) async throws -> StationIdentity {
        let identity = try await client.identity()
        if let known = profile.instanceID, known != identity.instanceID { throw StationProblem.differentStation }
        return identity
    }

    private func logIn(_ client: StationClient, identity: StationIdentity) async throws -> StationSession? {
        guard identity.authEnabled, let credential = try CredentialVault.credential(for: profile.id) else { return nil }
        let previous = session
        do { return try await client.logIn(credential) }
        catch StationError.credentialsRejected {
            try Task.checkCancellation()
            guard session == previous else { return nil }
            signInProblem = .automaticLoginRejected(guestAvailable: identity.access == .guestAvailable)
            return nil
        } catch StationError.tooManyAttempts {
            try Task.checkCancellation()
            guard session == previous else { return nil }
            signInProblem = .tooManyAttempts
            return nil
        }
    }

    private func endAutomaticSession() {
        renewal?.cancel()
        renewal = nil
        session = nil
        pages?.setSignIn(nil)
    }

    private func scheduleRenewal() {
        renewal?.cancel()
        guard let expiry = session?.expiresAt, expiry.timeIntervalSinceNow > 1 else { return }
        renewal = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(expiry.timeIntervalSinceNow)) }
            catch { return }
            guard let self, !self.suspended, self.session?.expiresAt == expiry else { return }
            self.relink()
        }
    }

    /// Ends all traffic before iOS suspends the app.
    ///
    /// The station releases a transmission when the connection of the client
    /// holding it closes. A suspended app would keep its sockets open without
    /// noticing anything, leaving the radio keyed until the station's own timeout.
    func suspend() {
        guard !suspended else { return }
        suspended = true
        renewal?.cancel()
        work?.cancel()
        pages?.muteMicrophones()
        guard let gateway else { return }
        let task = BackgroundTask()
        gateway.stop { Task { @MainActor in task.end() } }
    }

    /// The app is active again, after the background or after something covered it.
    func resume() {
        pages?.restoreAudio()
        guard suspended else { return }
        suspended = false
        switch phase {
        case .ready: relink()
        case .connecting: open()
        case .failed: break
        }
    }

    /// Drops the station's connections and restores them, keeping the pages. The
    /// pages show their own notice while they are cut off and reconnect by themselves.
    private func relink() {
        guard phase == .ready, let gateway, let pages else { return }
        work?.cancel()
        renewal?.cancel()
        gateway.stop()
        work = Task {
            let client = StationClient(address: profile.address, pinned: profile.pinnedFingerprint)
            var delay = 0.5
            while !Task.isCancelled {
                do {
                    let identity = try await verify(client)
                    try Task.checkCancellation()
                    access = identity.access
                    let reload = try await renewIfNeeded(client, identity: identity, pages: pages)
                    try Task.checkCancellation()
                    try await gateway.start()
                    try Task.checkCancellation()
                    if reload { pages.reloadAll() }
                    scheduleRenewal()
                    return
                } catch StationError.connection(.unreachable), StationError.connection(.timedOut) {
                    try? await Task.sleep(for: .seconds(delay))
                    delay = min(delay * 2, 5)
                } catch {
                    return fail(error)
                }
            }
        }
    }

    private func renewIfNeeded(_ client: StationClient, identity: StationIdentity, pages: StationPages) async throws -> Bool {
        guard identity.authEnabled else {
            endAutomaticSession()
            return false
        }
        guard let old = session, let expiry = old.expiresAt, expiry.timeIntervalSinceNow < 24 * 3600 else { return false }
        let renewed = try await logIn(client, identity: identity)
        try Task.checkCancellation()
        guard session == old else { return false }
        guard let renewed, await pages.replaceSession(old, with: renewed) else {
            try Task.checkCancellation()
            endAutomaticSession()
            return false
        }
        try Task.checkCancellation()
        guard session == old else { return false }
        pages.setSignIn(nil)
        session = renewed
        return true
    }

    /// Relinks when the device moves to another network. Without this the old
    /// connections hang until they time out.
    private func watchNetwork() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            // Only what carries the traffic counts; a second interface coming or going does not.
            let route = "\(path.status) \(path.availableInterfaces.first?.name ?? "-") \(path.gateways.map { "\($0)" }.sorted())"
            MainActor.assumeIsolated {
                guard let self, self.route != route else { return }
                let isFirst = self.route == nil
                self.route = route
                if !isFirst, !self.suspended { self.relink() }
            }
        }
        monitor.start(queue: .main)
    }

    private func closePages() {
        work?.cancel()
        endAutomaticSession()
        pages?.closeAll()
        pages = nil
        gateway?.stop()
        gateway = nil
    }

    func close() {
        monitor?.cancel()
        monitor = nil
        closePages()
        StationPages.removeExports()
    }

    func trust(_ fingerprint: CertificateFingerprint) {
        profile.pinnedFingerprint = fingerprint
        try? library.save(profile)
        open()
    }

    func move(to address: StationAddress) {
        profile.address = address
        try? library.save(profile)
        open()
    }
}

/// Time to finish closing connections after the app left the screen.
@MainActor private final class BackgroundTask {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() {
        id = UIApplication.shared.beginBackgroundTask(withName: "Close station connection") { [self] in end() }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
