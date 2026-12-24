import XCTest
@testable import MacExplorerCore

final class BookmarkTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("Yer İmi \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    func testSameFolderIsAddedOnce() throws {
        var list = BookmarkList()
        XCTAssertTrue(list.add(folder, name: "A"))
        XCTAssertFalse(list.add(folder, name: "B"))
        XCTAssertFalse(list.add(URL(fileURLWithPath: folder.path + "/"), name: "B"))
        XCTAssertFalse(list.add(folder.appendingPathComponent("x/.."), name: "B"))
        // Ayrışık Unicode (İ = I + ̇) aynı klasördür.
        XCTAssertFalse(list.add(URL(fileURLWithPath: folder.path.decomposedStringWithCanonicalMapping), name: "B"))
        XCTAssertEqual(list.items.map(\.name), ["A"])

        let link = folder.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        defer { try? FileManager.default.removeItem(at: link) }
        XCTAssertFalse(list.add(link, name: "B"))
    }

    /// Adres çubuğuna küçük harfle yazılan yol; büyük / küçük harf ayıran diskte ayrı klasördür.
    func testCaseVariantIsSameFolderOnCaseInsensitiveDisk() throws {
        let lower = URL(fileURLWithPath: folder.deletingLastPathComponent().path + "/" + folder.lastPathComponent.replacingOccurrences(of: "Yer", with: "yer"))
        try XCTSkipUnless(FileManager.default.fileExists(atPath: lower.path))
        var list = BookmarkList()
        list.add(folder, name: "A")
        XCTAssertFalse(list.add(lower, name: "B"))
    }

    func testRemote() {
        var list = BookmarkList()
        XCTAssertTrue(list.add(URL(string: "sftp://ali:gizli@Sunucu/var/www/")!, name: "www"))
        XCTAssertFalse(list.add(URL(string: "sftp://ali@sunucu/var/www")!, name: "www"))
        XCTAssertTrue(list.add(URL(string: "sftp://ali@sunucu/var")!, name: "var"))
        XCTAssertFalse(list.items[0].address.contains("gizli"))
        XCTAssertFalse(list.items[0].key.contains("gizli"))
        XCTAssertTrue(list.items[0].url.isRemote)
    }

    func testRemoveAndCoding() throws {
        var list = BookmarkList()
        list.add(folder, name: "A")
        list.add(URL(fileURLWithPath: "/olmayan/klasör"), name: "Yok")
        var decoded = try JSONDecoder().decode(BookmarkList.self, from: JSONEncoder().encode(list))
        XCTAssertEqual(decoded, list)
        XCTAssertEqual(decoded.items[0].url.locationKey, folder.locationKey)
        decoded.remove(try XCTUnwrap(decoded.bookmark(for: folder)))
        XCTAssertEqual(decoded.items.map(\.name), ["Yok"])
        XCTAssertTrue(decoded.add(folder, name: "A"))
    }
}
