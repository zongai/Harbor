import XCTest
@testable import Harbor

final class NetworkURLPolicyTests: XCTestCase {
    private func url(_ s: String) -> URL {
        URL(string: s)!
    }

    func testAllowsPublicHTTPS() {
        XCTAssertTrue(NetworkURLPolicy.isAllowed(url("https://example.com/feed.xml")))
        XCTAssertTrue(NetworkURLPolicy.isAllowed(url("http://example.com/a")))
    }

    func testRejectsNonHTTPSchemes() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("ftp://example.com/a")))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("file:///tmp/x")))
    }

    func testRejectsLocalhost() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("http://localhost/feed")))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("http://foo.localhost/feed")))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("http://printer.local/feed")))
    }

    func testRejectsLoopbackAndUnspecifiedIPv4() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("http://127.0.0.1/")))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("http://0.0.0.0/")))
    }

    func testRejectsPrivateIPv4Ranges() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("http://10.0.0.1/")))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("http://172.16.0.1/")))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("http://172.31.255.1/")))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("http://192.168.1.1/")))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("http://169.254.1.1/")))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("http://100.64.0.1/")))
    }

    func testAllowsPublicIPv4() {
        XCTAssertTrue(NetworkURLPolicy.isAllowed(url("http://8.8.8.8/")))
        XCTAssertTrue(NetworkURLPolicy.isAllowed(url("http://1.1.1.1/")))
        XCTAssertTrue(NetworkURLPolicy.isAllowed(url("http://172.32.0.1/")))
    }

    func testRejectsIPv6LoopbackLinkLocalULAPrefixes() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("http://[::1]/")))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("http://[fe80::1]/")))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("http://[fd12::1]/")))
    }

    func testOPDSAllowsLAN() {
        // isAllowedOPDS 直接对私网开放；validateOPDS 走 normalize
        XCTAssertTrue(NetworkURLPolicy.isAllowedOPDS(url("http://192.168.1.10:8080/opds")))
        XCTAssertTrue(NetworkURLPolicy.isAllowedOPDS(url("http://10.0.0.5/opds")))
        XCTAssertFalse(NetworkURLPolicy.isAllowedOPDS(url("ftp://192.168.1.10/opds")))
        let normalized = NetworkURLPolicy.validateOPDS("http://192.168.1.10:8080/opds")
        XCTAssertNotNil(normalized, "validateOPDS should accept LAN http URL")
        XCTAssertEqual(normalized?.host, "192.168.1.10")
    }
}
