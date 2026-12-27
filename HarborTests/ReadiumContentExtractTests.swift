import XCTest
@testable import Harbor

final class ReadiumContentExtractTests: XCTestCase {
    override func setUp() {
        super.setUp()
        AppStorageEnvironment.install(AppStorageEnvironment.makeEphemeral(label: "ContentExtract-\(UUID().uuidString)"))
    }

    func testStripHTMLRemovesTags() {
        let html = "<html><body><p>Hello&nbsp;<b>World</b></p></body></html>"
        let plain = ReadiumContentExtract.stripHTML(html)
        XCTAssertTrue(plain.contains("Hello"))
        XCTAssertTrue(plain.contains("World"))
        XCTAssertFalse(plain.contains("<p>"))
    }

    func testExtractFromMissingDirectoryReturnsEmpty() {
        let chunks = ReadiumContentExtract.extractFromBookDirectory(bookID: UUID())
        XCTAssertTrue(chunks.isEmpty)
    }
}
