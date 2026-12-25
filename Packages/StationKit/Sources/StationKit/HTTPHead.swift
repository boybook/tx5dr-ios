import Foundation

/// The start line and headers of an HTTP/1.1 message.
public struct HTTPHead: Equatable, Sendable {
    public struct Field: Equatable, Sendable {
        public let name: String
        public let value: String
    }

    public enum ParseError: Error { case malformed, tooLarge }

    static let maxSize = 64 * 1024
    private static let terminator = Data("\r\n\r\n".utf8)

    public var startLine: String
    public var fields: [Field]

    /// Reads a head from the start of `buffer` and removes it, or returns nil when more bytes are needed.
    static func take(from buffer: inout Data) throws -> HTTPHead? {
        guard let end = buffer.range(of: terminator) else {
            if buffer.count > maxSize { throw ParseError.tooLarge }
            return nil
        }
        guard buffer.distance(from: buffer.startIndex, to: end.lowerBound) <= maxSize else { throw ParseError.tooLarge }
        // Header bytes are not guaranteed to be UTF-8; Latin-1 keeps every byte as it is.
        guard let text = String(data: buffer[buffer.startIndex..<end.lowerBound], encoding: .isoLatin1) else { throw ParseError.malformed }
        var lines = text.components(separatedBy: "\r\n")
        let startLine = lines.removeFirst()
        let fields = try lines.map { line -> Field in
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { throw ParseError.malformed }
            let name = String(line[..<colon])
            // Whitespace in a name (including obsolete line folding) and bare CR/LF allow request smuggling.
            guard !name.contains(where: \.isWhitespace), !line.contains(where: { $0 == "\r" || $0 == "\n" || $0 == "\r\n" }) else {
                throw ParseError.malformed
            }
            return Field(name: name, value: line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
        buffer = Data(buffer[end.upperBound...])
        return HTTPHead(startLine: startLine, fields: fields)
    }

    func values(_ name: String) -> [String] {
        fields.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.value)
    }

    func first(_ name: String) -> String? { values(name).first }

    func hasToken(_ token: String, in name: String) -> Bool {
        values(name).flatMap { $0.split(separator: ",") }
            .contains { $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(token) == .orderedSame }
    }

    var status: Int? {
        let parts = startLine.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2, parts[0].hasPrefix("HTTP/1.") else { return nil }
        return Int(parts[1])
    }

    func encoded() -> Data {
        var text = startLine + "\r\n"
        for field in fields { text += "\(field.name): \(field.value)\r\n" }
        return (text + "\r\n").data(using: .isoLatin1) ?? Data()
    }
}
