import XCTest
@testable import MacExplorerCore

final class RarArchiveTests: XCTestCase {
    func testParsesUnrarListing() {
        let text = """

        UNRAR 7.23 freeware      Copyright (c) 1993-2026 Alexander Roshal

        Archive: /x/parca.part1.rar
        Details: RAR 5, volume 1

                Name: src/şğü İÖ: not.txt
                Type: File
                Size: 21
         Packed size: 21
               Ratio: 100%
               mtime: 2026-12-29 20:16:49,369003975
          Attributes: -rw-r--r--
               Flags: encrypted\u{20}

                Name: src/büyük.bin
                Type: File
                Size: 400000
               Ratio: -->

        Archive: /x/parca.part2.rar
        Details: RAR 5, volume 2

                Name: src/büyük.bin
                Type: File
                Size: 400000
               Ratio: <--

                Name: src
                Type: Directory

                Name: bag
                Type: Unix symbolic link
              Target: src

        Cannot find volume /x/parca.part3.rar\u{20}\u{20}
        """
        let listing = RarArchive.parse(text)
        XCTAssertTrue(listing.isRecognized)
        XCTAssertFalse(listing.needsPassword)
        XCTAssertEqual(listing.missingVolume, "parca.part3.rar")
        XCTAssertEqual(listing.items.map(\.name), ["src/şğü İÖ: not.txt", "src/büyük.bin", "src", "bag"])
        XCTAssertEqual(listing.items.map(\.size), [21, 400000, 0, 0])
        XCTAssertEqual(listing.items.map(\.isDirectory), [false, false, true, false])
        XCTAssertEqual(listing.items.map(\.isEncrypted), [true, false, false, false])
        XCTAssertTrue(listing.items[3].isLink)
        XCTAssertEqual(Calendar.current.component(.year, from: listing.items[0].modified!), 2026)

        let locked = RarArchive.parse("\nIncorrect password for a.rar\nArchive: a.rar\nDetails: RAR 5, encrypted headers\n")
        XCTAssertTrue(locked.needsPassword)
        XCTAssertTrue(locked.items.isEmpty)
        XCTAssertFalse(RarArchive.parse("a.rar is not RAR archive\n").isRecognized)
    }

    func testFindsFirstVolume() {
        let present: Set<String> = ["a.part1.rar", "b.part001.rar", "c.rar", "c.r00", "d.r00", "tek.rar"]
        let exists: (URL) -> Bool = { present.contains($0.lastPathComponent) }
        func first(_ name: String) -> String { RarArchive.firstVolume(of: URL(fileURLWithPath: "/x/" + name), exists: exists).lastPathComponent }
        XCTAssertEqual(first("a.part3.rar"), "a.part1.rar")
        XCTAssertEqual(first("a.part1.rar"), "a.part1.rar")
        XCTAssertEqual(first("b.part012.rar"), "b.part001.rar")
        XCTAssertEqual(first("c.r01"), "c.rar")
        XCTAssertEqual(first("d.r00"), "d.r00")   // ilk parça yok
        XCTAssertEqual(first("e.part2.rar"), "e.part2.rar")
        XCTAssertEqual(first("belge.zip"), "belge.zip")
        func multi(_ name: String) -> Bool { RarArchive.isMultiVolume(URL(fileURLWithPath: "/x/" + name), exists: exists) }
        XCTAssertTrue(multi("a.part1.rar"))
        XCTAssertTrue(multi("c.rar"))
        XCTAssertFalse(multi("tek.rar"))
        XCTAssertFalse(multi("partiler.rar"))
    }

    func testPrefersUnrarInsideMacRAR() {
        let home = URL(fileURLWithPath: "/Users/ali"), app = URL(fileURLWithPath: "/Applications/MacRAR.app")
        XCTAssertTrue(RarArchive.tool(macRAR: app, home: home) { _ in true }!.path.hasPrefix("/Applications/MacRAR.app/Contents/Resources/unrar/"))
        XCTAssertEqual(RarArchive.tool(macRAR: app, home: home) { $0.hasPrefix("/Users/ali") }?.path,
                       "/Users/ali/Library/Application Support/MacRAR/tools/rar/unrar")
        XCTAssertNil(RarArchive.tool(macRAR: nil, home: home) { _ in false })
    }

    func testListLineKeepsTrailingSpaces() {
        XCTAssertEqual(RarArchive.listLine("a b/c.txt"), "a b/c.txt")
        XCTAssertEqual(RarArchive.listLine("c.txt  "), "c.txt??")
    }

    func testQuarantineIsCarriedOver() throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("Karantina \(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let archive = root.appendingPathComponent("a.rar"), out = root.appendingPathComponent("çıkan"), file = out.appendingPathComponent("x/y")
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01]).write(to: archive)
        try Data().write(to: file)
        XCTAssertTrue(RarArchive.isRAR(archive))
        XCTAssertFalse(RarArchive.isRAR(file))
        Quarantine.propagate(from: archive, to: [out])
        XCTAssertNil(Quarantine.value(of: file))   // işaretsiz arşiv: dokunulmaz
        let mark = Data("0081;00000000;Deneme;".utf8)
        XCTAssertEqual(mark.withUnsafeBytes { setxattr(archive.path, "com.apple.quarantine", $0.baseAddress, mark.count, 0, 0) }, 0)
        Quarantine.propagate(from: archive, to: [out])
        for url in [out, file.deletingLastPathComponent(), file] { XCTAssertNotNil(Quarantine.value(of: url), url.path) }
    }
}
