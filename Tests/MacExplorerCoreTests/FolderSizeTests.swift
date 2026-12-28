import XCTest
@testable import MacExplorerCore

final class FolderSizeTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("Boyut \(UUID().uuidString)")
        try fm.createDirectory(at: root.appendingPathComponent("a/Çok Uzun Adlı Klasör/b"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    func testSumsNestedAndHiddenFiles() throws {
        XCTAssertEqual(FolderSize.measure(root), 0)
        var expected: Int64 = 0
        for i in 0..<1500 {   // çekirdeğin tek yanıtına sığmayan klasör
            try Data(count: i % 7).write(to: root.appendingPathComponent("a/dosya \(i)"))
            expected += Int64(i % 7)
        }
        try Data(count: 1_000_000).write(to: root.appendingPathComponent("a/Çok Uzun Adlı Klasör/b/.gizli"))
        expected += 1_000_000
        // Bağın hedefi sayılmaz.
        try fm.createSymbolicLink(at: root.appendingPathComponent("bağ"), withDestinationURL: root.appendingPathComponent("a"))
        XCTAssertEqual(FolderSize.measure(root), expected)
        XCTAssertNil(FolderSize.measure(root.appendingPathComponent("bağ")))
        XCTAssertNil(FolderSize.measure(root.appendingPathComponent("yok")))
        XCTAssertNil(FolderSize.measure(root, isCancelled: { true }))
    }

    func testSkipsFoldersThatWouldAskForPermission() {
        let home = URL(fileURLWithPath: "/Users/ali")
        for path in ["/", "/Users", "/Users/ali", "/Users/ali/Documents", "/Users/ali/Library/Mail",
                     "/Users/ali/Pictures/Arşiv.photoslibrary"] {
            XCTAssertTrue(FolderSize.needsPermission(URL(fileURLWithPath: path), home: home), path)
        }
        for path in ["/Users/ali/Projeler", "/Users/ali/Documents/Rapor", "/Applications", "/Users/alican"] {
            XCTAssertFalse(FolderSize.needsPermission(URL(fileURLWithPath: path), home: home), path)
        }
    }

    /// Uygulama bir pakettir: listede dosya gibi durur ama boyutu içindekilerin toplamıdır.
    func testPackagesHaveContents() throws {
        let app = root.appendingPathComponent("Deneme.app/Contents")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        try Data(count: 1234).write(to: app.appendingPathComponent("Info.plist"))
        let item = FileItem(url: app.deletingLastPathComponent())
        XCTAssertFalse(item.isDirectory)
        XCTAssertNil(item.size)
        XCTAssertTrue(item.hasContents)
        XCTAssertEqual(FolderSize.measure(item.url), 1234)
        let file = root.appendingPathComponent("dosya"), link = root.appendingPathComponent("bağ")
        try Data(count: 5000).write(to: file)
        try fm.createSymbolicLink(at: link, withDestinationURL: item.url)
        XCTAssertFalse(FileItem(url: file).hasContents)
        XCTAssertFalse(FileItem(url: link).hasContents)
        // Boyuta göre sıralarken dosyaların arasında ölçülmüş boyutuyla yer alır.
        let sorted = FileSort(column: .size, ascending: true).sorted([FileItem(url: file), item]) { FolderSize.measure($0) }
        XCTAssertEqual(sorted.map(\.name), ["Deneme.app", "dosya"])
    }

    func testSortsFoldersBySize() {
        func item(_ name: String, folder: Bool, size: Int64? = nil) -> FileItem {
            FileItem(url: URL(fileURLWithPath: "/x/" + name), name: name, displayName: name, isDirectory: folder, isHidden: false,
                     isSymbolicLink: false, size: size, modified: nil, kind: "")
        }
        let items = [item("A", folder: true), item("B", folder: true), item("C", folder: true), item("d", folder: false, size: 5)]
        let sizes: [String: Int64] = ["A": 10, "B": 30]
        let sorted = FileSort(column: .size, ascending: false).sorted(items) { sizes[$0.lastPathComponent] }
        XCTAssertEqual(sorted.map(\.name), ["B", "A", "C", "d"])
        XCTAssertEqual(FileSort(column: .size, ascending: true).sorted(items).map(\.name), ["A", "B", "C", "d"])
    }
}
