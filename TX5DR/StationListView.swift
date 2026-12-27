import StationKit
import SwiftUI

struct StationListView: View {
    @Environment(StationLibrary.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var colorScheme
    @State private var searchSettled = false
    @State private var scanning = false
    @State private var scanned: String?
    @State private var helping = false
    @State private var editor: StationEditor.Mode?
    @State private var open: StationProfile?
    @State private var pendingOpen: StationProfile?
    @State private var removing: StationProfile?
    @State private var removalFailed = false

    var body: some View {
        NavigationStack {
            Group {
                if library.profiles.isEmpty {
                    StationWelcome(scan: { scanning = true }, enterAddress: { editor = .new(nil) }, help: { helping = true }) {
                        nearbyRows
                    }
                } else {
                    List {
                        Section("My stations") {
                            ForEach(library.profiles) { profile in savedRow(profile) }
                        }
                        Section {
                            nearbyRows
                        } header: { Text("On this network") } footer: {
                            Button("Connection help") { helping = true }
                        }
                    }
                }
            }
            .navigationTitle("Stations")
            .toolbar {
                Button("Add station", systemImage: "plus") { editor = .new(nil) }
            }
        }
        .sheet(isPresented: $helping) { StationHelp() }
        .sheet(isPresented: $scanning, onDismiss: {
            if let scanned {
                editor = .new(scanned)
                self.scanned = nil
            }
        }) {
            ScannerSheet { value in
                scanned = value
                scanning = false
            }
        }
        .sheet(item: $editor, onDismiss: { open = pendingOpen; pendingOpen = nil }) { mode in
            StationEditor(mode: mode) { saved in if case .new = mode { pendingOpen = saved } }
        }
        .fullScreenCover(item: $open) { StationView(profile: $0, systemScheme: colorScheme) }
        .confirmationDialog("Remove this station?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { profile in
            Button("Remove", role: .destructive) {
                do { try library.remove(profile) } catch { removalFailed = true }
            }
        } message: { _ in
            Text("Its saved sign-in and page data are deleted from this device. The station itself is not affected.")
        }
        .alert("The station could not be removed", isPresented: $removalFailed) {}
        .task { library.removeUnusedPageData() }
        .task(id: library.discovery.status) {
            searchSettled = false
            guard library.discovery.status == .searching else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            searchSettled = true // Discovery continues while the list is visible.
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active: if open == nil { library.discovery.start() }
            case .background: library.discovery.stop()
            default: break
            }
        }
        .onChange(of: open) { _, station in if station == nil { library.discovery.start() } }
    }

    private func savedRow(_ profile: StationProfile) -> some View {
        Button { open = profile } label: {
            StationRow(title: profile.label, subtitle: profile.address.hostHeader, isSecure: profile.address.isSecure)
        }
        .swipeActions {
            // Not marked destructive: the list would take the row out at once, before the question is answered.
            Button("Remove", systemImage: "trash") { removing = profile }.tint(.red)
            Button("Edit", systemImage: "pencil") { editor = .edit(profile) }
        }
        .contextMenu {
            Button("Edit", systemImage: "pencil") { editor = .edit(profile) }
            Button("Remove", systemImage: "trash", role: .destructive) { removing = profile }
        }
    }

    @ViewBuilder private var nearbyRows: some View {
        let firstRun = library.profiles.isEmpty
        let nearby = library.nearby
        ForEach(nearby) { station in
            if firstRun && station.id != nearby.first?.id { Divider().padding(.leading, 52) }
            Button { editor = .new(station.address.origin) } label: {
                StationRow(title: station.label, subtitle: station.address.hostHeader,
                           isSecure: station.address.isSecure, adding: firstRun)
                    .padding(firstRun ? 16 : 0)
                    .contentShape(.rect)
            }
        }
        Group {
            switch library.discovery.status {
            case .denied:
                VStack(alignment: .leading, spacing: 8) {
                    ProblemText(problem: .localNetworkDenied)
                    Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                }
            case .failed:
                Button("Search again", systemImage: "arrow.clockwise") { library.discovery.stop(); library.discovery.start() }
            case .idle, .searching:
                if nearby.isEmpty {
                    HStack(spacing: 10) {
                        if searchSettled {
                            Label("No stations found yet", systemImage: "antenna.radiowaves.left.and.right")
                                .foregroundStyle(.secondary)
                        } else {
                            ProgressView()
                            Text("Searching the local network…").foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
            }
        }
        .padding(firstRun ? 16 : 0)
    }
}

private struct StationRow: View {
    let title: String
    let subtitle: String
    let isSecure: Bool
    var adding = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: adding ? 8 : 12) {
            Image(systemName: "antenna.radiowaves.left.and.right").foregroundStyle(Color.accentColor).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Color.primary)
                HStack(spacing: 4) {
                    if isSecure { Image(systemName: "lock.fill").accessibilityLabel("Encrypted") }
                    Text(subtitle).multilineTextAlignment(.leading)
                }
                .font(.footnote).foregroundStyle(Color.secondary)
            }
            Spacer(minLength: 0)
            if adding && !typeSize.isAccessibilitySize {
                Text("Review and add").font(.subheadline).foregroundStyle(.tint).layoutPriority(1)
            }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(.tertiaryLabel))
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
