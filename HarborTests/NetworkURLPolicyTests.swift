import XCTest
@testable import Harbor

@MainActor
final class NetworkURLPolicyTests: XCTestCase {

    // MARK: - 公网域名不应被误拒（原 hasPrefix("fc")/("fd") 的误判）

    func testFc2ComAllowed() {
        XCTAssertTrue(NetworkURLPolicy.isAllowed(URL(string: "https://fc2.com/")!))
    }
    func testFdroidOrgAllowed() {
        XCTAssertTrue(NetworkURLPolicy.isAllowed(URL(string: "https://fdroid.org/")!))
    }
    func testFdaGovAllowed() {
        XCTAssertTrue(NetworkURLPolicy.isAllowed(URL(string: "https://fda.gov/")!))
    }

    // MARK: - 私有地址应被拒绝（仅 IP 字面量做地址分类）

    func testLocalhostRejected() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://localhost/")!))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://localhost:8080/path")!))
    }

    func testIPv4LoopbackRejected() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://127.0.0.1/")!))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://127.1.1.1/")!))
    }

    func testPrivateIPv4Rejected() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://10.0.0.1/")!))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://172.16.0.1/")!))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://172.31.255.255/")!))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://192.168.1.1/")!))
    }

    func testCGNATRejected() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://100.64.0.1/")!))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://100.127.255.255/")!))
    }

    func testLinkLocalRejected() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://169.254.0.1/")!))
    }

    func testZeroNetworkRejected() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://0.0.0.0/")!))
    }

    func testMulticastRejected() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://224.0.0.1/")!))
    }

    func testPublicIPv4Allowed() {
        XCTAssertTrue(NetworkURLPolicy.isAllowed(URL(string: "https://8.8.8.8/")!))
        XCTAssertTrue(NetworkURLPolicy.isAllowed(URL(string: "https://1.1.1.1/")!))
    }

    // MARK: - IPv6

    func testIPv6LoopbackRejected() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://[::1]/")!))
    }

    func testIPv6LinkLocalRejected() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://[fe80::1]/")!))
    }

    func testIPv6ULARejected() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://[fc00::1]/")!))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://[fd00::1]/")!))
    }

    func testIPv4MappedIPv6Rejected() {
        // ::ffff:10.0.0.1 映射的私有 IPv4
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://[::ffff:10.0.0.1]/")!))
    }

    func testIPv6PublicAllowed() {
        XCTAssertTrue(NetworkURLPolicy.isAllowed(URL(string: "https://[2001:db8::1]/")!))
    }

    func testIPv6MulticastRejected() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://[ff02::1]/")!))
    }

    func testIPv6UnspecifiedRejected() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://[::]/")!))
    }

    // MARK: - 整数形式 IPv4（如 0x7f000001、3232235777）

    func testIntegerIPv4Rejected() {
        // 127.0.0.1 的整数形式 2130706433
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://2130706433/")!))
        // 10.0.0.1 的整数形式 167772161
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://167772161/")!))
    }

    func testIntegerIPv4PublicAllowed() {
        // 8.8.8.8 的整数形式 134744072
        XCTAssertTrue(NetworkURLPolicy.isAllowed(URL(string: "https://134744072/")!))
    }

    // MARK: - 十六进制 IPv4（如 0x7f.0.0.1）

    func testHexIPv4Rejected() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://0x7f000001/")!))
    }

    // MARK: - 本地域名与非 http(s) 方案

    func testLocalDomainRejected() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://myserver.local/")!))
    }

    func testNonHTTPRejected() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "ftp://example.com/")!))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "file:///etc/passwd")!))
    }

    func testEmptyHostRejected() {
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http:///path")!))
    }

    // MARK: - validateOPDS 保持原有宽松行为（局域网放行不变）

    func testValidateOPDSAllowsLocalhost() {
        XCTAssertNotNil(NetworkURLPolicy.validateOPDS("http://localhost:8080/feed"))
    }
    func testValidateOPDSAllowsLocalIP() {
        XCTAssertNotNil(NetworkURLPolicy.validateOPDS("http://192.168.1.50/feed"))
    }
    // MARK: - R07 IPv6

    func testIPv6ExpandedLoopbackIsPrivate() {
        XCTAssertTrue(NetworkURLPolicy.isPrivateHost("0:0:0:0:0:0:0:1"))
        XCTAssertTrue(NetworkURLPolicy.isPrivateHost("::1"))
        XCTAssertTrue(NetworkURLPolicy.isPrivateHost("[::1]"))
    }

    func testIPv6ULAAndLinkLocal() {
        XCTAssertTrue(NetworkURLPolicy.isPrivateHost("fc00::1"))
        XCTAssertTrue(NetworkURLPolicy.isPrivateHost("fd12:3456:789a::1"))
        XCTAssertTrue(NetworkURLPolicy.isPrivateHost("fe80::1"))
    }

    func testIPv6MappedPrivateIPv4() {
        XCTAssertTrue(NetworkURLPolicy.isPrivateHost("::ffff:192.168.1.1"))
        XCTAssertTrue(NetworkURLPolicy.isPrivateHost("::ffff:127.0.0.1"))
    }

    func testPublicDomainsNotBlocked() {
        XCTAssertTrue(NetworkURLPolicy.isAllowed(URL(string: "https://fdroid.org")!))
        XCTAssertTrue(NetworkURLPolicy.isAllowed(URL(string: "https://fc2.com")!))
        XCTAssertTrue(NetworkURLPolicy.isAllowed(URL(string: "https://fda.gov")!))
    }

    func testLocalhostTrailingDot() {
        XCTAssertTrue(NetworkURLPolicy.isPrivateHost("localhost."))
        XCTAssertFalse(NetworkURLPolicy.isAllowed(URL(string: "http://localhost./")!))
    }

    func testReaderPositionLegacyEstimate() {
        let legacy = ReaderPosition(paragraphIndex: 45, offsetInParagraph: 0.45)
        XCTAssertTrue(legacy.isLegacyProgressEstimate)
        let real = ReaderPosition(paragraphIndex: 3, offsetInParagraph: 0.2)
        XCTAssertFalse(real.isLegacyProgressEstimate)
        XCTAssertFalse(ReaderPosition.zero.isLegacyProgressEstimate)
    }

}
