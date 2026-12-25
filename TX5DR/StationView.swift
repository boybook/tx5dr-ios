import SafariServices
import StationKit
import SwiftUI
import WebKit

struct StationView: View {
    let profile: StationProfile
    /// The appearance the user chose. The station's screen changes its own scheme to
    /// keep the status bar readable, and the pages must not follow that.
    let systemScheme: ColorScheme
    @Environment(StationLibrary.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @State private var connection: StationConnection?

    var body: some View {
        Group {
            if let connection {
                if connection.phase == .ready, let pages = connection.pages {
                    ImmersiveStationView(connection: connection, pages: pages, systemScheme: systemScheme)
                } else {
                    StationStatusView(connection: connection)
                }
            } else {
                Color(.systemBackground).ignoresSafeArea()
            }
        }
        .onAppear {
            guard connection == nil else { return }
            let created = StationConnection(profile: profile, library: library)
            connection = created
            created.open()
        }
        .onDisappear { connection?.close() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: connection?.suspend()
            case .active: connection?.resume()
            default: break
            }
        }
        .onChange(of: connection?.phase) { _, phase in
            // The search helps to find a station that moved; it is not needed once connected.
            if phase == .ready { library.discovery.stop() } else if scenePhase == .active { library.discovery.start() }
        }
    }
}

// MARK: - Pages

private struct ImmersiveStationView: View {
    @Bindable var connection: StationConnection
    @Bindable var pages: StationPages
    let systemScheme: ColorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @State private var backSwipe: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let layout = ImmersiveLayout(size: proxy.size, safeArea: proxy.safeAreaInsets, cornerInset: proxy.topLeadingCornerInset)
            ZStack(alignment: .topLeading) {
                pageStack(layout)
                floatingButton(layout)
            }
            .frame(width: layout.window.width, height: layout.window.height, alignment: .topLeading)
            .ignoresSafeArea()
            .background { WindowRadiusReader { pages.windowShape.radii = $0 } }
            .onChange(of: layout.corner, initial: true) { _, corner in pages.windowShape.corner = corner }
            .onChange(of: layout.cornerWithBack, initial: true) { _, corner in pages.windowShape.cornerWithBack = corner }
        }
        // The page moves its own focused field above the keyboard.
        .ignoresSafeArea(.keyboard)
        .preferredColorScheme(statusBarScheme)
        .background {
            Button("Reload") { pages.top?.webView.reload() }.keyboardShortcut("r", modifiers: .command).hidden()
        }
        .onChange(of: pages.wantsStationList) { _, wants in if wants { dismiss() } }
        .alert(pages.dialog?.message ?? "", isPresented: Binding(get: { pages.dialog != nil }, set: { if !$0 { pages.answerDialog(false) } }),
               presenting: pages.dialog) { dialog in
            Button("OK") { pages.answerDialog(true) }
            if dialog.isQuestion { Button("Cancel", role: .cancel) { pages.answerDialog(false) } }
        }
        .alert(connection.signInProblem?.title ?? "", isPresented: Binding(get: { connection.signInProblem != nil }, set: { if !$0 { connection.signInProblem = nil } }),
               presenting: connection.signInProblem) { _ in } message: { Text($0.detail) }
        .alert("The file could not be exported", isPresented: $pages.exportFailed) {}
        .sheet(item: $pages.exported, onDismiss: StationPages.removeExports) { ExportSheet(file: $0.url).preferredColorScheme(systemScheme) }
        .sheet(item: $pages.link) { SafariView(url: $0.url).ignoresSafeArea().preferredColorScheme(systemScheme) }
    }

    private func frame(of page: StationPages.Page?, in layout: ImmersiveLayout) -> CGRect {
        layout.frame(fillsWindow: page?.fillsWindow == true, hasBack: page.map(pages.canGoBack(on:)) ?? false)
    }

    private var edges: PageEdges? { pages.top?.edges }

    /// Light status bar text on a dark page and the other way round.
    private var statusBarScheme: ColorScheme? {
        edges.flatMap { PageEdges.dominant($0.top) }.map { $0.isLight ? .light : .dark }
    }

    /// Back, on the pages the station opened, is in the top left corner. The station
    /// list is reached from the page's own station menu; the button for it appears only
    /// when the page has none, or cannot be used because the station is gone.
    private func floatingButton(_ layout: ImmersiveLayout) -> some View {
        ZStack(alignment: .topLeading) {
            if pages.canGoBack {
                FloatingButton(title: "Back", systemImage: "chevron.backward") { pages.goBack() }
                    .keyboardShortcut("[", modifiers: .command)
                    .frame(height: ImmersiveLayout.backRow)
                    .offset(x: layout.back.x, y: layout.back.y)
                    .transition(.opacity)
            } else if pages.needsStationsButton || connection.isCutOff {
                let page = layout.page
                FloatingButton(title: "Stations", systemImage: "list.bullet") { dismiss() }
                    .padding(16)
                    .frame(width: page.width, height: page.height, alignment: .bottomLeading)
                    .offset(x: page.minX, y: page.minY)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: pages.canGoBack)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: pages.needsStationsButton || connection.isCutOff)
    }

    private func pageStack(_ layout: ImmersiveLayout) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(pages.stack) { page in
                let isTop = page.id == pages.top?.id
                let frame = frame(of: page, in: layout)
                ZStack(alignment: .topLeading) {
                    // Every page brings its own, because it lies on top of the pages below.
                    EdgeBackdrop(edges: page.edges, window: layout.window, page: frame)
                    WebPageView(webView: page.webView, scheme: systemScheme, isCovered: !isTop)
                        .overlay { if !page.hasLoaded { ProgressView() } }
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                }
                .offset(x: isTop ? backSwipe : 0)
                .transition(reduceMotion ? .opacity : .move(edge: .trailing))
            }
        }
        .animation(.snappy(duration: 0.3), value: pages.stack.map(\.id))
        .frame(width: layout.window.width, height: layout.window.height, alignment: .topLeading)
        .clipped()
        .modifier(EdgeSwipeBack(isEnabled: pages.stack.count > 1 && pages.top?.canGoBack == false, offset: $backSwipe) { pages.closeTop() })
    }
}

/// The standard circular control, floating over the page.
private struct FloatingButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    let action: () -> Void

    var body: some View {
        if #available(iOS 26, *) {
            button.buttonStyle(.glass).buttonBorderShape(.circle)
        } else {
            button.buttonStyle(.plain).background(.regularMaterial, in: .circle).shadow(color: .black.opacity(0.15), radius: 8, y: 2)
        }
    }

    private var button: some View {
        Button(action: action) {
            Image(systemName: systemImage).font(.title3.weight(.semibold)).frame(width: 32, height: 32).padding(padding)
        }
        .accessibilityLabel(Text(title))
        .hoverEffect(.highlight)
    }

    /// The glass style adds its own padding around the 44-point target.
    private var padding: CGFloat { if #available(iOS 26, *) { 0 } else { 8 } }
}

/// Swiping from the leading edge closes a window the page opened.
private struct EdgeSwipeBack: ViewModifier {
    let isEnabled: Bool
    @Binding var offset: CGFloat
    let action: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.gesture(EdgePan(isEnabled: isEnabled, offset: $offset, action: action))
        } else {
            content
        }
    }

    @available(iOS 18, *)
    private struct EdgePan: UIGestureRecognizerRepresentable {
        let isEnabled: Bool
        @Binding var offset: CGFloat
        let action: () -> Void

        func makeUIGestureRecognizer(context: Context) -> UIScreenEdgePanGestureRecognizer {
            let recognizer = UIScreenEdgePanGestureRecognizer()
            recognizer.edges = .left
            return recognizer
        }

        func updateUIGestureRecognizer(_ recognizer: UIScreenEdgePanGestureRecognizer, context: Context) {
            recognizer.isEnabled = isEnabled
        }

        func handleUIGestureRecognizerAction(_ recognizer: UIScreenEdgePanGestureRecognizer, context: Context) {
            let width = recognizer.view?.bounds.width ?? 1
            let distance = max(0, recognizer.translation(in: recognizer.view).x)
            switch recognizer.state {
            case .changed:
                offset = distance
            case .ended where distance + recognizer.velocity(in: recognizer.view).x * 0.2 > width / 2:
                withAnimation(.snappy(duration: 0.25)) { action() } completion: { offset = 0 }
            case .ended, .cancelled, .failed:
                withAnimation(.snappy(duration: 0.25)) { offset = 0 }
            default:
                break
            }
        }
    }
}

// MARK: - Sheets

private struct SafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

/// Offers a file the page exported.
private struct ExportSheet: View {
    let file: URL
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var failed = false

    var body: some View {
        VStack(spacing: 20) {
            Label(file.lastPathComponent, systemImage: "doc")
                .font(.headline).lineLimit(2).truncationMode(.middle)
            HStack(spacing: 12) {
                Button { saving = true } label: { Label("Save to Files", systemImage: "folder").frame(maxWidth: .infinity) }
                ShareLink(item: file) { Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
            }
            .buttonStyle(.bordered).controlSize(.large)
        }
        .padding(24)
        .frame(maxWidth: 460)
        .presentationDetents([.height(190)])
        .presentationDragIndicator(.visible)
        .fileMover(isPresented: $saving, file: file) { result in
            switch result {
            case .success: dismiss()
            case .failure: failed = true
            }
        }
        .alert("The file could not be exported", isPresented: $failed) {}
    }
}

// MARK: - Connecting and problems

private struct StationStatusView: View {
    let connection: StationConnection
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if case .failed(let problem) = connection.phase {
                    FailureView(connection: connection, problem: problem)
                } else {
                    ProgressView("Connecting…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(connection.profile.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Stations", systemImage: "list.bullet") { dismiss() } }
            }
        }
    }
}

private struct FailureView: View {
    let connection: StationConnection
    let problem: StationProblem
    @Environment(StationLibrary.self) private var library
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section { ProblemText(problem: problem) }
            switch problem {
            case .certificateUntrusted(let certificate):
                Section {
                    FingerprintView(title: "SHA-256 fingerprint", fingerprint: certificate.fingerprint)
                    Button("Trust this certificate") { connection.trust(certificate.fingerprint) }
                }
            case .certificateChanged(let old, let new):
                Section {
                    FingerprintView(title: "Trusted before", fingerprint: old)
                    FingerprintView(title: "Presented now", fingerprint: new.fingerprint)
                    Button("Trust the new certificate", role: .destructive) { connection.trust(new.fingerprint) }
                }
            case .localNetworkDenied:
                Section { Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) } }
            default:
                EmptyView()
            }
            if problem.suggestsMove, let address = library.newAddress(of: connection.profile) {
                Section {
                    Button("Use \(address.hostHeader)") { connection.move(to: address) }
                } footer: {
                    Text("This station was found on the local network at another address.")
                }
            }
            Section { Button("Try again", systemImage: "arrow.clockwise") { connection.open() } }
        }
    }
}
