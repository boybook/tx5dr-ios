import Foundation
import Network
import Security
@testable import StationKit

/// A scripted TCP (or TLS) peer: records what it receives and answers with fixed bytes.
final class FakeStation: @unchecked Sendable {
    private let queue = DispatchQueue(label: "fake-station")
    private let listener: NWListener
    private let respond: @Sendable (String) -> Data?
    private var connections: [NWConnection] = []
    private var received: [Data] = []
    private var closed = 0

    init(tls: Bool = false, port: UInt16? = nil, respond: @escaping @Sendable (String) -> Data?) async throws {
        self.respond = respond
        let parameters = tls ? NWParameters(tls: try Self.tlsOptions(), tcp: .init()) : .tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any)
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: continuation.resume()
                case .waiting(let error), .failed(let error): continuation.resume(throwing: error)
                default: return
                }
                listener.stateUpdateHandler = nil
            }
            listener.newConnectionHandler = { [weak self] in self?.accept($0) }
            listener.start(queue: queue)
        }
    }

    deinit { listener.cancel() }

    func stop() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { if case .cancelled = $0 { continuation.resume() } }
            listener.cancel()
        }
    }

    var port: UInt16 { listener.port!.rawValue }
    var requests: [String] { queue.sync { received.map { String(decoding: $0, as: UTF8.self) } } }
    var closedCount: Int { queue.sync { closed } }
    func address(tls: Bool = false) -> StationAddress { StationAddress(isSecure: tls, host: "127.0.0.1", port: port) }

    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        let index = received.count
        received.append(Data())
        var answered = false
        func read() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
                guard let self else { return }
                if let data { self.received[index] += data }
                if !answered, self.received[index].range(of: Data("\r\n\r\n".utf8)) != nil {
                    answered = true
                    let text = String(decoding: self.received[index], as: UTF8.self)
                    if let answer = self.respond(text) {
                        let keepOpen = text.lowercased().contains("upgrade: websocket")
                        connection.send(content: answer, completion: .contentProcessed { _ in
                            if !keepOpen { connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() }) }
                        })
                    }
                }
                if complete || error != nil { self.closed += 1; connection.cancel(); return }
                read()
            }
        }
        connection.start(queue: queue)
        read()
    }

    private static func tlsOptions() throws -> NWProtocolTLS.Options {
        let file = Bundle.module.url(forResource: "Fixtures/station", withExtension: "p12")!
        var options: [String: Any] = [kSecImportExportPassphrase as String: "test"]
        #if os(macOS)
        if #available(macOS 15, *) { options[kSecImportToMemoryOnly as String] = true }
        #endif
        var items: CFArray?
        let status = SecPKCS12Import(try Data(contentsOf: file) as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess, let first = (items as? [[String: Any]])?.first else { throw NSError(domain: "p12", code: Int(status)) }
        let identity = first[kSecImportItemIdentity as String] as! SecIdentity
        let result = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(result.securityProtocolOptions, sec_identity_create(identity)!)
        return result
    }
}

/// Raw client, so tests can send what a browser would never send.
final class RawClient: @unchecked Sendable {
    let connection: NWConnection
    private let queue = DispatchQueue(label: "raw-client")
    init(port: UInt16) {
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.start(queue: queue)
    }
    func send(_ text: String) { connection.send(content: Data(text.utf8), completion: .idempotent) }
    /// Reads until `marker` appears or the connection ends.
    func read(until marker: String? = nil) async -> String {
        await withCheckedContinuation { continuation in
            func next(_ all: Data) {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, complete, error in
                    let all = all + (data ?? Data())
                    let found = marker.map { all.range(of: Data($0.utf8)) != nil } ?? false
                    if complete || error != nil || found { return continuation.resume(returning: String(decoding: all, as: UTF8.self)) }
                    next(all)
                }
            }
            queue.async { next(Data()) }
        }
    }
}

func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<150 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}
