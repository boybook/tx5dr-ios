import Foundation

/// A station the user saved. Credentials are not part of it; they live in the Keychain.
public struct StationProfile: Identifiable, Codable, Hashable, Sendable {
    /// Also identifies the station's isolated website data store.
    public let id: UUID
    public var label: String
    public var address: StationAddress
    /// Loopback port of this station's gateway. The page origin, and so the
    /// station's browser storage, is bound to it: it never changes for a profile.
    public let gatewayPort: UInt16
    /// SHA-256 of a certificate the user confirmed because the system does not trust it.
    public var pinnedFingerprint: CertificateFingerprint?
    /// Last verified station instance, used to recognize it in discovery.
    public var instanceID: String?
    public var hostVersion: String?

    public init(id: UUID = UUID(), label: String, address: StationAddress, gatewayPort: UInt16,
                pinnedFingerprint: CertificateFingerprint? = nil, instanceID: String? = nil, hostVersion: String? = nil) {
        self.id = id
        self.label = label
        self.address = address
        self.gatewayPort = gatewayPort
        self.pinnedFingerprint = pinnedFingerprint
        self.instanceID = instanceID
        self.hostVersion = hostVersion
    }
}

extension StationProfile {
    /// Whether to offer `station`'s address as this station's new one. Instance IDs
    /// are public, so an announcement can be forged: an encrypted station is never
    /// offered a plain address, which would expose the sign-in with one tap.
    public func canMove(to station: DiscoveredStation) -> Bool {
        station.id == instanceID && station.address != address && (station.address.isSecure || !address.isSecure)
    }
}

public enum GatewayPorts {
    public static let range: ClosedRange<UInt16> = 18100...18299

    public static func allocate(used: some Sequence<UInt16>) -> UInt16? {
        let taken = Set(used)
        return range.first { !taken.contains($0) }
    }
}

/// SHA-256 of a certificate as `AA:BB:…`, the form the station's settings page shows.
public struct CertificateFingerprint: Hashable, Codable, Sendable, CustomStringConvertible {
    public let description: String

    public init(digest: some Sequence<UInt8>) {
        description = digest.map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard text.range(of: "^([0-9A-F]{2}:){31}[0-9A-F]{2}$", options: .regularExpression) != nil else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "invalid fingerprint")
        }
        description = text
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

/// Persists the station list. An unreadable entry is dropped on its own instead
/// of discarding the whole list.
public struct StationProfileStore {
    private struct Lossy: Decodable {
        let value: StationProfile?
        init(from decoder: Decoder) throws { value = try? StationProfile(from: decoder) }
    }

    private let file: URL
    public init(file: URL) { self.file = file }

    public func load() -> [StationProfile] {
        guard let data = try? Data(contentsOf: file),
              let entries = try? JSONDecoder().decode([Lossy].self, from: data) else { return [] }
        var ids = Set<UUID>(), ports = Set<UInt16>()
        return entries.compactMap(\.value).filter {
            GatewayPorts.range.contains($0.gatewayPort) && ids.insert($0.id).inserted && ports.insert($0.gatewayPort).inserted
        }
    }

    public func save(_ profiles: [StationProfile]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(profiles).write(to: file, options: .atomic)
    }
}
