import XCTest
@testable import Harbor

final class R06NetworkGuardTests: XCTestCase {

    func testStripSensitiveHeadersOnCrossHost() {
        var original = URLRequest(url: URL(string: "https://a.example/x")!)
        original.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        original.setValue("sid=1", forHTTPHeaderField: "Cookie")
        original.setValue("k", forHTTPHeaderField: "X-API-Key")

        var redirected = URLRequest(url: URL(string: "https://b.example/x")!)
        redirected.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        redirected.setValue("sid=1", forHTTPHeaderField: "Cookie")
        redirected.setValue("k", forHTTPHeaderField: "X-API-Key")

        let stripped = RedirectAndSizeDelegate.stripSensitiveHeaders(from: redirected, original: original)
        XCTAssertNil(stripped.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(stripped.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(stripped.value(forHTTPHeaderField: "X-API-Key"))
    }

    func testKeepHeadersOnSameOrigin() {
        var original = URLRequest(url: URL(string: "https://a.example/x")!)
        original.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        var redirected = URLRequest(url: URL(string: "https://a.example/y")!)
        redirected.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        let stripped = RedirectAndSizeDelegate.stripSensitiveHeaders(from: redirected, original: original)
        XCTAssertEqual(stripped.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
    }

    func testStripOnHttpsToHttp() {
        var original = URLRequest(url: URL(string: "https://a.example/x")!)
        original.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        var redirected = URLRequest(url: URL(string: "http://a.example/x")!)
        redirected.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        let stripped = RedirectAndSizeDelegate.stripSensitiveHeaders(from: redirected, original: original)
        XCTAssertNil(stripped.value(forHTTPHeaderField: "Authorization"))
    }

    func testResponseSizeLimitConstants() {
        XCTAssertEqual(ResponseSizeLimit.feedXML, 10 * 1024 * 1024)
        XCTAssertEqual(ResponseSizeLimit.opdsDownload, 200 * 1024 * 1024)
    }

    func testPrivateHostStillDetected() {
        XCTAssertTrue(NetworkURLPolicy.isPrivateHost("127.0.0.1"))
        XCTAssertTrue(NetworkURLPolicy.isPrivateHost("192.168.1.1"))
        XCTAssertFalse(NetworkURLPolicy.isPrivateHost("example.com"))
    }
}
