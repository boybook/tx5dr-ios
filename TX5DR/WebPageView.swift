import SwiftUI
import WebKit

/// Shows a page's web view.
struct WebPageView: UIViewRepresentable {
    let webView: WKWebView
    let scheme: ColorScheme
    let isCovered: Bool

    func makeUIView(context: Context) -> Host { Host(webView: webView) }

    func updateUIView(_ host: Host, context: Context) {
        webView.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
        webView.accessibilityElementsHidden = isCovered
    }

    /// Lets the page lay itself out while an iPad window is being resized.
    ///
    /// WebKit instead scales a picture of the page until the window has rested for half
    /// a second. It starts doing so when a web view that is in a window changes its size
    /// together with the window's width. Here the web view gets its new size while it is
    /// out of the window, and is back before anything is drawn or the page is told.
    final class Host: UIView {
        private let webView: WKWebView
        private var windowWidth: CGFloat?

        init(webView: WKWebView) {
            self.webView = webView
            super.init(frame: webView.frame)
            addSubview(webView)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard webView.superview === self, webView.frame != bounds else { return }
            let width = window?.bounds.width
            defer { windowWidth = width }
            // Leaving the window would close the keyboard. Rotation has an animation of its own.
            guard let scene = window?.windowScene, windowWidth != nil, width != windowWidth, !webView.hasFocus,
                  #available(iOS 26, *), scene.effectiveGeometry.isInteractivelyResizing else {
                webView.frame = bounds
                return
            }
            webView.removeFromSuperview()
            webView.frame = bounds
            addSubview(webView)
        }
    }
}

private extension UIView {
    /// Whether this view or one inside it receives the keyboard's input.
    var hasFocus: Bool { isFirstResponder || subviews.contains { $0.hasFocus } }
}
