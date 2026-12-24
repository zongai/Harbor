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
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("javascript:alert(1)")))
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
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("http://100.64.0.1/"))) // CGNAT
    }

    func testAllowsPublicIPv4() {
        XCTAssertTrue(NetworkURLPolicy.isAllowed(url("http://8.8.8.8/")))
        XCTAssertTrue(NetworkURLPolicy.isAllowed(url("http://1.1.1.1/")))
        // 172.32 is outside private 172.16/12
        XCTAssertTrue(NetworkURLPolicy.isAllowed(url("http://172.32.0.1/")))
    }

    func testRejectsIPv6LoopbackLinkLocalULAPrefixes() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("http://[::1]/")))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("http://[fe80::1]/")))
        // Current implementation uses hasPrefix("fc")/"fd" — documents known domain false positives for task 05
        XCTAssertFalse(NetworkURLPolicy.isAllowed(url("http://[fd12::1]/")))
    }

    func testOPDSAllowsLAN() {
        XCTAssertNotNil(NetworkURLPolicy.validateOPDS("http://192.168.1.10:8080/opds"))
        XCTAssertNotNil(NetworkURLPolicy.validateOPDS("http://10.0.0.5/opds"))
        XCTAssertNil(NetworkURLPolicy.validateOPDS("ftp://192.168.1.10/opds"))
    }
}
