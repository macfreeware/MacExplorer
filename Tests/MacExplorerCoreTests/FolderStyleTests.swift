import XCTest
@testable import MacExplorerCore

final class FolderStyleTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default
    private let red = FolderStyle(color: "red", symbol: "star.fill")

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("Görünüm \(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    private func folder(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func check(_ book: inout FolderStyleBook) {
        book.apply(book.folders.values.compactMap { folder in folder.check().map { (folder, $0) } })
    }

    func testSetLookUpAndClear() throws {
        let a = try folder("İş/Proje"), other = try folder("Diğer/Proje")
        var book = FolderStyleBook()
        book.set(red, for: a)
        XCTAssertEqual(book.style(for: a), red)
        XCTAssertEqual(book.style(for: URL(fileURLWithPath: a.path + "/")), red)
        XCTAssertNil(book.style(for: other))
        XCTAssertNil(book.style(for: a.deletingLastPathComponent()))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: a.path).isEmpty)
        // Bağ olan üst klasörden gelinen yol aynı klasördür; klasörün bağı ise ayrı öğedir.
        let link = root.appendingPathComponent("bağ")
        try fm.createSymbolicLink(at: link, withDestinationURL: a.deletingLastPathComponent())
        XCTAssertEqual(book.style(for: link.appendingPathComponent("Proje")), red)
        XCTAssertNil(book.style(for: link))
        book.set(FolderStyle(), for: a)
        XCTAssertTrue(book.isEmpty)
    }

    func testMovesFollowFolderAndSubfolders() throws {
        let sub = try folder("A/Alt"), a = root.appendingPathComponent("A"), b = root.appendingPathComponent("B")
        _ = try folder("AB")
        var book = FolderStyleBook()
        book.set(red, for: a)
        book.set(FolderStyle(emoji: "🚀"), for: sub)
        book.set(FolderStyle(color: "blue"), for: root.appendingPathComponent("AB"))
        try fm.moveItem(at: a, to: b)
        XCTAssertTrue(book.move([(a, b)]))
        XCTAssertEqual(book.style(for: b), red)
        XCTAssertEqual(book.style(for: b.appendingPathComponent("Alt"))?.emoji, "🚀")
        XCTAssertEqual(book.style(for: root.appendingPathComponent("AB"))?.color, "blue")
        XCTAssertNil(book.style(for: a))
        XCTAssertFalse(book.move([(a, b)]))
    }

    /// "Değiştir": eski klasör çöpe, yenisi yerine; geri alınca ikisi de kendi görünümüyle döner.
    func testReplaceAndUndo() throws {
        let old = try folder("Hedef/X"), new = try folder("Kaynak/X"), trashed = root.appendingPathComponent("Çöp/X")
        var book = FolderStyleBook()
        book.set(red, for: old)
        book.set(FolderStyle(color: "green"), for: new)
        book.move([(old, trashed), (new, old)])
        XCTAssertEqual(book.style(for: old)?.color, "green")
        book.move([(old, new), (trashed, old)])
        XCTAssertEqual(book.style(for: old), red)
        XCTAssertEqual(book.style(for: new)?.color, "green")
    }

    func testFindsFolderMovedByAnotherApp() throws {
        let a = try folder("A/Proje"), target = try folder("C").appendingPathComponent("Yeni Ad")
        var book = FolderStyleBook()
        book.set(red, for: a)
        check(&book)
        XCTAssertEqual(book.style(for: a), red)
        try fm.moveItem(at: a, to: target)
        check(&book)
        XCTAssertEqual(book.style(for: target), red)
        XCTAssertEqual(book.folders.count, 1)
        // Üst klasörün adı değişti.
        try fm.moveItem(at: root.appendingPathComponent("C"), to: root.appendingPathComponent("D"))
        check(&book)
        XCTAssertEqual(book.style(for: root.appendingPathComponent("D/Yeni Ad")), red)
        // Silindi: kayıt etkisiz kalır (çıkarılmış disk olabilir).
        try fm.removeItem(at: root.appendingPathComponent("D"))
        check(&book)
        XCTAssertEqual(book.folders.count, 1)
    }

    /// "docs" → "Docs": on a case-insensitive disk the old path still opens and leads to the new name.
    func testCaseOnlyRenameIsFollowed() throws {
        try XCTSkipIf(try root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames == true)
        let lower = try folder("docs"), upper = root.appendingPathComponent("Docs")
        var book = FolderStyleBook(), list = BookmarkList()
        book.set(red, for: lower)
        list.add(lower, name: "docs")
        XCTAssertEqual(rename(lower.path, upper.path), 0)
        XCTAssertTrue(book.move([(lower, upper)]))
        XCTAssertEqual(book.style(for: upper), red)
        XCTAssertTrue(list.move([(lower, upper)]))
        XCTAssertEqual(list.items.map(\.name), ["Docs"])
        XCTAssertNotNil(list.bookmark(for: upper))

        // The same rename made by another app (Finder).
        let other = try folder("notes"), otherUpper = root.appendingPathComponent("Notes")
        book.set(FolderStyle(color: "blue"), for: other)
        list.add(other, name: "notes")
        XCTAssertEqual(rename(other.path, otherUpper.path), 0)
        check(&book)
        XCTAssertEqual(book.style(for: otherUpper)?.color, "blue")
        list.apply(list.items.compactMap { item in item.check().map { (item, $0) } })
        XCTAssertEqual(list.items.map(\.name), ["Docs", "Notes"])
        XCTAssertNotNil(list.bookmark(for: otherUpper))
    }

    /// A folder in the Trash of a disk that is not mounted is not gone: the disk may come back.
    func testTrashOnUnmountedDiskIsKept() {
        let path = "/Volumes/Missing Disk \(UUID().uuidString)/.Trashes/501/X"
        XCTAssertFalse(FolderTracking.isMissing(path))
        XCTAssertTrue(FolderTracking.isMissing(root.appendingPathComponent("missing").path))
        if let startup = try? FileManager.default.destinationOfSymbolicLink(atPath: "/Volumes/Macintosh HD"), startup == "/" {
            XCTAssertTrue(FolderTracking.isMissing("/Volumes/Macintosh HD/missing-\(UUID().uuidString)"))
        }
        var book = FolderStyleBook()
        book.set(red, for: URL(fileURLWithPath: path, isDirectory: true))
        check(&book)
        XCTAssertFalse(book.isEmpty)
    }

    /// A folder moved onto the path of a folder deleted outside MacExplorer takes the path over from the record left there.
    func testMovedFolderWinsOverRecordLeftAtTarget() throws {
        let a = try folder("x/A"), target = try folder("y/A")
        var book = FolderStyleBook()
        book.set(red, for: a)
        book.set(FolderStyle(color: "blue"), for: target)
        try fm.removeItem(at: target)
        try fm.moveItem(at: a, to: target)
        let checks = book.folders.values.compactMap { folder in folder.check().map { (folder, $0) } }
        for order in [checks, checks.reversed()] {
            var copy = book
            copy.apply(order)
            XCTAssertEqual(copy.style(for: target), red)
            XCTAssertEqual(copy.folders.count, 1)
        }
    }

    /// Permanent deletion: the records of the folder and of the folders inside it go; a new folder there starts plain.
    func testRemoveForgetsFolderAndSubfolders() throws {
        let a = try folder("A"), sub = try folder("A/Alt"), ab = try folder("AB")
        var book = FolderStyleBook()
        for url in [a, sub, ab] { book.set(red, for: url) }
        try fm.removeItem(at: a)
        book.remove([a])
        XCTAssertEqual(book.folders.count, 1)
        XCTAssertEqual(book.style(for: ab), red)
        XCTAssertNil(book.style(for: try folder("A")))
    }

    func testEmptiedTrashIsForgotten() throws {
        let trashed = try folder(".Trash/X")
        var book = FolderStyleBook()
        book.set(red, for: trashed)
        check(&book)
        XCTAssertFalse(book.isEmpty)
        try fm.removeItem(at: trashed)
        check(&book)
        XCTAssertTrue(book.isEmpty)
    }

    func testRemoteAndCoding() throws {
        let www = URL(string: "sftp://ali:gizli@Sunucu/var/www/")!
        var book = FolderStyleBook()
        book.set(red, for: www)
        book.set(FolderStyle(color: "pembe"), for: try folder("A"))
        let data = try JSONEncoder().encode(book)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("gizli"))
        var decoded = try JSONDecoder().decode(FolderStyleBook.self, from: data)
        XCTAssertEqual(decoded, book)
        XCTAssertEqual(decoded.style(for: URL(string: "sftp://ali@sunucu/var/www")!), red)
        XCTAssertEqual(decoded.style(for: root.appendingPathComponent("A"))?.color, "pembe")
        decoded.move([(URL(string: "sftp://ali@sunucu/var")!, URL(string: "sftp://ali@sunucu/srv")!)])
        XCTAssertEqual(decoded.style(for: URL(string: "sftp://ali@sunucu/srv/www")!), red)
    }

    func testEmoji() {
        XCTAssertEqual(FolderStyle.emoji(in: "a🚀❤️ "), "❤️")
        XCTAssertEqual(FolderStyle.emoji(in: "👨‍👩‍👧"), "👨‍👩‍👧")
        XCTAssertEqual(FolderStyle.emoji(in: "1️⃣"), "1️⃣")
        XCTAssertNil(FolderStyle.emoji(in: "12 ab ™"))
        XCTAssertNil(FolderStyle.emoji(in: ""))
    }

    func testBookmarksFollowFolders() throws {
        let a = try folder("Proje"), b = root.appendingPathComponent("Yeni"), c = root.appendingPathComponent("Son")
        var list = BookmarkList()
        list.add(a, name: "Proje")
        list.move([(a, root.appendingPathComponent(".Trash/Proje"))])
        XCTAssertEqual(list.items[0].url.locationKey, a.locationKey)
        try fm.moveItem(at: a, to: b)
        XCTAssertTrue(list.move([(a, b)]))
        XCTAssertEqual(list.items.map(\.name), ["Yeni"])
        try fm.moveItem(at: b, to: c)
        list.apply(list.items.compactMap { item in item.check().map { (item, $0) } })
        XCTAssertEqual(list.items.map(\.name), ["Son"])
        XCTAssertNotNil(list.bookmark(for: c))
        // Önceki sürümün kaydında kimlik yoktur: okunur ve ilk denetimde eklenir.
        let key = FolderBookmark.key(for: c)
        let json = try JSONSerialization.data(withJSONObject: ["items": [["address": c.path, "name": "Son", "key": key]]])
        var old = try JSONDecoder().decode(BookmarkList.self, from: json)
        old.apply(old.items.compactMap { item in item.check().map { (item, $0) } })
        XCTAssertNotNil(old.items[0].fileBookmark)
    }
}
