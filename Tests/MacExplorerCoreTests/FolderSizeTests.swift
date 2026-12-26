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
        for path in ["/", "/Users", "/Users/ali", "/Users/ali/Documents", "/Users/ali/Library/Mail"] {
            XCTAssertTrue(FolderSize.needsPermission(URL(fileURLWithPath: path), home: home), path)
        }
        for path in ["/Users/ali/Projeler", "/Users/ali/Documents/Rapor", "/Applications", "/Users/alican"] {
            XCTAssertFalse(FolderSize.needsPermission(URL(fileURLWithPath: path), home: home), path)
        }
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
