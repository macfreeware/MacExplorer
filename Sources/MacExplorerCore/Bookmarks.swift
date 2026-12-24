import Foundation

/// Kenar çubuğundaki yer imi: yerel klasör ya da sunucudaki / telefondaki bir klasör.
public struct FolderBookmark: Codable, Equatable, Sendable {
    /// Yerelde yol, uzakta parolasız tam adres.
    public let address: String
    /// Eklendiği andaki ad (klasöre o an ulaşılamasa da görünür).
    public let name: String
    /// Aynı klasörün ikinci kez eklenmesini önleyen anahtar.
    public let key: String

    public init(url: URL, name: String) {
        if url.isRemote {
            var c = URLComponents(url: url, resolvingAgainstBaseURL: false)
            c?.password = nil
            address = c?.string ?? url.absoluteString
        } else {
            address = url.standardizedFileURL.path
        }
        self.name = name
        key = Self.key(for: url)
    }

    public var url: URL {
        if address.contains("://"), let url = URL(string: address), url.isRemote { return url }
        return URL(fileURLWithPath: address, isDirectory: true)
    }

    /// Görünen konum (ipucu): yol ya da "sftp://ali@sunucu/var/www".
    public var location: String { url.locationKey }

    /// Yerelde diskteki gerçek yol: "/users/ali" ile "/Users/ali" aynı klasördür. Klasör yoksa yazılan yol.
    public static func key(for url: URL) -> String {
        guard !url.isRemote else { return url.locationKey }
        let resolved = URL(fileURLWithPath: url.standardizedFileURL.path).resolvingSymlinksInPath()
        return (try? resolved.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath ?? resolved.path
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
}
