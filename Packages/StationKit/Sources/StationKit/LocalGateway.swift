import Foundation
import Network

/// Loopback HTTP gateway from the web view to one station.
///
/// WebKit gives `http://127.0.0.1` pages the microphone, AudioWorklet and wake
/// lock, which it withholds from `http://<LAN address>` pages. The station's own
/// UI is therefore loaded through this gateway, under an origin that stays the
/// same for the life of the station's profile.
///
/// Invariants, shared with the desktop gateway (`client-tools/src/remote-gateway.js`):
/// - It listens on loopback only and accepts only its own Host and, when present,
///   its own Origin. WebSocket upgrades must carry the Origin.
/// - Every request must carry `accessCookie`. Loopback is shared by all apps on
///   the device, and the cookie exists only in this station's web view.
/// - Origin, Referer, forwarding headers and the access cookie never reach the station.
/// - Each connection carries one request, so every request passes these checks.
public final class LocalGateway: @unchecked Sendable {
    public static let accessCookieName = "tx5dr_gateway"
    /// Set on answers the gateway gives itself, with the reason as its value.
    public static let errorHeader = "X-TX5DR-Gateway-Error"

    public enum StartError: Error { case portInUse, failed(String) }

    public let port: UInt16
    public let accessCookie = UUID().uuidString
    /// Called when the station stops or starts accepting connections. Set it before `start`.
    public var onReachabilityChange: (@Sendable (Bool) -> Void)?
    private var isReachable = true
    public var origin: String { "http://127.0.0.1:\(port)" }

    private let upstream: Upstream
    private let queue = DispatchQueue(label: "tx5dr.gateway")
    private var listener: NWListener?
    private var exchanges: [ObjectIdentifier: Exchange] = [:]

    public init(address: StationAddress, pinned: CertificateFingerprint?, port: UInt16) {
        upstream = Upstream(address: address, pinned: pinned)
        self.port = port
    }

    /// Starts listening; does nothing when already running.
    public func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { self.startListening(continuation) }
        }
    }

    private func startListening(_ continuation: CheckedContinuation<Void, Error>) {
        if listener != nil { return continuation.resume() }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        let created: NWListener
        do { created = try NWListener(using: parameters) } catch {
            return continuation.resume(throwing: StartError.failed("\(error)"))
        }
        var pending: CheckedContinuation<Void, Error>? = continuation
        created.stateUpdateHandler = { [weak self, weak created] state in
            switch state {
            case .ready:
                pending?.resume()
                pending = nil
            case .waiting(let error), .failed(let error):
                created?.cancel()
                if let self, self.listener === created { self.listener = nil }
                let inUse = error == .posix(.EADDRINUSE)
                pending?.resume(throwing: inUse ? StartError.portInUse : StartError.failed("\(error)"))
                pending = nil
            case .cancelled:
                pending?.resume(throwing: StartError.failed("cancelled"))
                pending = nil
            default:
                break
            }
        }
        created.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener = created
        created.start(queue: queue)
    }

    /// Stops listening and closes every connection to the station before
    /// `completion` runs. The station releases a transmission held by a client as
    /// soon as its connection closes, so this must run before iOS suspends the app.
    public func stop(completion: (@Sendable () -> Void)? = nil) {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            let closing = Array(self.exchanges.values)
            self.exchanges.removeAll()
            let group = DispatchGroup()
            for exchange in closing {
                group.enter()
                exchange.close { group.leave() }
            }
            group.notify(queue: self.queue) { completion?() }
        }
    }

    private func accept(_ connection: NWConnection) {
        let exchange = Exchange(client: connection, upstream: upstream, port: port, accessCookie: accessCookie, queue: queue)
        let key = ObjectIdentifier(exchange)
        exchange.onConnect = { [weak self] reached in
            guard let self, self.isReachable != reached else { return }
            self.isReachable = reached
            self.onReachabilityChange?(reached)
        }
        exchange.onEnd = { [weak self] in self?.exchanges[key] = nil }
        exchanges[key] = exchange
        exchange.start()
    }
}

/// One request and its response, or one WebSocket. Runs on the gateway's queue.
private final class Exchange {
    var onEnd: (() -> Void)?
    var onConnect: ((Bool) -> Void)?

    private let client: NWConnection
    private let upstream: Upstream
    private let port: UInt16
    private let accessCookie: String
    private let queue: DispatchQueue
    private var station: NWConnection?
    private var ended = false
    private var responded = false

    init(client: NWConnection, upstream: Upstream, port: UInt16, accessCookie: String, queue: DispatchQueue) {
        self.client = client
        self.upstream = upstream
        self.port = port
        self.accessCookie = accessCookie
        self.queue = queue
    }

    func start() {
        client.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.end() }
        }
        client.start(queue: queue)
        readRequest(Data())
    }

    private func end() { close {} }

    /// Closes both sides; `closed` runs once the station's connection is gone.
    func close(_ closed: @escaping () -> Void) {
        guard !ended else { return closed() }
        ended = true
        client.stateUpdateHandler = nil
        client.cancel()
        if let station {
            station.viabilityUpdateHandler = nil
            station.stateUpdateHandler = { state in
                if case .cancelled = state { closed(); station.stateUpdateHandler = nil }
            }
            // A graceful close lets the station see the end of the connection at once.
            station.cancel()
        } else {
            closed()
        }
        onEnd?()
        onEnd = nil
    }

    private func readRequest(_ received: Data) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, complete, error in
            guard let self, !self.ended else { return }
            var buffer = received + (data ?? Data())
            do {
                if let head = try HTTPHead.take(from: &buffer) { return self.handle(head, body: buffer) }
            } catch {
                return self.reject(400, "Bad Request", code: "GATEWAY_BAD_REQUEST")
            }
            if complete || error != nil { return self.end() }
            self.readRequest(buffer)
        }
    }

    private func handle(_ head: HTTPHead, body: Data) {
        let request: GatewayRequest
        do {
            request = try GatewayRequest(head, port: port, accessCookie: accessCookie, stationHost: upstream.address.hostHeader)
        } catch GatewayRequest.Rejection.forbidden {
            return reject(403, "Forbidden", code: "GATEWAY_FORBIDDEN")
        } catch {
            return reject(400, "Bad Request", code: "GATEWAY_BAD_REQUEST")
        }
        station = upstream.connect(on: queue) { [weak self] result in
            guard let self, !self.ended else { return }
            switch result {
            case .failure(let error):
                self.onConnect?(false)
                self.station = nil
                let (status, reason, code) = Self.describe(error)
                self.reject(status, reason, code: code)
            case .success(let station):
                self.onConnect?(true)
                // The network changed under this connection. Ending it now lets the page
                // reconnect at once instead of waiting for a TCP timeout.
                station.viabilityUpdateHandler = { [weak self] viable in if !viable { self?.end() } }
                station.send(content: request.head.encoded(), completion: .contentProcessed { [weak self] error in
                    if error != nil { self?.end() }
                })
                self.sendBody(body, remaining: request.body, to: station)
                self.readResponse(Data(), upgrade: request.isUpgrade, from: station)
            }
        }
    }

    private static func describe(_ error: UpstreamError) -> (Int, String, String) {
        switch error {
        case .certificateChanged, .certificateUntrusted: (495, "SSL Certificate Error", "UPSTREAM_CERT_MISMATCH")
        case .localNetworkDenied, .timedOut, .unreachable: (503, "Service Unavailable", "BACKEND_OFFLINE")
        }
    }

    private func reject(_ status: Int, _ reason: String, code: String) {
        guard !responded else { return end() }
        responded = true
        let body = Data(#"{"success":false,"code":"\#(code)"}"#.utf8)
        let head = HTTPHead(startLine: "HTTP/1.1 \(status) \(reason)", fields: [
            .init(name: "Content-Type", value: "application/json; charset=utf-8"),
            .init(name: "Cache-Control", value: "no-store"),
            .init(name: LocalGateway.errorHeader, value: code),
            .init(name: "Content-Length", value: "\(body.count)"),
            .init(name: "Connection", value: "close"),
        ])
        client.send(content: head.encoded() + body, isComplete: true, completion: .contentProcessed { [weak self] _ in self?.end() })
    }

    /// Forwards request bytes. A sized body stops at its length, so nothing after
    /// the checked request can reach the station.
    private func sendBody(_ data: Data, remaining: GatewayRequest.Body, to station: NWConnection) {
        guard !ended else { return }
        let chunk: Data, next: GatewayRequest.Body
        switch remaining {
        case .none:
            return watchClient()
        case .sized(let count):
            chunk = data.prefix(count)
            next = count == chunk.count ? .none : .sized(count - chunk.count)
        case .stream:
            chunk = data
            next = .stream
        }
        let readMore = { [weak self] in
            guard let self, !self.ended else { return }
            if case .none = next { return self.watchClient() }
            self.client.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, complete, error in
                guard let self else { return }
                if let data, !data.isEmpty { return self.sendBody(data, remaining: next, to: station) }
                if complete || error != nil { self.end() }
            }
        }
        guard !chunk.isEmpty else { return readMore() }
        station.send(content: chunk, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.end() } else { readMore() }
        })
    }

    /// Notices the web view abandoning a request, and discards anything it sends after it.
    private func watchClient() {
        client.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] _, _, complete, error in
            guard let self, !self.ended else { return }
            if complete || error != nil { self.end() } else { self.watchClient() }
        }
    }

    private func readResponse(_ received: Data, upgrade: Bool, from station: NWConnection) {
        station.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, complete, error in
            guard let self, !self.ended else { return }
            var buffer = received + (data ?? Data())
            do {
                while let head = try HTTPHead.take(from: &buffer) {
                    guard let status = head.status else { throw HTTPHead.ParseError.malformed }
                    if (100..<200).contains(status), status != 101 { continue }
                    guard status != 101 || upgrade else { throw HTTPHead.ParseError.malformed }
                    guard let response = GatewayResponse.rewrite(head, station: self.upstream.address) else {
                        return self.reject(502, "Bad Gateway", code: "UPSTREAM_REDIRECT_TO_OTHER_ORIGIN")
                    }
                    self.responded = true
                    return self.sendResponse(response.encoded() + buffer, last: complete, from: station)
                }
            } catch {
                return self.reject(502, "Bad Gateway", code: "PROXY_ERROR")
            }
            if complete || error != nil { return self.reject(502, "Bad Gateway", code: "PROXY_ERROR") }
            self.readResponse(buffer, upgrade: upgrade, from: station)
        }
    }

    private func sendResponse(_ data: Data, last: Bool, from station: NWConnection) {
        guard !data.isEmpty else { return last ? finishResponse() : relayResponse(from: station) }
        client.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, !self.ended else { return }
            if error != nil { self.end() } else if last { self.finishResponse() } else { self.relayResponse(from: station) }
        })
    }

    private func relayResponse(from station: NWConnection) {
        station.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, complete, error in
            guard let self, !self.ended else { return }
            // A reset must not look like the regular end of a response.
            if error != nil && !complete { return self.end() }
            self.sendResponse(data ?? Data(), last: complete, from: station)
        }
    }

    /// Ends the response on its own: a final send that also carries data may never report completion.
    private func finishResponse() {
        client.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in self?.end() })
    }
}

/// A checked request from the web view, rewritten for the station.
struct GatewayRequest {
    enum Rejection: Error { case malformed, forbidden }
    enum Body: Equatable { case none, sized(Int), stream }

    let head: HTTPHead
    let body: Body
    let isUpgrade: Bool

    private static let dropped: Set<String> = [
        "connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "proxy-connection", "te", "trailer", "upgrade",
        "host", "origin", "referer", "cookie", "forwarded",
        "x-forwarded-for", "x-forwarded-host", "x-forwarded-port", "x-forwarded-proto", "x-real-ip",
    ]

    init(_ incoming: HTTPHead, port: UInt16, accessCookie: String, stationHost: String) throws {
        let line = incoming.startLine.split(separator: " ", omittingEmptySubsequences: false)
        guard line.count == 3, line[1].hasPrefix("/"), line[2] == "HTTP/1.1" else { throw Rejection.malformed }
        guard incoming.values("host") == ["127.0.0.1:\(port)"] else { throw Rejection.forbidden }

        isUpgrade = incoming.first("upgrade")?.lowercased() == "websocket" && incoming.hasToken("upgrade", in: "connection")
        let origins = incoming.values("origin")
        guard origins == ["http://127.0.0.1:\(port)"] || (origins.isEmpty && !isUpgrade) else { throw Rejection.forbidden }

        let cookies = incoming.values("cookie").flatMap { $0.split(separator: ";") }.map { $0.trimmingCharacters(in: .whitespaces) }
        let access = "\(LocalGateway.accessCookieName)=\(accessCookie)"
        guard cookies.contains(access) else { throw Rejection.forbidden }

        let lengths = incoming.values("content-length"), encodings = incoming.values("transfer-encoding")
        switch (lengths.count, encodings.count) {
        case (0, 0):
            body = isUpgrade ? .stream : .none
        case (1, 0):
            guard !isUpgrade, lengths[0].allSatisfy({ $0.isASCII && $0.isNumber }), let count = Int(lengths[0]) else { throw Rejection.malformed }
            body = count == 0 ? .none : .sized(count)
        case (0, 1):
            guard !isUpgrade, encodings[0].lowercased() == "chunked" else { throw Rejection.malformed }
            body = .stream
        default:
            throw Rejection.malformed
        }

        var fields: [HTTPHead.Field] = [.init(name: "Host", value: stationHost)]
        fields += incoming.fields.filter { !Self.dropped.contains($0.name.lowercased()) }
        let stationCookies = cookies.filter { !$0.hasPrefix("\(LocalGateway.accessCookieName)=") }
        if !stationCookies.isEmpty { fields.append(.init(name: "Cookie", value: stationCookies.joined(separator: "; "))) }
        fields.append(.init(name: "Connection", value: isUpgrade ? "Upgrade" : "close"))
        if isUpgrade { fields.append(.init(name: "Upgrade", value: "websocket")) }
        head = HTTPHead(startLine: incoming.startLine, fields: fields)
    }
}

enum GatewayResponse {
    /// Prepares a response for the web view, or returns nil for a redirect that leaves the station.
    static func rewrite(_ head: HTTPHead, station: StationAddress) -> HTTPHead? {
        let upgraded = head.status == 101
        var fields: [HTTPHead.Field] = []
        for field in head.fields {
            switch field.name.lowercased() {
            case "connection", "keep-alive", "proxy-connection", LocalGateway.errorHeader.lowercased():
                continue
            case "location":
                guard let path = localPath(field.value, station: station) else { return nil }
                fields.append(.init(name: field.name, value: path))
            default:
                fields.append(field)
            }
        }
        fields.append(.init(name: "Connection", value: upgraded ? "Upgrade" : "close"))
        return HTTPHead(startLine: head.startLine, fields: fields)
    }

    private static func localPath(_ location: String, station: StationAddress) -> String? {
        guard let resolved = URL(string: location, relativeTo: URL(string: station.origin)),
              var parts = URLComponents(url: resolved.absoluteURL, resolvingAgainstBaseURL: true),
              let scheme = parts.scheme?.lowercased(), let host = parts.host else { return nil }
        // A relative location is resolved by the browser against the page itself.
        if !location.contains("://"), !location.hasPrefix("//") { return location }
        let port = parts.port ?? (scheme == "https" ? 443 : 80)
        let name = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        guard scheme == (station.isSecure ? "https" : "http"), name == station.host, port == Int(station.port) else { return nil }
        parts.scheme = nil
        parts.host = nil
        parts.port = nil
        parts.user = nil
        parts.password = nil
        guard let path = parts.string, !path.hasPrefix("//") else { return nil }
        return path.hasPrefix("/") ? path : "/\(path)"
    }
}
