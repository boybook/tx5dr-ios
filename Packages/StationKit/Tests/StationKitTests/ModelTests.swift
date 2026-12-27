import Foundation
import Network
import Testing
@testable import StationKit

@Suite struct ModelTests {
    @Test(arguments: [
        ("192.168.1.10", "http://192.168.1.10:8076"),
        ("192.168.1.10:9000", "http://192.168.1.10:9000"),
        (" http://Radio.local/ ", "http://radio.local"),
        ("https://radio.example.com", "https://radio.example.com"),
        ("https://radio.example.com:443/", "https://radio.example.com"),
        ("http://[fd00::1]:8076", "http://[fd00::1]:8076"),
    ])
    func addresses(input: String, origin: String) throws {
        let parsed = try StationInput.parse(input)
        #expect(parsed.address.origin == origin)
        #expect(parsed.token == nil)
    }

    @Test func shareLinkCarriesTheToken() throws {
        let parsed = try StationInput.parse("http://192.168.1.10:8076?auth_token=a%2Bb%3D")
        #expect(parsed == StationInput(address: .init(isSecure: false, host: "192.168.1.10", port: 8076), token: "a+b="))
    }

    @Test(arguments: ["", "ftp://a", "http://", "http://u:p@a", "http://a/path", "http://a?x=1", "http://a#x", "http://a:99999", "http://a?auth_token="])
    func rejectedInput(input: String) {
        #expect(throws: StationInput.ParseError.self) { try StationInput.parse(input) }
    }

    @Test func tokenScanKeepsTheVerifiedOrigin() throws {
        let station = try StationInput.parse("https://radio.local:443").address
        #expect(try StationInput.token(from: "https://RADIO.local/?auth_token=a%2Bb%3D", for: station) == "a+b=")
        for address in ["https://other.local", "http://radio.local:443", "https://radio.local:8443"] {
            #expect(throws: StationInput.TokenScanError.differentAddress) {
                try StationInput.token(from: address + "?auth_token=sample", for: station)
            }
        }
        for code in ["https://radio.local", "https://radio.local/?auth_token=%20"] {
            #expect(throws: StationInput.TokenScanError.missingToken) {
                try StationInput.token(from: code, for: station)
            }
        }
        for code in ["not a QR link", "https://radio.local/?auth_token=a&auth_token=b", "https://radio.local/path"] {
            #expect(throws: StationInput.TokenScanError.invalidCode) {
                try StationInput.token(from: code, for: station)
            }
        }
    }

    @Test func privateNetworks() {
        func isPrivate(_ host: String) -> Bool { StationAddress(isSecure: false, host: host, port: 80).isPrivateNetwork }
        #expect(isPrivate("192.168.1.2") && isPrivate("10.0.0.1") && isPrivate("172.20.0.1") && isPrivate("100.100.1.1") && isPrivate("tx.local") && isPrivate("fd00::1"))
        #expect(!isPrivate("8.8.8.8") && !isPrivate("172.32.0.1") && !isPrivate("example.com") && !isPrivate("2001:db8::1"))
    }

    @Test func storeKeepsGoodEntriesWhenOneIsBroken() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = StationProfileStore(file: file)
        let profile = StationProfile(label: "Home", address: .init(isSecure: true, host: "10.0.0.2", port: 8443), gatewayPort: 18100,
                                     pinnedFingerprint: .init(digest: [UInt8](repeating: 0xAB, count: 32)))
        try store.save([profile])
        #expect(store.load() == [profile])
        var text = try String(contentsOf: file, encoding: .utf8)
        text = "[{\"label\":\"broken\"}," + text.dropFirst()
        try text.write(to: file, atomically: true, encoding: .utf8)
        #expect(store.load() == [profile])
    }

    @Test func movingNeverDropsEncryption() {
        func found(_ id: String, _ secure: Bool, _ host: String) -> DiscoveredStation {
            .init(id: id, address: .init(isSecure: secure, host: host, port: 8076), label: "", hostVersion: "", untrustedCertificate: nil)
        }
        func saved(secure: Bool) -> StationProfile {
            .init(label: "", address: .init(isSecure: secure, host: "10.0.0.2", port: 8076), gatewayPort: 18100, instanceID: "a")
        }
        #expect(saved(secure: false).canMove(to: found("a", false, "10.0.0.3")))
        #expect(saved(secure: true).canMove(to: found("a", true, "10.0.0.3")))
        #expect(!saved(secure: true).canMove(to: found("a", false, "10.0.0.3")))
        #expect(!saved(secure: false).canMove(to: found("b", false, "10.0.0.3")))
        #expect(!saved(secure: false).canMove(to: found("a", false, "10.0.0.2")))
    }

    @Test func pageEdges() throws {
        let white: [Double] = [255, 255, 255], black: [Double] = [0, 0, 0]
        func message(_ top: [[String: Any]]) -> [String: Any] {
            ["top": top, "bottom": [["end": 1.0, "color": black]], "left": white, "right": black]
        }
        let edges = try #require(PageEdges(message: message([["end": 0.3, "color": white], ["end": 1.0, "color": black]])))
        #expect(edges.top.map(\.end) == [0.3, 1] && edges.top[0].color.isLight && !edges.top[1].color.isLight)
        #expect(PageEdges.dominant(edges.top) == edges.top[1].color)
        #expect(PageEdges(message: message([])) == nil)
        #expect(PageEdges(message: message([["end": 0.5, "color": white]])) == nil)
        #expect(PageEdges(message: message([["end": 0.6, "color": white], ["end": 0.5, "color": white]])) == nil)
        #expect(PageEdges(message: message([["end": 1.0, "color": [300.0, 0, 0]]])) == nil)
        #expect(PageEdges(message: "x") == nil)
    }

    @Test func gatewayPorts() {
        #expect(GatewayPorts.allocate(used: [18100, 18101]) == 18102)
        #expect(GatewayPorts.allocate(used: GatewayPorts.range) == nil)
    }

    @Test func announcements() {
        let id = "0F8FAD5B-D9CB-469F-A165-70867728950E"
        #expect(StationAnnouncement(txt: ["v": "1", "id": id, "proto": "https"])?.isSecure == true)
        #expect(StationAnnouncement(txt: ["v": "1", "id": id, "proto": "http"])?.instanceID == id.lowercased())
        #expect(StationAnnouncement(txt: ["v": "2", "id": id, "proto": "http"]) == nil)
        #expect(StationAnnouncement(txt: ["v": "1", "id": "x", "proto": "http"]) == nil)
        #expect(StationAnnouncement(txt: ["v": "1", "id": id, "proto": "ftp"]) == nil)
    }

    @Test func onlyLastingAddressesAreSaved() {
        // Resolved addresses carry the interface they were reached through.
        for scope in ["", "%lo0"] {
            #expect(StationDiscovery.savableHost(.init("192.168.31.178\(scope)")) == "192.168.31.178")
            #expect(StationDiscovery.savableHost(.init("fd00::1\(scope)")) == "fd00::1")
            for local in ["169.254.6.99", "127.0.0.1", "fe80::1", "::1"] {
                #expect(StationDiscovery.savableHost(.init(local + scope)) == nil, "\(local)\(scope)")
            }
        }
    }

    @Test func chunkedBodies() {
        #expect(StationClient.dechunk(Data("4\r\nWiki\r\n5;x=1\r\npedia\r\n0\r\n\r\n".utf8)) == Data("Wikipedia".utf8))
        #expect(StationClient.dechunk(Data("4\r\nWi".utf8)) == nil)
        #expect(StationClient.dechunk(Data("zz\r\n".utf8)) == nil)
    }

    @Test func jwtExpiry() {
        let payload = Data(#"{"exp":1800000000}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        #expect(StationClient.expiry(of: "a.\(payload).c") == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(StationClient.expiry(of: "nonsense") == nil)
    }
}
