import XCTest
@testable import Harbor

final class EPUBLocalImageResolverTests: XCTestCase {
    private var bookDir: URL!
    private var extracted: URL!

    override func setUpWithError() throws {
        bookDir = FileManager.default.temporaryDirectory.appendingPathComponent("epub-img-\(UUID().uuidString)", isDirectory: true)
        extracted = bookDir.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extracted.appendingPathComponent("OEBPS/images", isDirectory: true), withIntermediateDirectories: true)
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        try png.write(to: extracted.appendingPathComponent("OEBPS/images/a.png"))
        try Data("x".utf8).write(to: extracted.appendingPathComponent("OEBPS/ch1.xhtml"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: bookDir)
    }

    func testRelativeImageResolvesInsideExtracted() {
        let u = EPUBLocalImageResolver.resolve(
            src: "images/a.png",
            chapterHref: "OEBPS/ch1.xhtml",
            bookDirectory: bookDir
        )
        XCTAssertNotNil(u)
        XCTAssertEqual(u?.scheme, "file")
        XCTAssertTrue(u!.path.hasSuffix("OEBPS/images/a.png"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: u!.path))
    }

    func testParentTraversalRejected() {
        let u = EPUBLocalImageResolver.resolve(
            src: "../../etc/passwd",
            chapterHref: "OEBPS/ch1.xhtml",
            bookDirectory: bookDir
        )
        XCTAssertNil(u)
    }

    func testDotDotWithinTreeAllowed() {
        // OEBPS/sub/ch.xhtml + ../images/a.png → OEBPS/images/a.png
        try? FileManager.default.createDirectory(at: extracted.appendingPathComponent("OEBPS/sub", isDirectory: true), withIntermediateDirectories: true)
        let u = EPUBLocalImageResolver.resolve(
            src: "../images/a.png",
            chapterHref: "OEBPS/sub/ch.xhtml",
            bookDirectory: bookDir
        )
        XCTAssertNotNil(u)
        XCTAssertTrue(u!.path.hasSuffix("OEBPS/images/a.png"))
    }

    func testDataURIPassthrough() {
        let src = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let u = EPUBLocalImageResolver.resolve(src: src, chapterHref: "OEBPS/ch1.xhtml", bookDirectory: bookDir)
        XCTAssertEqual(u?.scheme, "data")
    }

    func testNormalizeRelativeEscapesRoot() {
        let s = EPUBLocalImageResolver.normalizeRelative(baseDir: "OEBPS", relative: "../../secret")
        XCTAssertEqual(s, "")
    }

    func testArticleRemoteUnchangedWithoutContext() {
        // ContentBlockParser without epub context should still drop relative paths
        let html = #"<p>Hi</p><img src="images/a.png"/><img src="https://example.com/x.png"/>"#
        let blocks = ContentBlockParser.parse(html)
        let imgs = blocks.compactMap { b -> String? in
            if case .image(let u) = b { return u }
            return nil
        }
        XCTAssertEqual(imgs.count, 1)
        XCTAssertTrue(imgs[0].hasPrefix("https://"))
    }

    func testParserResolvesLocalWithContext() {
        let html = #"<p>Hi</p><img src="images/a.png"/>"#
        let blocks = ContentBlockParser.parse(
            html,
            epubChapterHref: "OEBPS/ch1.xhtml",
            epubBookDirectory: bookDir
        )
        let imgs = blocks.compactMap { b -> String? in
            if case .image(let u) = b { return u }
            return nil
        }
        XCTAssertEqual(imgs.count, 1)
        XCTAssertTrue(imgs[0].hasPrefix("file://"))
        XCTAssertTrue(imgs[0].contains("OEBPS/images/a.png"))
    }
}
