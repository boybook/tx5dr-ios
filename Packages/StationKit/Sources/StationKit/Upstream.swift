import CryptoKit
import Foundation
import Network
import Security

public struct CertificateSummary: Equatable, Sendable {
    public let fingerprint: CertificateFingerprint
    public let subject: String?
}

public enum UpstreamError: Error, Equatable {
    /// The system does not trust the certificate and none is pinned.
    case certificateUntrusted(CertificateSummary)
    /// The pinned station now presents another certificate.
    case certificateChanged(expected: CertificateFingerprint, actual: CertificateSummary)
    /// The user has not allowed this app to use the local network.
    case localNetworkDenied
    case timedOut
    case unreachable(String)
}

/// Opens verified connections to a station. A connection is handed over only
/// after the certificate check, so nothing is ever sent to an unverified peer.
struct Upstream: Sendable {
    let address: StationAddress
    let pinned: CertificateFingerprint?

    private final class Verdict: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: UpstreamError?
        var error: UpstreamError? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    /// `completion` runs once on `queue`. Cancel the returned connection to give up early.
    @discardableResult
    func connect(on queue: DispatchQueue, timeout: TimeInterval = 8,
                 completion: @escaping (Result<NWConnection, UpstreamError>) -> Void) -> NWConnection {
        let verdict = Verdict()
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        // A station that disappeared is noticed within half a minute.
        tcp.keepaliveIdle = 15
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        let parameters = NWParameters(tls: address.isSecure ? tlsOptions(verdict, queue: queue) : nil, tcp: tcp)
        // The station must see the address the user chose, not one from a system proxy.
        parameters.preferNoProxies = true
        let connection = NWConnection(host: NWEndpoint.Host(address.host), port: NWEndpoint.Port(rawValue: address.port)!, using: parameters)

        var settled = false
        let settle: (Result<NWConnection, UpstreamError>) -> Void = { result in
            guard !settled else { return }
            settled = true
            connection.stateUpdateHandler = nil
            if case .failure = result { connection.cancel() }
            completion(result)
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                settle(.success(connection))
            case .waiting(let error):
                if connection.currentPath?.unsatisfiedReason == .localNetworkDenied {
                    settle(.failure(.localNetworkDenied))
                } else {
                    settle(.failure(verdict.error ?? .unreachable("\(error)")))
                }
            case .failed(let error):
                settle(.failure(verdict.error ?? .unreachable("\(error)")))
            case .cancelled:
                settle(.failure(.unreachable("cancelled")))
            default:
                break
            }
        }
        queue.asyncAfter(deadline: .now() + timeout) { settle(.failure(verdict.error ?? .timedOut)) }
        connection.start(queue: queue)
        return connection
    }

    private func tlsOptions(_ verdict: Verdict, queue: DispatchQueue) -> NWProtocolTLS.Options {
        let options = NWProtocolTLS.Options()
        // HTTP/2 is never offered: the gateway forwards HTTP/1.1 only.
        sec_protocol_options_add_tls_application_protocol(options.securityProtocolOptions, "http/1.1")
        let pinned = pinned
        sec_protocol_options_set_verify_block(options.securityProtocolOptions, { _, secTrust, complete in
            let trust = sec_trust_copy_ref(secTrust).takeRetainedValue()
            guard let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
                complete(false)
                return
            }
            let summary = CertificateSummary(
                fingerprint: CertificateFingerprint(digest: SHA256.hash(data: SecCertificateCopyData(leaf) as Data)),
                subject: SecCertificateCopySubjectSummary(leaf) as String?
            )
            if let pinned {
                if summary.fingerprint != pinned { verdict.error = .certificateChanged(expected: pinned, actual: summary) }
                complete(summary.fingerprint == pinned)
                return
            }
            let trusted = SecTrustEvaluateWithError(trust, nil)
            if !trusted { verdict.error = .certificateUntrusted(summary) }
            complete(trusted)
        }, queue)
        return options
    }
}
