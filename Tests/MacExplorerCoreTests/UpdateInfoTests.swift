import XCTest
@testable import MacExplorerCore

final class UpdateInfoTests: XCTestCase {
    func testParseRelease() throws {
        let json = """
        {"tag_name":"v1.3.0","description":"Notlar","_links":{"self":"https://gitlab.com/freeware2/macexplorer/-/releases/v1.3.0"},
         "assets":{"links":[
           {"name":"MacExplorer.zip","url":"https://gitlab.com/a","direct_asset_url":"https://gitlab.com/d/MacExplorer.zip"},
           {"name":"MacExplorer.zip.sha256","url":"https://gitlab.com/b"}]}}
        """
        let r = try UpdateInfo.parse(Data(json.utf8))
        XCTAssertEqual(r.version, "1.3.0")
        XCTAssertEqual(r.notes, "Notlar")
        XCTAssertEqual(r.archive?.absoluteString, "https://gitlab.com/d/MacExplorer.zip")
        XCTAssertEqual(r.checksum?.absoluteString, "https://gitlab.com/b")
        XCTAssertEqual(r.page?.lastPathComponent, "v1.3.0")
    }

    func testParseReleaseWithoutAssets() throws {
        let r = try UpdateInfo.parse(Data(#"{"tag_name":"1.2.1"}"#.utf8))
        XCTAssertEqual(r.version, "1.2.1")
        XCTAssertNil(r.archive)
    }

    func testOnlyGitLabLinksAreAccepted() throws {
        let json = """
        {"tag_name":"v2.0.0","_links":{"self":"https://evil.example/page"},"assets":{"links":[
          {"name":"MacExplorer.zip","url":"https://gitlab.com/ok","direct_asset_url":"https://evil.example/MacExplorer.zip"},
          {"name":"MacExplorer.zip.sha256","url":"http://gitlab.com/plain"}]}}
        """
        let r = try UpdateInfo.parse(Data(json.utf8))
        XCTAssertNil(r.archive)
        XCTAssertNil(r.checksum)
        XCTAssertNil(r.page)
        XCTAssertNotNil(try UpdateInfo.parse(Data(json.utf8), allowAnyHost: true).archive)
        XCTAssertFalse(UpdateInfo.isTrusted(URL(string: "https://gitlab.com.evil.example/a")!))
        XCTAssertTrue(UpdateInfo.isTrusted(URL(string: "https://gitlab.com/freeware2/a")!))
    }

    func testCanReplaceNeedsWritableAppAndFolder() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("MacExplorerUpdate-\(UUID().uuidString)", isDirectory: true)
        let app = folder.appendingPathComponent("Deneme.app", isDirectory: true)
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app.path)
            try? fm.removeItem(at: folder)
        }
        XCTAssertTrue(UpdateInfo.canReplace(app: app))
        XCTAssertFalse(UpdateInfo.canReplace(app: folder), "uzantısı .app olmayan")
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: app.path)
        XCTAssertFalse(UpdateInfo.canReplace(app: app), "paket salt okunur")
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app.path)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        XCTAssertFalse(UpdateInfo.canReplace(app: app), "klasör salt okunur")
    }

    func testVersionCompare() {
        XCTAssertTrue(UpdateInfo.isNewer("1.2.2", than: "1.2.1"))
        XCTAssertTrue(UpdateInfo.isNewer("1.10", than: "1.9"))
        XCTAssertTrue(UpdateInfo.isNewer("1.2.1", than: "1.2"))
        XCTAssertFalse(UpdateInfo.isNewer("1.2", than: "1.2.0"))
        XCTAssertFalse(UpdateInfo.isNewer("1.2.1", than: "1.2.1"))
        XCTAssertFalse(UpdateInfo.isNewer("1.2.0", than: "1.3"))
    }

    func testHighlights() {
        let notes = """
        Apple Silicon ve Intel, macOS 15 ve üstü.

        ## Kurulum

        1.3.0 ve sonrası kuruluysa güncellemeyi uygulama içinden alabilirsiniz.

        ```
        xattr -dr com.apple.quarantine /Applications/MacExplorer.app
        ```

        ## 1.3.9'dan bu yana

        - **Yeni temalar**: Windows 11 ve Kutup.
        - **Menü simgeleri**: Kes, Kopyala.

        ## Denenecekler

        - Temaları değiştirmek.

        ---

        Apple Silicon and Intel, macOS 15 or later. Unzip and move the app. New since 1.3.9: five new themes and menu icons.
        """
        let tr = UpdateInfo.highlights(from: notes, english: false)
        XCTAssertTrue(tr.hasPrefix("## 1.3.9'dan bu yana"))
        XCTAssertTrue(tr.contains("**Yeni temalar**"))
        XCTAssertFalse(tr.contains("Kurulum"))
        XCTAssertFalse(tr.contains("xattr"))
        XCTAssertFalse(tr.contains("Denenecekler"))
        XCTAssertFalse(tr.contains("Apple Silicon"))
        XCTAssertEqual(UpdateInfo.highlights(from: notes, english: true), "New since 1.3.9: five new themes and menu icons.")
        // Beklenen biçim yoksa not olduğu gibi kalır
        XCTAssertEqual(UpdateInfo.highlights(from: "Küçük düzeltmeler.", english: false), "Küçük düzeltmeler.")
        XCTAssertEqual(UpdateInfo.highlights(from: "Küçük düzeltmeler.", english: true), "Küçük düzeltmeler.")
    }

    func testCheckDue() {
        let now = Date(timeIntervalSince1970: 1_800_000_000), hour: TimeInterval = 3600
        func due(_ secondsAgo: TimeInterval, _ interval: TimeInterval) -> Bool {
            UpdateInfo.isCheckDue(lastCheck: now.addingTimeInterval(-secondsAgo), now: now, interval: interval)
        }
        XCTAssertTrue(UpdateInfo.isCheckDue(lastCheck: Date(timeIntervalSince1970: 0), now: now, interval: UpdateInfo.runningInterval))   // hiç denetlenmedi
        // Açılışta: bir saatten eski denetim yenilenir.
        XCTAssertTrue(due(2 * hour, UpdateInfo.launchInterval))
        XCTAssertFalse(due(0.5 * hour, UpdateInfo.launchInterval))
        // Açık kaldıkça: altı saat.
        XCTAssertTrue(due(7 * hour, UpdateInfo.runningInterval))
        XCTAssertFalse(due(5 * hour, UpdateInfo.runningInterval))
        XCTAssertTrue(due(-hour, UpdateInfo.runningInterval))       // saat geri alındı
    }

    func testShouldOffer() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func offer(_ version: String, skipped: String? = nil, snoozed: String? = nil, hoursAgo: Double = 0) -> Bool {
            UpdateInfo.shouldOffer(version, skipped: skipped, snoozed: snoozed, snoozedAt: now.addingTimeInterval(-hoursAgo * 3600), now: now)
        }
        XCTAssertTrue(offer("1.3.21"))
        XCTAssertFalse(offer("1.3.21", skipped: "1.3.21"))
        XCTAssertFalse(offer("1.3.21", skipped: "1.3.21", snoozed: "1.3.21", hoursAgo: 48))
        XCTAssertFalse(offer("1.3.21", snoozed: "1.3.21", hoursAgo: 23))
        XCTAssertTrue(offer("1.3.21", snoozed: "1.3.21", hoursAgo: 25))
        XCTAssertTrue(offer("1.3.22", skipped: "1.3.21", snoozed: "1.3.21", hoursAgo: 1))   // daha yeni sürüm
    }

    func testChecksum() {
        let hex = String(repeating: "aB", count: 32)
        XCTAssertEqual(UpdateInfo.parseChecksum("\(hex)  MacExplorer.zip\n"), hex.lowercased())
        XCTAssertEqual(UpdateInfo.parseChecksum(hex), hex.lowercased())
        XCTAssertNil(UpdateInfo.parseChecksum("xyz  MacExplorer.zip"))
        XCTAssertNil(UpdateInfo.parseChecksum(""))
    }
}
