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
    case authenticationChanged
    case signOutFailed
    case vaultFailed
    case automaticLoginRejected(guestAvailable: Bool)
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
        case is CredentialVault.Failure: .vaultFailed
        case StationError.credentialsRejected: .credentialsRejected
        case StationError.tooManyAttempts: .tooManyAttempts
        case is LocalGateway.StartError: .gatewayFailed
        default: .unexpected
        }
    }

    var certificateReview: CertificateReview? {
        switch self {
        case .certificateUntrusted(let certificate):
            CertificateReview(previous: nil, presented: certificate.fingerprint)
        case .certificateChanged(let old, let new):
            CertificateReview(previous: old, presented: new.fingerprint)
        default: nil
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
        case .authenticationChanged: "Station access changed"
        case .signOutFailed: "Sign-out is incomplete"
        case .vaultFailed: "Cannot access saved sign-in"
        case .automaticLoginRejected: "Automatic sign-in failed"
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
        case .differentStation: "The station at this address is not the one you saved. Your sign-in was not sent. Add it as a new station."
        case .authenticationChanged: "Connect again to check the station’s sign-in settings."
        case .signOutFailed: "Edit this station and choose Sign out again before connecting."
        case .vaultFailed: "Unlock this device and try again."
        case .automaticLoginRejected(true): "This station allows read-only viewing. Sign in on the station page or edit the saved sign-in."
        case .automaticLoginRejected(false): "Sign in on the station page or edit the saved sign-in."
        case .credentialsRejected: "The token or password is wrong, expired or revoked."
        case .tooManyAttempts: "The station is refusing sign-ins for a while. Try again later."
        case .gatewayFailed: "Close TX-5DR completely, then open it again."
        case .unexpected: "Try again."
        }
    }
}

struct CertificateReview: Equatable {
    let previous: CertificateFingerprint?
    let presented: CertificateFingerprint
}

/// Both an editor check and opening a saved station can pause for trust.
/// The inline action continues the interrupted operation with this exact pin.
struct StationProblemSection: View {
    let problem: StationProblem
    let trust: (CertificateFingerprint) -> Void
    @State private var confirmingChange = false

    var body: some View {
        Section {
            if let review = problem.certificateReview {
                let changed = review.previous != nil
                VStack(alignment: .leading, spacing: 8) {
                    Label(problem.title, systemImage: changed ? "exclamationmark.triangle.fill" : "shield.lefthalf.filled")
                        .font(.headline).foregroundStyle(changed ? Color.red : .orange)
                    Text(problem.detail).font(.subheadline).foregroundStyle(.secondary)
                }
                .id("certificateReview")
                if let previous = review.previous {
                    FingerprintView(title: "Trusted before", fingerprint: previous)
                    FingerprintView(title: "Presented now", fingerprint: review.presented)
                } else {
                    FingerprintView(title: "SHA-256 fingerprint", fingerprint: review.presented)
                }
                Button(role: changed ? .destructive : nil) {
                    if changed { confirmingChange = true } else { trust(review.presented) }
                } label: {
                    Group {
                        if changed { Text("Trust new certificate and continue") }
                        else { Text("Trust and continue") }
                    }
                    .font(.headline).multilineTextAlignment(.center).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .tint(changed ? .red : .accentColor)
                .accessibilityIdentifier("trustCertificate")
                .alert("Replace the trusted certificate?", isPresented: $confirmingChange) {
                    Button("Cancel", role: .cancel) {}
                    Button("Trust the new certificate", role: .destructive) { trust(review.presented) }
                } message: {
                    Text("Continue only if you have verified the new fingerprint with the station administrator.")
                }
            } else {
                ProblemText(problem: problem)
            }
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
            ViewThatFits(in: .horizontal) {
                lines(bytesPerLine: 16)
                lines(bytesPerLine: 8)
                lines(bytesPerLine: 4)
            }
            .font(.caption.monospaced())
            .textSelection(.enabled)
            .accessibilityLabel(Text(verbatim: fingerprint.description))
        }
    }

    // Keep byte pairs intact and align both fingerprints for comparison.
    private func lines(bytesPerLine: Int) -> some View {
        let bytes = fingerprint.description.split(separator: ":")
        let rows = stride(from: 0, to: bytes.count, by: bytesPerLine).map {
            bytes[$0...].prefix(bytesPerLine).joined(separator: ":")
        }
        return Text(verbatim: rows.joined(separator: "\n")).fixedSize()
    }
}
