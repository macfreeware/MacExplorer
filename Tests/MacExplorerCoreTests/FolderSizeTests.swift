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
        XCTAssertEqual(FolderSize.measure(root)?.bytes, 0)
        var expected: Int64 = 0
        for i in 0..<1500 {   // çekirdeğin tek yanıtına sığmayan klasör
            try Data(count: i % 7).write(to: root.appendingPathComponent("a/dosya \(i)"))
            expected += Int64(i % 7)
        }
        try Data(count: 1_000_000).write(to: root.appendingPathComponent("a/Çok Uzun Adlı Klasör/b/.gizli"))
        expected += 1_000_000
        // Bağın hedefi sayılmaz.
        try fm.createSymbolicLink(at: root.appendingPathComponent("bağ"), withDestinationURL: root.appendingPathComponent("a"))
        XCTAssertEqual(FolderSize.measure(root), .init(bytes: expected))
        XCTAssertNil(FolderSize.measure(root.appendingPathComponent("bağ")))
        XCTAssertNil(FolderSize.measure(root.appendingPathComponent("yok")))
        XCTAssertNil(FolderSize.measure(root, isCancelled: { true }))
    }

    func testAccessFollowsMacOSPrivacyRules() {
        let home = URL(fileURLWithPath: "/Users/ali")
        func access(_ path: String) -> FolderSize.Access { FolderSize.access(to: URL(fileURLWithPath: path), home: home) }
        for path in ["/", "/Users", "/Users/ali", "/Users/ali/Library", "/Users/ali/Library/Mail", "/Users/ali/.Trash"] {
            XCTAssertEqual(access(path), .fullDiskAccess, path)
        }
        for path in ["/Users/ali/Desktop", "/Users/ali/Documents", "/Users/ali/Downloads"] { XCTAssertEqual(access(path), .onceOpened, path) }
        for path in ["/Users/ali/Music", "/Users/ali/Movies", "/Users/ali/Pictures", "/Users/ali/Projeler", "/Users/ali/Documents/Rapor",
                     "/Applications", "/Users/alican", "/Users/ali/Documents 2"] {
            XCTAssertEqual(access(path), .free, path)
        }
        func asking(_ path: String) -> String? { FolderSize.askingFolder(of: URL(fileURLWithPath: path), home: home) }
        XCTAssertEqual(asking("/Users/ali/Documents"), "Documents")
        XCTAssertEqual(asking("/Users/ali/Downloads/a/b"), "Downloads")
        XCTAssertNil(asking("/Users/ali/Documents 2"))
        XCTAssertNil(asking("/Users/ali"))
    }

    /// Fotoğraflar arşivine girilmezse toplam eksiktir ve öyle bildirilir; dosya izni olmayan klasör ise sessizce atlanır.
    func testReportsRefusedPhotoLibrary() throws {
        let library = root.appendingPathComponent("a/Arşiv.photoslibrary")
        try fm.createDirectory(at: library, withIntermediateDirectories: true)
        try Data(count: 300).write(to: library.appendingPathComponent("foto"))
        try Data(count: 20).write(to: root.appendingPathComponent("a/not"))
        XCTAssertEqual(FolderSize.measure(root), .init(bytes: 320))
        XCTAssertEqual(FolderSize.measure(root, opensPhotos: { false }), .init(bytes: 20, isRefused: true))
        XCTAssertEqual(FolderSize.measure(library, opensPhotos: { false }), .init(isRefused: true))
        let closed = root.appendingPathComponent("a/Çok Uzun Adlı Klasör")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: closed.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed.path) }
        XCTAssertEqual(FolderSize.measure(root), .init(bytes: 320))
        XCTAssertNil(FolderSize.measure(closed))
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
        XCTAssertEqual(FolderSize.measure(item.url)?.bytes, 1234)
        let file = root.appendingPathComponent("dosya"), link = root.appendingPathComponent("bağ")
        try Data(count: 5000).write(to: file)
        try fm.createSymbolicLink(at: link, withDestinationURL: item.url)
        XCTAssertFalse(FileItem(url: file).hasContents)
        XCTAssertFalse(FileItem(url: link).hasContents)
        // Boyuta göre sıralarken dosyaların arasında ölçülmüş boyutuyla yer alır.
        let sorted = FileSort(column: .size, ascending: true).sorted([FileItem(url: file), item]) { FolderSize.measure($0)?.bytes }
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
