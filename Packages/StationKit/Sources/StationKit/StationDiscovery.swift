import Foundation
import Network
import Observation

public struct DiscoveredStation: Identifiable, Equatable, Sendable {
    /// Station instance ID; it matched between the announcement and the station itself.
    public let id: String
    public let address: StationAddress
    public let label: String
    public let hostVersion: String
    /// Set for a station whose certificate the user still has to confirm.
    public let untrustedCertificate: CertificateSummary?
}

/// What a `_tx5dr._tcp` announcement says about a station.
struct StationAnnouncement: Equatable {
    let instanceID: String
    let isSecure: Bool

    /// Name of a station nobody named, the same one the desktop app shows.
    var fallbackLabel: String { "TX-5DR \(instanceID.prefix(6))" }

    init?(txt: [String: String]) {
        guard txt["v"] == "1", let id = txt["id"], UUID(uuidString: id) != nil else { return nil }
        switch txt["proto"] {
        case "http": isSecure = false
        case "https": isSecure = true
        default: return nil
        }
        instanceID = id.lowercased()
    }
}

/// Finds stations on the local network while the station list is on screen.
///
/// An announcement is only a hint: a station is listed after the host at the
/// announced address answered with the same instance ID.
@MainActor @Observable
public final class StationDiscovery {
    public enum Status: Equatable { case idle, searching, denied, failed }

    public private(set) var status = Status.idle
    public private(set) var stations: [DiscoveredStation] = []

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var tasks: [NWEndpoint: Task<Void, Never>] = [:]
    @ObservationIgnored private var found: [NWEndpoint: DiscoveredStation] = [:]

    public init() {}

    public func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_tx5dr._tcp", domain: nil), using: NWParameters())
        self.browser = browser
        status = .searching
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            MainActor.assumeIsolated {
                guard let self, let browser, self.browser === browser else { return }
                switch state {
                case .ready:
                    self.status = .searching
                case .waiting(let error):
                    // kDNSServiceErr_PolicyDenied: local network access was refused.
                    if case .dns(let code) = error, code == -65570 { self.status = .denied } else { self.status = .failed }
                case .failed:
                    self.stop()
                    self.status = .failed
                default:
                    break
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated { self?.update(results) }
        }
        browser.start(queue: .main)
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        found.removeAll()
        stations = []
        status = .idle
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        let current = Set(results.map(\.endpoint))
        for endpoint in tasks.keys where !current.contains(endpoint) {
            tasks.removeValue(forKey: endpoint)?.cancel()
            found[endpoint] = nil
        }
        for result in results where tasks[result.endpoint] == nil {
            guard case .bonjour(let txt) = result.metadata, let announcement = StationAnnouncement(txt: txt.dictionary) else { continue }
            let endpoint = result.endpoint, interfaces = result.interfaces
            tasks[endpoint] = Task { [weak self] in
                let station = await Self.verify(endpoint, on: interfaces, announcement)
                guard let self, !Task.isCancelled else { return }
                self.found[endpoint] = station
                self.publish()
            }
        }
        publish()
    }

    private func publish() {
        var seen = Set<String>()
        stations = found.values.sorted { ($0.label, $0.address.origin) < ($1.label, $1.address.origin) }.filter { seen.insert($0.id).inserted }
    }

    private nonisolated static func verify(_ endpoint: NWEndpoint, on interfaces: [NWInterface], _ announcement: StationAnnouncement) async -> DiscoveredStation? {
        guard let (host, port) = await resolve(endpoint, on: interfaces) else { return nil }
        let address = StationAddress(isSecure: announcement.isSecure, host: host, port: port)
        let client = StationClient(address: address, pinned: nil)
        do {
            let identity = try await client.identity()
            guard identity.instanceID == announcement.instanceID else { return nil }
            let name = try? await client.displayName()
            return DiscoveredStation(id: identity.instanceID, address: address, label: name ?? announcement.fallbackLabel,
                                     hostVersion: identity.hostVersion, untrustedCertificate: nil)
        } catch StationError.connection(.certificateUntrusted(let certificate)) {
            // Self-signed stations are the usual HTTPS setup on a LAN. The identity
            // is checked after the user confirmed the certificate.
            return DiscoveredStation(id: announcement.instanceID, address: address, label: announcement.fallbackLabel,
                                     hostVersion: "", untrustedCertificate: certificate)
        } catch {
            return nil
        }
    }

    /// Resolves an announced service to an address that can be saved.
    ///
    /// A station is often announced on several links at once. Each is tried on its
    /// own, because the system may prefer one with a self-assigned address, such
    /// as a USB cable between the two devices, that stops working with that link.
    private nonisolated static func resolve(_ endpoint: NWEndpoint, on interfaces: [NWInterface]) async -> (String, UInt16)? {
        let rank: [NWInterface.InterfaceType: Int] = [.wifi: 0, .wiredEthernet: 1]
        // The system's own choice comes last, for a link that cannot be required by itself.
        let links = interfaces.sorted { (rank[$0.type] ?? 2, $0.index) < (rank[$1.type] ?? 2, $1.index) } + [NWInterface?.none]
        for version in [NWProtocolIP.Options.Version.v4, .v6] {
            let found = await withTaskGroup(of: (Int, String, UInt16)?.self) { group -> [(Int, String, UInt16)] in
                for (index, link) in links.enumerated() {
                    group.addTask {
                        guard let (host, port) = await connect(to: endpoint, version: version, on: link), let name = savableHost(host) else { return nil }
                        return (index, name, port)
                    }
                }
                var found: [(Int, String, UInt16)] = []
                for await case let result? in group { found.append(result) }
                return found
            }
            if let best = found.min(by: { $0.0 < $1.0 }) { return (best.1, best.2) }
        }
        return nil
    }

    /// The address without its interface scope, or nil when it only works on one link or on this device.
    nonisolated static func savableHost(_ host: NWEndpoint.Host) -> String? {
        // Compared as bytes: a resolved address carries its interface, which `isLoopback` takes into account.
        let bytes: [UInt8], text: String
        switch host {
        case .ipv4(let address): (bytes, text) = ([UInt8](address.rawValue), "\(address)")
        case .ipv6(let address): (bytes, text) = ([UInt8](address.rawValue), "\(address)")
        default: return nil
        }
        let isLocal = bytes.count == 4
            ? bytes[0] == 127 || (bytes[0] == 169 && bytes[1] == 254)
            : bytes == [UInt8](IPv6Address.loopback.rawValue) || (bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80)
        return isLocal ? nil : text.components(separatedBy: "%")[0]
    }

    private nonisolated static func connect(to endpoint: NWEndpoint, version: NWProtocolIP.Options.Version, on interface: NWInterface?) async -> (NWEndpoint.Host, UInt16)? {
        let parameters = NWParameters.tcp
        parameters.requiredInterface = interface
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = version
        let connection = NWConnection(to: endpoint, using: parameters)
        let queue = DispatchQueue(label: "tx5dr.resolve")
        return await withCheckedContinuation { continuation in
            var settled = false
            let settle: ((NWEndpoint.Host, UInt16)?) -> Void = { result in
                guard !settled else { return }
                settled = true
                connection.cancel()
                continuation.resume(returning: result)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard case .hostPort(let host, let port)? = connection.currentPath?.remoteEndpoint else { return settle(nil) }
                    settle((host, port.rawValue))
                case .failed, .cancelled, .waiting: settle(nil)
                default: break
                }
            }
            queue.asyncAfter(deadline: .now() + 3) { settle(nil) }
            connection.start(queue: queue)
        }
    }
}
