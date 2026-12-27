import Foundation
import Network

/// Public build identity of a station (`GET /api/station/identity`).
public struct StationIdentity: Equatable, Sendable {
    public let instanceID: String
    public let hostVersion: String
    public let authEnabled: Bool
    public let allowPublicViewing: Bool

    public enum Access: Sendable { case open, guestAvailable, loginRequired }

    public var access: Access {
        guard authEnabled else { return .open }
        return allowPublicViewing ? .guestAvailable : .loginRequired
    }

    public func initialCredential(sharedToken: String?, saved: StationCredential?) -> StationCredential? {
        guard authEnabled else { return nil }
        return sharedToken.map(StationCredential.token) ?? saved
    }
}

/// A hidden or unchanged form never writes to the credential vault.
public enum CredentialChange: Equatable, Sendable {
    case keep, remove, replace(StationCredential)

    public init(authEnabled: Bool, saved: StationCredential?, selected: StationCredential?) {
        guard authEnabled, selected != saved else { self = .keep; return }
        self = selected.map(Self.replace) ?? .remove
    }
}

public enum StationError: Error, Equatable {
    case connection(UpstreamError)
    /// Something answered, but it is not a TX-5DR station (or one too old to say so).
    case notAStation
    case redirected(String)
    case credentialsRejected
    case tooManyAttempts
    case unexpectedResponse(Int)
}

public enum StationCredential: Codable, Equatable, Sendable {
    case token(String)
    case password(username: String, password: String)
}

public struct StationSession: Equatable, Sendable {
    public let jwt: String
    public let expiresAt: Date?
}

/// The few station calls the app makes itself. It uses the same verified
/// transport as the gateway, so a credential is sent only to a checked peer.
public struct StationClient: Sendable {
    private static let maxResponse = 256 * 1024
    private let upstream: Upstream

    public init(address: StationAddress, pinned: CertificateFingerprint?) {
        upstream = Upstream(address: address, pinned: pinned)
    }

    public func identity() async throws -> StationIdentity {
        struct Payload: Decodable {
            struct Auth: Decodable {
                let enabled: Bool
                let allowPublicViewing: Bool?
            }
            let identityVersion: Int
            let product: String
            let instanceId: String
            let hostVersion: String
            let auth: Auth
        }
        let response = try await request("GET", "/api/station/identity")
        // A proxy in front of a stopped station answers 502, 503 or 504.
        if (502...504).contains(response.status) { throw StationError.connection(.unreachable("HTTP \(response.status)")) }
        guard response.status == 200, let payload = try? JSONDecoder().decode(Payload.self, from: response.body),
              payload.product == "tx5dr", payload.identityVersion == 1, UUID(uuidString: payload.instanceId) != nil else {
            throw StationError.notAStation
        }
        return StationIdentity(instanceID: payload.instanceId.lowercased(), hostVersion: payload.hostVersion, authEnabled: payload.auth.enabled,
                               allowPublicViewing: payload.auth.allowPublicViewing ?? false)
    }

    /// The name the station's administrator gave it, or its callsign; nil when neither is set.
    public func displayName() async throws -> String? {
        struct Payload: Decodable {
            struct Info: Decodable { let name: String?; let callsign: String? }
            let data: Info
        }
        let response = try await request("GET", "/api/station/info")
        guard response.status == 200, let info = try? JSONDecoder().decode(Payload.self, from: response.body).data else { return nil }
        return [info.name, info.callsign].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }

    public func logIn(_ credential: StationCredential) async throws -> StationSession {
        struct Payload: Decodable { let jwt: String }
        let response = switch credential {
        case .token(let token):
            try await request("POST", "/api/auth/login", json: ["token": token])
        case .password(let username, let password):
            try await request("POST", "/api/auth/login-password", json: ["username": username, "password": password])
        }
        switch response.status {
        case 200:
            guard let jwt = try? JSONDecoder().decode(Payload.self, from: response.body).jwt else { throw StationError.unexpectedResponse(200) }
            return StationSession(jwt: jwt, expiresAt: Self.expiry(of: jwt))
        case 400, 401: throw StationError.credentialsRejected
        case 429: throw StationError.tooManyAttempts
        default: throw StationError.unexpectedResponse(response.status)
        }
    }

    static func expiry(of jwt: String) -> Date? {
        struct Claims: Decodable { let exp: Double? }
        let parts = jwt.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var text = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        guard let data = Data(base64Encoded: text), let exp = try? JSONDecoder().decode(Claims.self, from: data).exp else { return nil }
        return Date(timeIntervalSince1970: exp)
    }

    // MARK: Transport

    struct Response { let status: Int; let body: Data }

    private func request(_ method: String, _ path: String, json: [String: String]? = nil) async throws -> Response {
        let body = try json.map { try JSONEncoder().encode($0) }
        var fields: [HTTPHead.Field] = [
            .init(name: "Host", value: upstream.address.hostHeader),
            .init(name: "Accept", value: "application/json"),
            .init(name: "Accept-Encoding", value: "identity"),
            .init(name: "Connection", value: "close"),
        ]
        if let body {
            fields.append(.init(name: "Content-Type", value: "application/json"))
            fields.append(.init(name: "Content-Length", value: "\(body.count)"))
        }
        let message = HTTPHead(startLine: "\(method) \(path) HTTP/1.1", fields: fields).encoded() + (body ?? Data())
        let raw = try await exchange(message)

        var rest = raw
        guard let head = try? HTTPHead.take(from: &rest), let status = head.status else { throw StationError.notAStation }
        if (300..<400).contains(status), let location = head.first("location") { throw StationError.redirected(location) }
        if head.hasToken("chunked", in: "transfer-encoding") {
            guard let decoded = Self.dechunk(rest) else { throw StationError.notAStation }
            rest = decoded
        }
        return Response(status: status, body: rest)
    }

    private func exchange(_ message: Data) async throws -> Data {
        let queue = DispatchQueue(label: "tx5dr.station-client")
        let upstream = upstream
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                var connection: NWConnection?
                var settled = false
                let settle: (Result<Data, StationError>) -> Void = { result in
                    guard !settled else { return }
                    settled = true
                    connection?.cancel()
                    continuation.resume(with: result)
                }
                func read(_ received: Data) {
                    connection?.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, complete, error in
                        let all = received + (data ?? Data())
                        if all.count > Self.maxResponse { return settle(.failure(.notAStation)) }
                        if complete { return settle(.success(all)) }
                        if let error { return settle(.failure(.connection(.unreachable("\(error)")))) }
                        read(all)
                    }
                }
                queue.asyncAfter(deadline: .now() + 12) { settle(.failure(.connection(.timedOut))) }
                connection = upstream.connect(on: queue, timeout: 8) { result in
                    switch result {
                    case .failure(let error): settle(.failure(.connection(error)))
                    case .success(let ready):
                        ready.send(content: message, completion: .contentProcessed { error in
                            if let error { settle(.failure(.connection(.unreachable("\(error)")))) }
                        })
                        read(Data())
                    }
                }
            }
        }
    }

    static func dechunk(_ data: Data) -> Data? {
        var output = Data(), rest = data[...]
        let newline = Data("\r\n".utf8)
        while let end = rest.range(of: newline) {
            let sizeText = String(decoding: rest[rest.startIndex..<end.lowerBound], as: UTF8.self).split(separator: ";").first ?? ""
            guard let size = Int(sizeText.trimmingCharacters(in: .whitespaces), radix: 16), size >= 0 else { return nil }
            if size == 0 { return output }
            guard rest.distance(from: end.upperBound, to: rest.endIndex) >= size + 2 else { return nil }
            let stop = rest.index(end.upperBound, offsetBy: size)
            output += rest[end.upperBound..<stop]
            rest = rest[rest.index(stop, offsetBy: 2)...]
        }
        return nil
    }
}
