import XCTest
@testable import Harbor

final class ReadiumStateSyncTests: XCTestCase {
    override func setUp() {
        super.setUp()
        AppStorageEnvironment.install(AppStorageEnvironment.makeEphemeral(label: "ReadiumState-\(UUID().uuidString)"))
    }

    func testSnapshotRoundTrip() {
        let bookID = UUID()
        _ = BookBookmarkStore.add(bookID: bookID, title: "bm1", locatorJSON: #"{"href":"a"}"#)
        _ = BookHighlightStore.add(bookID: bookID, locatorJSON: #"{"href":"b"}"#, note: "note")
        let snap = ReadiumStateSync.saveSnapshot(bookID: bookID)
        XCTAssertEqual(snap.bookID, bookID)
        XCTAssertEqual(snap.bookmarks.count, 1)
        XCTAssertEqual(snap.highlights.count, 1)

        // Clear by applying empty-ish then re-apply
        let loaded = ReadiumStateSync.loadSnapshot(bookID: bookID)
        XCTAssertNotNil(loaded)
        XCTAssertEqual(loaded?.bookmarks.first?.title, "bm1")
        XCTAssertEqual(loaded?.highlights.first?.note, "note")
    }
}

    func testMergePrefersNewerUpdatedAt() {
        let bookID = UUID()
        let older = ReadiumReadingState(
            bookID: bookID,
            locatorJSON: #"{"href":"old"}"#,
            bookmarks: [],
            highlights: [],
            updatedAt: Date(timeIntervalSince1970: 1000)
        )
        let newer = ReadiumReadingState(
            bookID: bookID,
            locatorJSON: #"{"href":"new"}"#,
            bookmarks: [],
            highlights: [],
            updatedAt: Date(timeIntervalSince1970: 2000)
        )
        let m = ReadiumStateSync.merge(local: older, remote: newer)
        XCTAssertEqual(m.locatorJSON, #"{"href":"new"}"#)
        let m2 = ReadiumStateSync.merge(local: newer, remote: older)
        XCTAssertEqual(m2.locatorJSON, #"{"href":"new"}"#)
    }
