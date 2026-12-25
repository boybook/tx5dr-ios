import SwiftUI

@main
struct TX5DRApp: App {
    @State private var library = StationLibrary()

    var body: some Scene {
        WindowGroup {
            StationListView().environment(library)
        }
    }
}
