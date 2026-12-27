import Foundation

/// The origin of a station's Web entrypoint, e.g. `http://192.168.1.10:8076`.
public struct StationAddress: Hashable, Codable, Sendable, CustomStringConvertible {
    /// The station's standard Web port, used when a bare host is entered.
    public static let defaultPort: UInt16 = 8076

    public let isSecure: Bool
    /// Host without IPv6 brackets, lower case.
    public let host: String
    public let port: UInt16

    public init(isSecure: Bool, host: String, port: UInt16) {
        self.isSecure = isSecure
        self.host = host.lowercased()
        self.port = port
    }

    private var defaultSchemePort: UInt16 { isSecure ? 443 : 80 }

    /// Value of the `Host` header; the port is left out when it is the scheme's default.
    public var hostHeader: String {
        let name = host.contains(":") ? "[\(host)]" : host
        return port == defaultSchemePort ? name : "\(name):\(port)"
    }

    public var origin: String { "\(isSecure ? "https" : "http")://\(hostHeader)" }
    public var description: String { origin }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let parsed = try? StationInput.parse(text), parsed.token == nil else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "invalid station origin")
        }
        self = parsed.address
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(origin)
    }

    /// Whether traffic to this address stays on a private network. Used only to
    /// warn about unencrypted connections, never to grant anything.
    public var isPrivateNetwork: Bool {
        if host.hasSuffix(".local") || !host.contains(".") && !host.contains(":") { return true }
        if host.contains(":") {
            return host.hasPrefix("fc") || host.hasPrefix("fd") || host.hasPrefix("fe80:") || host == "::1"
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        guard parts.count == 4, host.split(separator: ".").count == 4 else { return false }
        switch (parts[0], parts[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, 16...31), (100, 64...127): return true
        default: return false
        }
    }
}

/// What a user typed, pasted or scanned: an address, optionally with the access
/// token carried by a station's share link (`http://host:port?auth_token=…`).
public struct StationInput: Equatable, Sendable {
    public enum ParseError: Error, Equatable { case empty, invalid, unsupportedScheme, hasPathOrCredentials }

    public let address: StationAddress
    public let token: String?

    public enum TokenScanError: Error, Equatable { case invalidCode, missingToken, differentAddress }

    /// A credential scan must never redirect the verified station or silently
    /// transfer a credential from another origin, even on the same LAN.
    public static func token(from code: String, for station: StationAddress) throws(TokenScanError) -> String {
        guard let link = try? parse(code) else { throw .invalidCode }
        guard let token = link.token, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw .missingToken
        }
        guard link.address == station else { throw .differentAddress }
        return token
    }

    public static func parse(_ input: String) throws -> StationInput {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ParseError.empty }
        let hasScheme = trimmed.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) != nil
        guard let parts = URLComponents(string: hasScheme ? trimmed : "http://\(trimmed)") else { throw ParseError.invalid }
        let scheme = parts.scheme?.lowercased()
        guard scheme == "http" || scheme == "https" else { throw ParseError.unsupportedScheme }
        guard let rawHost = parts.host, !rawHost.isEmpty,
              rawHost.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { throw ParseError.invalid }
        guard parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.path.allSatisfy({ $0 == "/" }) else { throw ParseError.hasPathOrCredentials }

        var token: String?
        for item in parts.queryItems ?? [] {
            guard item.name == "auth_token", token == nil, let value = item.value, !value.isEmpty else {
                throw ParseError.hasPathOrCredentials
            }
            token = value
        }

        let secure = scheme == "https"
        let port: UInt16
        if let explicit = parts.port {
            guard let value = UInt16(exactly: explicit), value > 0 else { throw ParseError.invalid }
            port = value
        } else {
            port = hasScheme ? (secure ? 443 : 80) : StationAddress.defaultPort
        }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return StationInput(address: StationAddress(isSecure: secure, host: host, port: port), token: token)
    }
}
