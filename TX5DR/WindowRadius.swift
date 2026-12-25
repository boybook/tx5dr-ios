import SwiftUI
import UIKit

/// Radii of the window's corners. They differ on a closed iPhone Duo, whose corners
/// at the hinge are smaller.
struct WindowRadii: Equatable {
    let topLeft, topRight, bottomLeft, bottomRight: CGFloat
}

/// Reports how round the window is: the screen's corners, or those of an iPad window.
struct WindowRadiusReader: UIViewRepresentable {
    /// Called with nil when the system does not tell.
    let onChange: (WindowRadii?) -> Void

    func makeUIView(context: Context) -> Reader { Reader() }
    func updateUIView(_ view: Reader, context: Context) { view.onChange = onChange }
    static func dismantleUIView(_ view: Reader, coordinator: ()) { view.probe.removeFromSuperview() }

    final class Reader: UIView {
        var onChange: (WindowRadii?) -> Void = { _ in }
        fileprivate let probe = Probe()
        private var reported: WindowRadii??

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            probe.onLayout = { [weak self] in self?.report() }
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        /// The probe covers the window itself. A corner that does not lie exactly in the
        /// window's corner is reported as square, and SwiftUI may still move this view.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window else { return probe.removeFromSuperview() }
            probe.frame = window.bounds
            window.insertSubview(probe, at: 0)
        }

        private func report() {
            var radii: WindowRadii?
            if #available(iOS 26, *) {
                radii = WindowRadii(topLeft: probe.effectiveRadius(corner: .topLeft), topRight: probe.effectiveRadius(corner: .topRight),
                                    bottomLeft: probe.effectiveRadius(corner: .bottomLeft), bottomRight: probe.effectiveRadius(corner: .bottomRight))
            }
            guard reported != .some(radii) else { return }
            reported = .some(radii)
            onChange(radii)
        }
    }

    /// Asks the system for the radii that would follow the window's corners.
    fileprivate final class Probe: UIView {
        var onLayout: () -> Void = {}

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            autoresizingMask = [.flexibleWidth, .flexibleHeight]
            if #available(iOS 26, *) { cornerConfiguration = .corners(radius: .containerConcentric()) }
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            // The radii are resolved with the layout that is still under way, and settle
            // with the window's animation when it is resized or enters full screen.
            for delay in [0, 0.6] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.onLayout() } }
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            setNeedsLayout()
        }
    }
}
