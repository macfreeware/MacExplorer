import Foundation

/// Kenar çubuğundaki yer imi: yerel klasör ya da sunucudaki / telefondaki bir klasör.
public struct FolderBookmark: TrackedFolder, Codable {
    public var address: String
    /// Eklendiği andaki ad (klasöre o an ulaşılamasa da görünür); klasörün adı değişince o da değişir.
    public private(set) var name: String
    /// Aynı klasörün ikinci kez eklenmesini önleyen anahtar.
    public var key: String
    /// 1.3.21 ve öncesinin kayıtlarında yoktur; ilk denetimde eklenir (bkz. `check`).
    public var fileBookmark: Data?

    public init(url: URL, name: String) {
        address = FolderTracking.address(for: url)
        self.name = name
        key = Self.key(for: url)
        fileBookmark = FolderTracking.fileBookmark(for: url)
    }

    /// Görünen konum (ipucu): yol ya da "sftp://ali@sunucu/var/www".
    public var location: String { url.locationKey }

    /// Yerelde diskteki gerçek yol, bağın hedefi: "/users/ali" ile "/Users/ali" aynı klasördür. Klasör yoksa yazılan yol.
    public static func key(for url: URL) -> String {
        guard !url.isRemote else { return url.locationKey }
        let resolved = URL(fileURLWithPath: url.standardizedFileURL.path).resolvingSymlinksInPath()
        return (try? resolved.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath ?? resolved.path
    }

    /// Klasörün adı değiştiyse ve yer imi o adı taşıyorsa yeni adı alır (yerelleştirilmiş adlar olduğu gibi kalır).
    fileprivate func renamed(after old: FolderBookmark) -> FolderBookmark {
        let before = old.url.lastPathComponent, after = url.lastPathComponent
        guard name == before, before != after else { return self }
        var copy = self
        copy.name = after
        return copy
    }
}

/// Yer imleri, eklenme sırasıyla; bir klasör en çok bir kez bulunur.
public struct BookmarkList: Codable, Equatable, Sendable {
    public private(set) var items: [FolderBookmark] = []

    public init() {}

    public func bookmark(for url: URL) -> FolderBookmark? {
        let key = FolderBookmark.key(for: url)
        return items.first { $0.key == key }
    }

    /// Zaten varsa liste değişmez ve false döner.
    @discardableResult
    public mutating func add(_ url: URL, name: String) -> Bool {
        guard bookmark(for: url) == nil else { return false }
        items.append(FolderBookmark(url: url, name: name))
        return true
    }

    public mutating func remove(_ bookmark: FolderBookmark) {
        items.removeAll { $0.key == bookmark.key }
    }

    /// Taşınan ya da adı değişen öğeler, yapıldıkları sırayla. Çöp Sepeti'ne giden klasör izlenmez: yer imi eski yerini
    /// gösterir, klasör geri gelince çalışır. Liste değiştiyse true.
    @discardableResult
    public mutating func move(_ moves: [(from: URL, to: URL)]) -> Bool {
        let before = items
        var parts = FolderTracking.parts(of: items.map(\.key))
        for (from, to) in moves where parts.contains(FolderTracking.name(of: from)) && !FolderTracking.isInTrash(to.path) {
            let oldKey = FolderTracking.formerKey(for: from)
            replace { $0.moved(from: oldKey, to: to) }
            parts = FolderTracking.parts(of: items.map(\.key))
        }
        return items != before
    }

    /// Arka planda yapılan denetimin sonucu; bu arada değişen kayda dokunulmaz.
    public mutating func apply(_ checks: [(FolderBookmark, FolderCheck<FolderBookmark>)]) {
        for (old, check) in checks {
            guard case .updated(let new) = check, !FolderTracking.isInTrash(new.key) else { continue }
            replace { $0 == old ? new : nil }
        }
    }

    private mutating func replace(_ change: (FolderBookmark) -> FolderBookmark?) {
        var seen: Set<String> = []
        items = items.map { old in change(old).map { $0.renamed(after: old) } ?? old }.filter { seen.insert($0.key).inserted }
    }
}
