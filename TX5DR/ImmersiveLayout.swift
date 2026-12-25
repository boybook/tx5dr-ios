import StationKit
import SwiftUI

/// Places the pages and the Back button in the window.
struct ImmersiveLayout {
    let window: CGSize
    /// What a page gets that leaves the safe area to the app: everything except what
    /// the system draws over.
    let page: CGRect
    private let safeArea: EdgeInsets
    private let windowControls: CGSize
    private let roundCorner: CGSize

    /// Height of the row the Back button is centered in.
    static let backRow: CGFloat = 48
    private static let backSize: CGFloat = 44

    /// - Parameter cornerInset: how far the top left corner reaches into the safe area.
    ///   On an iPad these are its window controls, elsewhere a round corner.
    init(size: CGSize, safeArea: EdgeInsets, cornerInset: CGSize, isPad: Bool = UIDevice.current.userInterfaceIdiom == .pad) {
        self.safeArea = safeArea
        windowControls = isPad ? cornerInset : .zero
        roundCorner = isPad ? .zero : cornerInset
        window = CGSize(width: size.width + safeArea.leading + safeArea.trailing, height: size.height + safeArea.top + safeArea.bottom)
        let top = max(safeArea.top, windowControls.height)
        let bottom = Self.bottomInset(safeArea: safeArea.bottom, pageWidth: size.width)
        page = CGRect(x: safeArea.leading, y: top, width: max(0, size.width), height: max(0, window.height - top - bottom))
    }

    /// - Parameters:
    ///   - fillsWindow: the page keeps clear of the safe area and the Back button itself.
    ///   - hasBack: the Back button shows on this page. Other pages start below it,
    ///     unless it fits beside the window controls.
    func frame(fillsWindow: Bool, hasBack: Bool) -> CGRect {
        if fillsWindow { return CGRect(origin: .zero, size: window) }
        guard hasBack, windowControls == .zero else { return page }
        let top = back.y + Self.backRow
        return CGRect(x: page.minX, y: top, width: page.width, height: max(0, page.maxY - top))
    }

    /// Top left of the row holding the Back button.
    var back: CGPoint {
        windowControls == .zero
            // An iPhone on its side has no safe area at the top.
            ? CGPoint(x: max(16, safeArea.leading), y: max(14, safeArea.top))
            // Centered on the controls, 22 points below the safe area.
            : CGPoint(x: windowControls.width + 8, y: safeArea.top + 22 - Self.backRow / 2)
    }

    /// The top left corner that the window controls or the screen's shape take, from the window's edges.
    var corner: CGSize {
        if windowControls != .zero { return CGSize(width: windowControls.width + 8, height: windowControls.height) }
        // The Web UI starts lower at a round corner, by its radius; the usual margin does the rest.
        return roundCorner == .zero ? .zero : CGSize(width: 16, height: 0)
    }

    /// The same corner on a page with the Back button.
    var cornerWithBack: CGSize {
        CGSize(width: back.x + Self.backSize + 8, height: max(windowControls.height, back.y + Self.backRow))
    }

    /// The Home indicator covers the 8 to 13 points above the bottom edge, and hides
    /// soon after the app opens until someone touches the bottom of the screen. The
    /// safe area reserves far more (34 points on an iPhone).
    ///
    /// The Web UI's narrow layout ends in a tab bar at the page's edge, which has to
    /// stay clear of the indicator and of the rounded corners. Its wide layout, from
    /// 768 points, keeps a margin of its own and gets the whole height.
    static func bottomInset(safeArea: CGFloat, pageWidth: CGFloat) -> CGFloat {
        pageWidth >= 768 ? 0 : min(safeArea, max(14, safeArea * 0.6))
    }
}

extension GeometryProxy {
    /// What takes the top left corner beyond the safe area: an iPad's window controls,
    /// or the round corner of an iPhone Duo, whose status bar is on the right.
    var topLeadingCornerInset: CGSize {
        guard #available(iOS 26, *) else { return .zero }
        let insets = containerCornerInsets.topLeading
        return insets.height > safeAreaInsets.top ? insets : .zero
    }
}

/// Continues the page's edge colors to the edges of the window.
struct EdgeBackdrop: View {
    let edges: PageEdges?
    /// The window and the page's place in it.
    let window: CGSize
    let page: CGRect

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(.systemBackground)
            if let edges {
                HStack(spacing: 0) {
                    Color(edges.left)
                    Color(edges.right)
                }
                strip(edges.top, y: 0, height: page.minY)
                strip(edges.bottom, y: page.maxY, height: window.height - page.maxY)
            }
        }
        .frame(width: window.width, height: window.height, alignment: .topLeading)
        .animation(.easeOut(duration: 0.2), value: edges)
        .accessibilityHidden(true)
    }

    private func strip(_ runs: [PageEdges.Run], y: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            // Drawn from the last run to the first, each from the window's edge to its own end.
            ForEach(Array(runs.enumerated().reversed()), id: \.offset) { index, run in
                Color(run.color)
                    .frame(width: index == runs.count - 1 ? window.width : page.minX + page.width * run.end)
            }
        }
        .frame(width: window.width, height: max(0, height), alignment: .leading)
        .offset(y: y)
    }
}

extension Color {
    init(_ color: PageEdges.Color) { self.init(.sRGB, red: color.red, green: color.green, blue: color.blue) }
}
