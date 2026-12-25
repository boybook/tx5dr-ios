import StationKit
import SwiftUI

/// Adds or edits a station: check the address, confirm its certificate if needed, then name it and sign in.
struct StationEditor: View {
    enum Mode: Identifiable {
        case new(StationAddress?)
        case edit(StationProfile)

        var id: String {
            switch self {
            case .new(let address): "new \(address?.origin ?? "")"
            case .edit(let profile): profile.id.uuidString
            }
        }
    }

    private enum SignIn: Hashable { case token, password, page }

    /// A station that answered at the entered address.
    private struct Checked: Equatable {
        let address: StationAddress
        let pinned: CertificateFingerprint?
        let identity: StationIdentity
    }

    let mode: Mode
    let onSave: (StationProfile) -> Void

    @Environment(StationLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var addressText = ""
    @State private var label = ""
    @State private var signIn = SignIn.token
    @State private var token = ""
    @State private var username = ""
    @State private var password = ""
    @State private var checked: Checked?
    @State private var problem: StationProblem?
    @State private var invalidAddress = false
    @State private var busy = false
    @State private var scanning = false
    @State private var saveFailed = false
    @State private var work: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                addressSection
                if let problem { problemSection(problem) }
                if let checked { detailSections(checked) }
            }
            .disabled(busy)
            .navigationTitle(isNew ? "Add station" : "Edit station")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else if checked != nil {
                        Button("Save") { save() }.disabled(!canSave)
                    } else {
                        Button("Connect") { check() }.disabled(addressText.isEmpty)
                    }
                }
            }
            .sheet(isPresented: $scanning) {
                ScannerSheet { text in
                    scanning = false
                    addressText = text
                    check()
                }
            }
            .alert("The station could not be saved", isPresented: $saveFailed) {}
        }
        .interactiveDismissDisabled(busy)
        .onAppear(perform: prepare)
        .onDisappear { work?.cancel() }
    }

    private var isNew: Bool { if case .new = mode { true } else { false } }
    private var editing: StationProfile? { if case .edit(let profile) = mode { profile } else { nil } }

    private var addressSection: some View {
        Section {
            TextField("Address", text: $addressText, prompt: Text(verbatim: "192.168.1.10:8076"))
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.go).onSubmit { check() }
                .accessibilityLabel("Address")
                .accessibilityIdentifier("address")
                .onChange(of: addressText) {
                    if let checked, (try? StationInput.parse(addressText).address) != checked.address { self.checked = nil }
                    invalidAddress = false
                    problem = nil
                }
            Button("Scan QR code", systemImage: "qrcode.viewfinder") { scanning = true }
        } header: {
            Text("Address")
        } footer: {
            if invalidAddress {
                Text("Enter a host name or IP address, optionally with a port.").foregroundStyle(.red)
            } else {
                Text("The QR code is in the station's settings, under user management. It also signs you in.")
            }
        }
    }

    @ViewBuilder private func problemSection(_ problem: StationProblem) -> some View {
        Section {
            ProblemText(problem: problem)
            switch problem {
            case .certificateUntrusted(let certificate):
                FingerprintView(title: "SHA-256 fingerprint", fingerprint: certificate.fingerprint)
                Button("Trust this certificate") { check(trusting: certificate.fingerprint) }
            case .certificateChanged(let old, let new):
                FingerprintView(title: "Trusted before", fingerprint: old)
                FingerprintView(title: "Presented now", fingerprint: new.fingerprint)
                Button("Trust the new certificate", role: .destructive) { check(trusting: new.fingerprint) }
            default:
                EmptyView()
            }
        }
    }

    @ViewBuilder private func detailSections(_ checked: Checked) -> some View {
        Section("Name") {
            TextField("Name", text: $label).accessibilityIdentifier("name")
        }
        if checked.identity.authEnabled {
            Section {
                Picker("Sign in with", selection: $signIn) {
                    Text("Token").tag(SignIn.token)
                    Text("Password").tag(SignIn.password)
                    Text("Web page").tag(SignIn.page)
                }
                .pickerStyle(.segmented)
                switch signIn {
                case .token:
                    SecureField("Access token", text: $token).accessibilityIdentifier("token")
                case .password:
                    TextField("Username", text: $username).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Password", text: $password).textContentType(.password)
                case .page:
                    EmptyView()
                }
            } header: {
                Text("Sign in")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    switch signIn {
                    case .page: Text("Sign in on the station's own page. You will need to sign in again when it expires.")
                    default: Text("Stored in this device's Keychain and used to keep you signed in.")
                    }
                    if !checked.address.isSecure, !checked.address.isPrivateNetwork {
                        Label("This connection is not encrypted. Others on the way can read your sign-in. Use HTTPS or a VPN.", systemImage: "lock.open.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    private var credential: StationCredential? {
        guard checked?.identity.authEnabled == true else { return nil }
        switch signIn {
        case .token: return .token(token.trimmingCharacters(in: .whitespacesAndNewlines))
        case .password: return .password(username: username.trimmingCharacters(in: .whitespaces), password: password)
        case .page: return nil
        }
    }

    private var canSave: Bool {
        guard !label.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        return switch credential {
        case .token(let token): !token.isEmpty
        case .password(let username, let password): !username.isEmpty && !password.isEmpty
        case nil: true
        }
    }

    private func prepare() {
        switch mode {
        case .new(let address):
            guard let address, addressText.isEmpty else { return }
            addressText = address.origin
            check()
        case .edit(let profile):
            guard addressText.isEmpty else { return }
            addressText = profile.address.origin
            label = profile.label
            switch CredentialVault.credential(for: profile.id) {
            case .token(let saved): (signIn, token) = (.token, saved)
            case .password(let user, let saved): (signIn, username, password) = (.password, user, saved)
            case nil: signIn = .page
            }
            check()
        }
    }

    private func check(trusting fingerprint: CertificateFingerprint? = nil) {
        guard let input = try? StationInput.parse(addressText) else {
            invalidAddress = true
            return
        }
        // A share link's token moves out of the visible address field.
        if let shared = input.token { (signIn, token) = (.token, shared) }
        if addressText != input.address.origin { addressText = input.address.origin }
        let pinned = fingerprint ?? (editing?.address == input.address ? editing?.pinnedFingerprint : nil)
        run {
            let client = StationClient(address: input.address, pinned: pinned)
            let identity = try await client.identity()
            if label.isEmpty { label = (try? await client.displayName()) ?? input.address.host }
            try Task.checkCancellation()
            checked = Checked(address: input.address, pinned: pinned, identity: identity)
        }
    }

    private func save() {
        guard let checked else { return }
        let credential = credential
        run {
            if let credential { _ = try await StationClient(address: checked.address, pinned: checked.pinned).logIn(credential) }
            try Task.checkCancellation()
            guard var profile = editing ?? library.makeProfile(label: label, address: checked.address) else { saveFailed = true; return }
            profile.label = label.trimmingCharacters(in: .whitespaces)
            profile.address = checked.address
            profile.pinnedFingerprint = checked.pinned
            profile.instanceID = checked.identity.instanceID
            profile.hostVersion = checked.identity.hostVersion
            do {
                try CredentialVault.store(credential, for: profile.id)
                try library.save(profile)
            } catch {
                saveFailed = true
                return
            }
            onSave(profile)
            dismiss()
        }
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        problem = nil
        busy = true
        work = Task {
            do { try await operation() } catch { if !Task.isCancelled { problem = StationProblem(error) } }
            busy = false
        }
    }
}
