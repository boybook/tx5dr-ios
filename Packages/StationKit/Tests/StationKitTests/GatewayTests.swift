import Foundation
import Network
import Testing
@testable import StationKit

private func ok(_ body: String, headers: String = "") -> Data {
    Data("HTTP/1.1 200 OK\r\n\(headers)Content-Length: \(body.utf8.count)\r\nKeep-Alive: timeout=5\r\n\r\n\(body)".utf8)
}

@Suite(.serialized) struct GatewayTests {
    private func gateway(_ station: FakeStation, tls: Bool = false, pinned: CertificateFingerprint? = nil) async throws -> LocalGateway {
        let gateway = LocalGateway(address: station.address(tls: tls), pinned: pinned, port: UInt16.random(in: 20000...40000))
        try await gateway.start()
        return gateway
    }

    private func send(_ gateway: LocalGateway, _ line: String = "GET /a?b=1 HTTP/1.1", host: String? = nil, cookie: String? = nil,
                      headers: String = "", body: String = "") async -> String {
        let client = RawClient(port: gateway.port)
        let access = cookie ?? "\(LocalGateway.accessCookieName)=\(gateway.accessCookie)"
        client.send("\(line)\r\nHost: \(host ?? "127.0.0.1:\(gateway.port)")\r\nCookie: \(access)\r\n\(headers)\r\n\(body)")
        return await client.read()
    }

    @Test func forwardsAndCleansRequests() async throws {
        let station = try await FakeStation { _ in ok("hello", headers: "\(LocalGateway.errorHeader): FORGED\r\n") }
        let gateway = try await gateway(station)
        let cookie = "a=1; \(LocalGateway.accessCookieName)=\(gateway.accessCookie); b=2"
        let answer = await send(gateway, cookie: cookie, headers: "Origin: \(gateway.origin)\r\nReferer: \(gateway.origin)/\r\nX-Forwarded-For: 1.2.3.4\r\nAuthorization: Bearer x\r\n")
        #expect(answer.hasPrefix("HTTP/1.1 200 OK") && answer.hasSuffix("\r\n\r\nhello"))
        #expect(answer.contains("Connection: close") && !answer.contains("Keep-Alive") && !answer.contains("FORGED"))
        let request = try #require(station.requests.first)
        #expect(request.hasPrefix("GET /a?b=1 HTTP/1.1\r\nHost: 127.0.0.1:\(station.port)\r\n"))
        #expect(request.contains("Cookie: a=1; b=2\r\n") && request.contains("Authorization: Bearer x\r\n"))
        for leaked in ["Origin:", "Referer:", "X-Forwarded-For", gateway.accessCookie] { #expect(!request.contains(leaked)) }
    }

    @Test func rejectsForeignCallers() async throws {
        let station = try await FakeStation { _ in ok("secret") }
        let gateway = try await gateway(station)
        #expect(await send(gateway, cookie: "a=1").hasPrefix("HTTP/1.1 403"))
        #expect(await send(gateway, cookie: "\(LocalGateway.accessCookieName)=guess").hasPrefix("HTTP/1.1 403"))
        #expect(await send(gateway, host: "evil.example:\(gateway.port)").hasPrefix("HTTP/1.1 403"))
        #expect(await send(gateway, headers: "Origin: http://evil.example\r\n").hasPrefix("HTTP/1.1 403"))
        #expect(await send(gateway, headers: "Origin: null\r\n").hasPrefix("HTTP/1.1 403"))
        #expect(await send(gateway, headers: "Connection: Upgrade\r\nUpgrade: websocket\r\n").hasPrefix("HTTP/1.1 403"))
        #expect(station.requests.isEmpty)
    }

    @Test func rejectsSmuggledRequests() async throws {
        let station = try await FakeStation { _ in ok("x") }
        let gateway = try await gateway(station)
        #expect(await send(gateway, "GET http://evil.example/ HTTP/1.1").hasPrefix("HTTP/1.1 400"))
        #expect(await send(gateway, "POST / HTTP/1.1", headers: "Content-Length: 1\r\nTransfer-Encoding: chunked\r\n").hasPrefix("HTTP/1.1 400"))
        #expect(await send(gateway, "POST / HTTP/1.1", headers: "Content-Length: 1\r\nContent-Length: 2\r\n").hasPrefix("HTTP/1.1 400"))
        #expect(await send(gateway, headers: "X: a\r\n folded: b\r\n").hasPrefix("HTTP/1.1 400"))
        #expect(station.requests.isEmpty)
        // A second request on the same connection never reaches the station.
        _ = await send(gateway, "POST /one HTTP/1.1", headers: "Content-Length: 3\r\n", body: "abcGET /two HTTP/1.1\r\n\r\n")
        #expect(await eventually { station.requests.first?.hasSuffix("abc") == true })
        #expect(!station.requests.contains { $0.contains("/two") })
    }

    @Test func redirectsStayOnTheStation() async throws {
        let target = Target()
        let station = try await FakeStation { _ in Data("HTTP/1.1 302 Found\r\nLocation: \(target.value)\r\nContent-Length: 0\r\n\r\n".utf8) }
        let gateway = try await gateway(station)
        target.value = "http://127.0.0.1:\(station.port)/next?q=1"
        #expect(await send(gateway).contains("Location: /next?q=1\r\n"))
        target.value = "/relative"
        #expect(await send(gateway).contains("Location: /relative\r\n"))
        for outside in ["http://evil.example/", "//evil.example/", "https://127.0.0.1:\(station.port)/"] {
            target.value = outside
            #expect(await send(gateway).hasPrefix("HTTP/1.1 502"))
        }
    }

    @Test func largeBodiesArriveWhole() async throws {
        let body = String(repeating: "0123456789", count: 300_000)
        let station = try await FakeStation { _ in ok(body) }
        let gateway = try await gateway(station)
        let answer = await send(gateway)
        #expect(answer.count > body.count && answer.hasSuffix(body))
    }

    @Test func reportsAnOfflineStation() async throws {
        let gateway = LocalGateway(address: .init(isSecure: false, host: "127.0.0.1", port: 1), pinned: nil, port: UInt16.random(in: 20000...40000))
        try await gateway.start()
        let answer = await send(gateway)
        #expect(answer.hasPrefix("HTTP/1.1 503") && answer.contains("\(LocalGateway.errorHeader): BACKEND_OFFLINE\r\n"))
    }

    @Test func reportsReachabilityChangesOnce() async throws {
        let station = try await FakeStation { _ in ok("x") }
        let port = station.port
        let gateway = LocalGateway(address: station.address(), pinned: nil, port: UInt16.random(in: 20000...40000))
        let seen = Seen()
        gateway.onReachabilityChange = { seen.add($0) }
        try await gateway.start()
        _ = await send(gateway)
        #expect(seen.values.isEmpty)
        await station.stop()
        _ = await send(gateway)
        _ = await send(gateway)
        #expect(await eventually { seen.values == [false] })
        let back = try await FakeStation(port: port) { _ in ok("x") }
        _ = await send(gateway)
        #expect(await eventually { seen.values == [false, true] })
        withExtendedLifetime(back) {}
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Bool] = []
        var values: [Bool] { lock.withLock { stored } }
        func add(_ value: Bool) { lock.withLock { stored.append(value) } }
    }

    @Test func stoppingClosesWebSocketsAtTheStation() async throws {
        let station = try await FakeStation { _ in Data("HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\nPUSH".utf8) }
        let gateway = try await gateway(station)
        let client = RawClient(port: gateway.port)
        client.send("GET /api/ws HTTP/1.1\r\nHost: 127.0.0.1:\(gateway.port)\r\nOrigin: \(gateway.origin)\r\nCookie: \(LocalGateway.accessCookieName)=\(gateway.accessCookie)\r\nConnection: keep-alive, Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Key: k\r\n\r\n")
        let opened = await client.read(until: "PUSH")
        #expect(opened.hasPrefix("HTTP/1.1 101") && opened.contains("Connection: Upgrade"))
        client.send("FRAME")
        #expect(await eventually { station.requests.first?.hasSuffix("FRAME") == true })
        #expect(station.closedCount == 0)

        await withCheckedContinuation { continuation in gateway.stop { continuation.resume() } }
        #expect(await eventually { station.closedCount == 1 })
        // The same port serves the page again after the app returns.
        try await gateway.start()
        #expect(await send(gateway).hasPrefix("HTTP/1.1 "))
    }

    @Test func pinsCertificates() async throws {
        let station = try await FakeStation(tls: true) { _ in ok("secure") }
        let address = station.address(tls: true)
        guard case .certificateUntrusted(let presented)? = await failure(address, pinned: nil) else {
            Issue.record("a self-signed certificate must not be trusted"); return
        }
        let wrong = CertificateFingerprint(digest: [UInt8](repeating: 0, count: 32))
        #expect(await failure(address, pinned: wrong) == .certificateChanged(expected: wrong, actual: presented))
        #expect(station.requests.joined().isEmpty)

        let refused = try await gateway(station, tls: true, pinned: wrong)
        #expect(await send(refused).hasPrefix("HTTP/1.1 495"))
        #expect(station.requests.joined().isEmpty)
        let trusted = try await gateway(station, tls: true, pinned: presented.fingerprint)
        #expect(await send(trusted).hasSuffix("secure"))
    }

    private func failure(_ address: StationAddress, pinned: CertificateFingerprint?) async -> UpstreamError? {
        do { _ = try await StationClient(address: address, pinned: pinned).identity(); return nil } catch StationError.connection(let error) { return error } catch { return nil }
    }

    @Test func accessPolicy() async throws {
        for (auth, expected) in [
            (#"{"enabled":true}"#, StationIdentity.Access.loginRequired),
            (#"{"enabled":true,"allowPublicViewing":true}"#, .guestAvailable),
            (#"{"enabled":false,"allowPublicViewing":true}"#, .open),
        ] {
            let station = try await FakeStation { _ in
                ok(#"{"identityVersion":1,"product":"tx5dr","instanceId":"9039da66-b64f-4bab-b0d6-e16d216a820e","hostVersion":"1","auth":\#(auth)}"#)
            }
            let identity = try await StationClient(address: station.address(tls: false), pinned: nil).identity()
            #expect(identity.access == expected)
            let saved = StationCredential.password(username: "user", password: "test")
            #expect(identity.initialCredential(sharedToken: nil, saved: nil) == nil)
            #expect(identity.initialCredential(sharedToken: nil, saved: saved) == (expected == .open ? nil : saved))
            #expect(identity.initialCredential(sharedToken: "new", saved: saved) == (expected == .open ? nil : .token("new")))
            #expect(CredentialChange(authEnabled: identity.authEnabled, saved: saved, selected: nil) == (expected == .open ? .keep : .remove))
            #expect(CredentialChange(authEnabled: identity.authEnabled, saved: saved, selected: saved) == .keep)
            #expect(CredentialChange(authEnabled: identity.authEnabled, saved: saved, selected: .token("new")) == (expected == .open ? .keep : .replace(.token("new"))))
        }
    }

    @Test func stationClient() async throws {
        let id = UUID().uuidString.lowercased()
        let station = try await FakeStation { request in
            if request.contains("/identity") { return ok(#"{"identityVersion":1,"product":"tx5dr","instanceId":"\#(id)","hostVersion":"1.2.3","auth":{"enabled":true,"allowPublicViewing":false},"extra":1}"#) }
            if request.contains("/info") { return ok(#"{"success":true,"data":{"name":" ","callsign":"N0CALL"}}"#) }
            if request.hasSuffix(#"{"token":"good"}"#) { return ok(#"{"jwt":"a.b.c"}"#) }
            return Data("HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\n\r\n".utf8)
        }
        let client = StationClient(address: station.address(), pinned: nil)
        #expect(try await client.identity() == StationIdentity(instanceID: id, hostVersion: "1.2.3", authEnabled: true, allowPublicViewing: false))
        #expect(try await client.displayName() == "N0CALL")
        #expect(try await client.logIn(.token("good")).jwt == "a.b.c")
        await #expect(throws: StationError.credentialsRejected) { try await client.logIn(.token("bad")) }
    }

    private final class Target: @unchecked Sendable { var value = "" }
}
