import StationKit
import SwiftUI

/// Why a station cannot be used right now, as shown to the user.
enum StationProblem: Error, Equatable {
    case certificateUntrusted(CertificateSummary)
    case certificateChanged(old: CertificateFingerprint, new: CertificateSummary)
    case localNetworkDenied
    case unreachable
    case notAStation
    case redirected(String)
    case differentStation
    case credentialsRejected
    case tooManyAttempts
    case gatewayFailed
    case unexpected

    init(_ error: Error) {
        self = switch error {
        case let problem as StationProblem: problem
        case StationError.connection(.certificateUntrusted(let certificate)): .certificateUntrusted(certificate)
        case StationError.connection(.certificateChanged(let old, let new)): .certificateChanged(old: old, new: new)
        case StationError.connection(.localNetworkDenied): .localNetworkDenied
        case StationError.connection(.timedOut), StationError.connection(.unreachable): .unreachable
        case StationError.notAStation: .notAStation
        case StationError.redirected(let location): .redirected(location)
        case StationError.credentialsRejected: .credentialsRejected
        case StationError.tooManyAttempts: .tooManyAttempts
        case is LocalGateway.StartError: .gatewayFailed
        default: .unexpected
        }
    }

    /// Whether the station may simply have moved to another address. A certificate
    /// problem must be resolved on its own, not sidestepped.
    var suggestsMove: Bool {
        switch self {
        case .unreachable, .notAStation, .differentStation: true
        default: false
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .certificateUntrusted: "Confirm the station's certificate"
        case .certificateChanged: "The station's certificate has changed"
        case .localNetworkDenied: "Local network access is off"
        case .unreachable: "Can't reach the station"
        case .notAStation: "No TX-5DR station at this address"
        case .redirected: "The address redirects elsewhere"
        case .differentStation: "A different station answered"
        case .credentialsRejected: "Sign-in was rejected"
        case .tooManyAttempts: "Too many sign-in attempts"
        case .gatewayFailed: "Couldn't start the local connection"
        case .unexpected: "Something went wrong"
        }
    }

    var detail: LocalizedStringKey {
        switch self {
        case .certificateUntrusted: "iOS doesn't recognize it, which is normal for a self-signed certificate. Compare the fingerprint with the one in the station's settings before trusting it."
        case .certificateChanged: "This happens after the station's certificate was renewed, but also when something else answers in its place. Trust the new one only if you know why it changed."
        case .localNetworkDenied: "Allow TX-5DR to use the local network in Settings, then try again."
        case .unreachable: "Check that the station is running and that this device is on the same network or VPN."
        case .notAStation: "Check the address and port. Stations running an old version need an update first."
        case .redirected(let location): "Use the final address instead: \(location)"
        case .differentStation: "The station at this address is not the one you saved. Your sign-in was not sent. If you reinstalled the station, edit it and save again."
        case .credentialsRejected: "The token or password is wrong, expired or revoked."
        case .tooManyAttempts: "The station is refusing sign-ins for a while. Try again later."
        case .gatewayFailed: "Close TX-5DR completely, then open it again."
        case .unexpected: "Try again."
        }
    }
}

struct ProblemText: View {
    let problem: StationProblem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(problem.title, systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(.orange)
            Text(problem.detail).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

struct FingerprintView: View {
    let title: LocalizedStringKey
    let fingerprint: CertificateFingerprint

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(fingerprint.description).font(.caption.monospaced()).textSelection(.enabled)
        }
    }
}
