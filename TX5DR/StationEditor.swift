import StationKit
import SwiftUI

/// Adds or edits a station: check the address, confirm its certificate if needed, then name it and sign in.
struct StationEditor: View {
    enum Mode: Identifiable {
        case new(String?)
        case edit(StationProfile)

        var id: String {
            switch self {
            case .new: "new"
            case .edit(let profile): profile.id.uuidString
            }
        }
    }

    private enum SignIn: Hashable { case token, password }

    /// A station that answered at the entered address.
    private struct Checked: Equatable {
        let address: StationAddress
        let pinned: CertificateFingerprint?
        let identity: StationIdentity
    }

    let mode: Mode
    let onSave: (StationProfile) -> Void

    @Environment(StationLibrary.self) private var library
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dismiss) private var dismiss
    @FocusState private var addressFocused: Bool
    @State private var draftPin: CertificateFingerprint?
    @State private var addressText = ""
    @State private var label = ""
    @State private var signIn = SignIn.token
    @State private var automatic = false
    @State private var saved: StationCredential?
    @State private var pendingToken: String?
    @State private var target: StationAddress?
    @State private var draftIdentity: StationIdentity?
    @State private var confirmRemoval = false
    @State private var confirmSignOut = false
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
            ScrollViewReader { reader in
                Form {
                    if checked == nil {
                        addressSection
                    }
                    if let problem {
                        StationProblemSection(problem: problem) { check(trusting: $0) }
                    }
                    if let checked { detailSections(checked) }
                    if editing != nil {
                        Section {
                            Button("Sign out", role: .destructive) { confirmSignOut = true }
                                .accessibilityIdentifier("signOut")
                        } footer: {
                            Text("Sign out on this device to stop automatic sign-in and clear the station’s web session. Your preferences are kept.")
                        }
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: problem?.certificateReview) { _, review in
                    guard review != nil else { return }
                    addressFocused = false
                    withAnimation { reader.scrollTo("certificateReview", anchor: .top) }
                }
                .onChange(of: automatic) { scrollToCredentials(reader) }
                .onChange(of: signIn) { scrollToCredentials(reader) }
                .task(id: verticalSizeClass) {
                    guard verticalSizeClass == .compact, automatic || problem?.certificateReview != nil else { return }
                    // Let the form settle at its new height before moving the active fields into view.
                    do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                    if problem?.certificateReview != nil {
                        reader.scrollTo("certificateReview", anchor: .top)
                    } else {
                        scrollToCredentials(reader)
                    }
                }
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
                        Button(isNew ? LocalizedStringKey("Add and open") : LocalizedStringKey("Save")) {
                            if change == .remove { confirmRemoval = true } else { save() }
                        }.disabled(!canSave).accessibilityIdentifier("saveStation")
                    } else if problem?.certificateReview == nil {
                        Button(problem == .unreachable ? LocalizedStringKey("Try again") : LocalizedStringKey("Connect")) {
                            check()
                        }
                        .disabled(addressText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("connectStation")
                    }
                }
            }
            .sheet(isPresented: $scanning) {
                if let checked {
                    ScannerSheet(tokenFor: checked.address) { scannedToken in
                        scanning = false
                        guard self.checked == checked, automatic, signIn == .token else { return }
                        pendingToken = scannedToken
                        token = scannedToken
                        problem = nil
                    }
                } else {
                    ScannerSheet { text in
                        scanning = false
                        resetDraft()
                        problem = nil
                        addressText = text
                        check()
                    }
                }
            }
            .alert("Turn off automatic sign-in?", isPresented: $confirmRemoval) {
                Button("Cancel", role: .cancel) { apply(saved) }
                Button("Turn off", role: .destructive) { save() }
            } message: {
                Text("The saved credential will be removed. The station page may stay signed in.")
            }
            .alert("Sign out on this device?", isPresented: $confirmSignOut) {
                Button("Cancel", role: .cancel) {}
                Button("Sign out", role: .destructive) {
                    guard let editing else { return }
                    run {
                        do { try await StationSignOut.clear(editing) }
                        catch { checked = nil; throw StationProblem.signOutFailed }
                        dismiss()
                    }
                }
            } message: {
                Text("This stops automatic sign-in and clears the web session. Unsaved edits will be discarded.")
            }
            .alert("The station could not be saved", isPresented: $saveFailed) {}
        }
        .interactiveDismissDisabled(busy)
        .onAppear(perform: prepare)
        .onDisappear { work?.cancel() }
    }

    private func scrollToCredentials(_ reader: ScrollViewProxy) {
        guard automatic, !busy, checked != nil else { return }
        withAnimation { reader.scrollTo("credentials", anchor: .top) }
    }

    private var isNew: Bool { if case .new = mode { true } else { false } }
    private var editing: StationProfile? { if case .edit(let profile) = mode { profile } else { nil } }

    @ViewBuilder private var addressSection: some View {
        Section {
            TextField("Address", text: $addressText, prompt: Text(verbatim: "192.168.1.10:8076"))
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($addressFocused)
                .submitLabel(problem?.certificateReview == nil ? .go : .done)
                .onSubmit { check() }
                .accessibilityLabel("Address")
                .accessibilityIdentifier("address")
                .onChange(of: addressText) {
                    if let target, addressText != target.origin { resetDraft() }
                    invalidAddress = false
                    problem = nil
                }
            if problem?.certificateReview == nil {
                Button("Scan QR code", systemImage: "qrcode.viewfinder") { scanning = true }
            }
        } header: {
            Text("Address")
        } footer: {
            if invalidAddress {
                Text("Enter a host name or IP address, optionally with a port.").foregroundStyle(.red)
            } else if verticalSizeClass != .compact && problem?.certificateReview == nil {
                Text("Enter the TX-5DR web address or paste a share link.")
            }
        }
        if problem == nil && !busy {
            Section("Where is the QR code?") { StationGuide().padding(.vertical, 6) }
        }
    }

    @ViewBuilder private func detailSections(_ checked: Checked) -> some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Station verified").font(.headline)
                    Text(verbatim: checked.address.origin).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Change address") { self.checked = nil; problem = nil }
                    .buttonStyle(.borderless).font(.subheadline).layoutPriority(1)
            }
        }
        Section {
            TextField("Name", text: $label).accessibilityIdentifier("name")
        } header: { Text("Name") } footer: {
            switch checked.identity.access {
            case .open: Label("Authentication is off. This station can be operated without signing in.", systemImage: "lock.open")
            case .guestAvailable: Label("View without signing in. For more permissions, sign in on the station page.", systemImage: "eye")
            case .loginRequired: Label("Sign-in required. You can sign in after opening the station.", systemImage: "lock")
            }
        }
        if checked.identity.authEnabled {
            Section {
                Toggle("Automatic sign-in", isOn: $automatic)
                    .accessibilityIdentifier("automaticSignIn")
                    .id("credentials")
                if automatic {
                    Picker("Sign in with", selection: $signIn) {
                        Text("Token").tag(SignIn.token)
                        Text("Password").tag(SignIn.password)
                    }
                    .pickerStyle(.segmented)
                    switch signIn {
                    case .token:
                        SecureField("Access token", text: $token).accessibilityIdentifier("token")
                        Button("Scan token QR code", systemImage: "qrcode.viewfinder") { scanning = true }
                            .accessibilityIdentifier("scanToken")
                        if let pendingToken, pendingToken == token {
                            Label("Access token filled in from the QR code.", systemImage: "checkmark.circle.fill")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else {
                            Text("On the computer, click the link icon next to UTC. Turn on “Auto sign-in via QR” in Network Access and select the token to share.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    case .password:
                        TextField("Username", text: $username).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("Password", text: $password).textContentType(.password)
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if automatic {
                        Text("Saved in Keychain for automatic sign-in. On older stations, use Sign out in the app to stop it.")
                    } else if isNew {
                        Text("Turn on to save credentials on this device and sign in when connecting.")
                    } else {
                        Text("The app won’t sign in for you. The station page can keep its own session.")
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
        guard automatic, checked?.identity.authEnabled == true else { return nil }
        switch signIn {
        case .token: return .token(token.trimmingCharacters(in: .whitespacesAndNewlines))
        case .password: return .password(username: username.trimmingCharacters(in: .whitespaces), password: password)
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
            addressText = address
            check()
        case .edit(let profile):
            guard addressText.isEmpty else { return }
            addressText = profile.address.origin
            label = profile.label
            if StationSignOut.pending(profile.id) { problem = .signOutFailed; return }
            check()
        }
    }

    private var change: CredentialChange {
        CredentialChange(authEnabled: checked?.identity.authEnabled == true, saved: saved, selected: credential)
    }

    private func apply(_ value: StationCredential?) {
        automatic = value != nil
        token = ""
        username = ""
        password = ""
        switch value {
        case .token(let shared): (signIn, token) = (.token, shared)
        case .password(let user, let secret): (signIn, username, password) = (.password, user, secret)
        case nil: signIn = .token
        }
    }

    private func resetDraft() {
        checked = nil
        target = nil
        draftPin = nil
        pendingToken = nil
        draftIdentity = nil
        apply(nil)
        if isNew { label = "" }
    }

    private func check(trusting fingerprint: CertificateFingerprint? = nil) {
        addressFocused = false
        guard !busy else { return }
        // Keyboard submission and toolbar retries must never bypass the review.
        guard fingerprint == problem?.certificateReview?.presented else { return }
        guard let input = try? StationInput.parse(addressText) else {
            invalidAddress = true
            return
        }
        if let fingerprint {
            guard input.address == target else { return }
            draftPin = fingerprint
        }
        // A share link's token moves out of the visible address field.
        if input.address != target || input.token != nil {
            resetDraft()
            target = input.address
            pendingToken = input.token
        }
        if let editing, StationSignOut.pending(editing.id) { problem = .signOutFailed; return }
        checked = nil
        if addressText != input.address.origin { addressText = input.address.origin }
        let pinned = draftPin ?? (editing?.address == input.address ? editing?.pinnedFingerprint : nil)
        run {
            let client = StationClient(address: input.address, pinned: pinned)
            let identity = try await client.identity()
            try Task.checkCancellation()
            if let known = editing?.instanceID, known != identity.instanceID { throw StationProblem.differentStation }
            if let draftIdentity, draftIdentity.instanceID != identity.instanceID {
                resetDraft()
                throw StationProblem.differentStation
            }
            if draftIdentity?.authEnabled != identity.authEnabled {
                if let editing { saved = try CredentialVault.credential(for: editing.id) }
                if !identity.authEnabled { pendingToken = nil }
                apply(identity.initialCredential(sharedToken: pendingToken, saved: saved))
                draftIdentity = identity
            }
            if label.isEmpty {
                let name = try? await client.displayName()
                try Task.checkCancellation()
                label = name ?? input.address.host
            }
            checked = Checked(address: input.address, pinned: pinned, identity: identity)
        }
    }

    private func save() {
        guard let checked else { return }
        let change = change
        run {
            if case .replace(let credential) = change {
                let client = StationClient(address: checked.address, pinned: checked.pinned)
                let current = try await client.identity()
                try Task.checkCancellation()
                guard current.instanceID == checked.identity.instanceID else { throw StationProblem.differentStation }
                guard current.authEnabled else {
                    resetDraft()
                    throw StationProblem.authenticationChanged
                }
                _ = try await client.logIn(credential)
            }
            try Task.checkCancellation()
            guard var profile = editing ?? library.makeProfile(label: label, address: checked.address) else { saveFailed = true; return }
            profile.label = label.trimmingCharacters(in: .whitespaces)
            profile.address = checked.address
            profile.pinnedFingerprint = checked.pinned
            profile.instanceID = checked.identity.instanceID
            profile.hostVersion = checked.identity.hostVersion
            do {
                try library.save(profile, change: change, previous: saved)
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
            do { try await operation() } catch {
                guard !Task.isCancelled else { return }
                let failure = StationProblem(error)
                // A certificate can also change between checking and saving.
                if failure.certificateReview != nil { checked = nil }
                problem = failure
            }
            busy = false
        }
    }
}
