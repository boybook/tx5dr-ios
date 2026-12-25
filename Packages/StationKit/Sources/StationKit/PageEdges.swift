import Foundation

/// Colors along the edges of a station page, as reported by its edge sampler.
/// The shell paints the areas around the page with them.
public struct PageEdges: Equatable, Sendable {
    public struct Color: Equatable, Sendable {
        public let red, green, blue: Double

        /// Whether dark text is readable on this color (WCAG relative luminance).
        public var isLight: Bool {
            func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue) > 0.18
        }
    }

    /// A stretch of one color, ending at `end` as a fraction of the page's width.
    public struct Run: Equatable, Sendable {
        public let end: Double
        public let color: Color
    }

    public let top, bottom: [Run]
    public let left, right: Color

    /// Decodes a sampler message; nil when it is not one.
    public init?(message: Any) {
        guard let body = message as? [String: Any], let top = Self.runs(body["top"]), let bottom = Self.runs(body["bottom"]),
              let left = Self.color(body["left"]), let right = Self.color(body["right"]) else { return nil }
        (self.top, self.bottom, self.left, self.right) = (top, bottom, left, right)
    }

    private static func runs(_ value: Any?) -> [Run]? {
        guard let items = value as? [[String: Any]], (1...16).contains(items.count) else { return nil }
        var runs: [Run] = []
        for item in items {
            guard let end = item["end"] as? Double, end > runs.last?.end ?? 0, end <= 1, let color = color(item["color"]) else { return nil }
            runs.append(Run(end: end, color: color))
        }
        return runs.last?.end == 1 ? runs : nil
    }

    private static func color(_ value: Any?) -> Color? {
        guard let parts = value as? [Double], parts.count == 3, parts.allSatisfy({ (0...255).contains($0) }) else { return nil }
        return Color(red: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255)
    }

    /// The color covering most of an edge.
    public static func dominant(_ runs: [Run]) -> Color? {
        var start = 0.0, best: (width: Double, color: Color)?
        for run in runs {
            if run.end - start > best?.width ?? 0 { best = (run.end - start, run.color) }
            start = run.end
        }
        return best?.color
    }
}
