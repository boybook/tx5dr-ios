import Foundation
import Observation
import StationKit
import WebKit

/// The saved stations and the search for nearby ones.
@MainActor @Observable
final class StationLibrary {
    private(set) var profiles: [StationProfile]
    let discovery = StationDiscovery()
    @ObservationIgnored private let store: StationProfileStore

    init(file: URL = .applicationSupportDirectory.appending(path: "stations.json")) {
        store = StationProfileStore(file: file)
        profiles = store.load()
    }

    /// Nearby stations that are not saved yet.
    var nearby: [DiscoveredStation] {
        discovery.stations.filter { station in
            !profiles.contains { $0.instanceID == station.id || $0.address == station.address }
        }
    }

    /// Where a saved station answers now, when that is not its saved address.
    func newAddress(of profile: StationProfile) -> StationAddress? {
        discovery.stations.first(where: profile.canMove)?.address
    }

    func makeProfile(label: String, address: StationAddress) -> StationProfile? {
        GatewayPorts.allocate(used: profiles.map(\.gatewayPort)).map {
            StationProfile(label: label, address: address, gatewayPort: $0)
        }
    }

    func save(_ profile: StationProfile) throws {
        var updated = profiles
        if let index = updated.firstIndex(where: { $0.id == profile.id }) { updated[index] = profile } else { updated.append(profile) }
        try store.save(updated)
        profiles = updated
    }

    func save(_ profile: StationProfile, change: CredentialChange, previous: StationCredential?) throws {
        switch change {
        case .keep: return try save(profile)
        case .replace(let credential): try CredentialVault.store(credential, for: profile.id)
        case .remove: try CredentialVault.store(nil, for: profile.id)
        }
        do { try save(profile) } catch {
            try CredentialVault.store(previous, for: profile.id)
            throw error
        }
    }

    func remove(_ profile: StationProfile) throws {
        let updated = profiles.filter { $0.id != profile.id }
        try CredentialVault.store(nil, for: profile.id)
        try StationSignOut.finish(profile.id)
        try store.save(updated)
        profiles = updated
        removeUnusedPageData()
    }

    /// Deletes the page data, sign-in included, of stations that are not saved
    /// any more. Data still in use when its station is removed goes at the next launch.
    func removeUnusedPageData() {
        // WebKit's functions for stored data crash in a process that has not used
        // WebKit yet, as when a station is removed right after launch. Any store sets it up.
        _ = WKWebsiteDataStore.nonPersistent()
        Task {
            for id in await WKWebsiteDataStore.allDataStoreIdentifiers where !profiles.contains(where: { $0.id == id }) {
                try? await WKWebsiteDataStore.remove(forIdentifier: id)
            }
        }
    }
}
