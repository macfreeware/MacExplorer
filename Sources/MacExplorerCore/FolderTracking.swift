import Foundation
import Darwin

/// Yolu değişse de izlenen klasör (yer imi, klasör görünümü). Klasörün kendisine hiçbir şey yazılmaz; macOS'un klasöre
/// verdiği kimlik (`fileBookmark`) kaydın yanında tutulur ve klasör aynı diskte taşınınca yeni yeri bununla bulunur.
public protocol TrackedFolder: Equatable, Sendable {
    /// Yerelde yol, uzakta parolasız tam adres.
    var address: String { get set }
    /// Aynı klasörü tanıyan anahtar.
    var key: String { get set }
    var fileBookmark: Data? { get set }
}

public enum FolderCheck<Folder: TrackedFolder>: Equatable, Sendable {
    case updated(Folder)
    /// Çöp Sepeti'ndeyken kalıcı olarak silinmiş.
    case gone
}

public enum FolderTracking {
    /// Öğenin kendisini gösteren diskteki gerçek yol ("/tmp/x" → "/private/tmp/x"). Bağın hedefine gidilmez; öğe artık
    /// yoksa üst klasörün gerçek yolundan kurulur. Uzakta konum anahtarı.
    public static func key(for url: URL) -> String {
        guard !url.isRemote else { return url.locationKey }
        let item = URL(fileURLWithPath: url.standardizedFileURL.path)
        guard item.path != "/" else { return "/" }
        let parent = item.deletingLastPathComponent().resolvingSymlinksInPath()
        if let path = canonicalPath(parent.appendingPathComponent(item.lastPathComponent)) { return path }
        return join(canonicalPath(parent) ?? parent.path, item.lastPathComponent)
    }

    /// Key of an item that is no longer at `url` (moved or deleted): only the parent is looked up on disk. After a
    /// case-only rename ("docs" → "Docs") the old path still opens on a case-insensitive disk and gives the new name.
    static func formerKey(for url: URL) -> String {
        guard !url.isRemote else { return url.locationKey }
        let item = URL(fileURLWithPath: url.standardizedFileURL.path)
        guard item.path != "/" else { return "/" }
        let parent = item.deletingLastPathComponent().resolvingSymlinksInPath()
        return join(canonicalPath(parent) ?? parent.path, item.lastPathComponent)
    }

    public static func address(for url: URL) -> String {
        guard url.isRemote else { return url.standardizedFileURL.path }
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        c?.password = nil
        return c?.string ?? url.absoluteString
    }

    /// macOS'un klasör için verdiği kimlik; uzakta, bağlarda ve olmayan klasörde yoktur.
    public static func fileBookmark(for url: URL) -> Data? {
        guard !url.isRemote else { return nil }
        let url = URL(fileURLWithPath: url.path)
        guard let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              v.isDirectory == true, v.isSymbolicLink != true else { return nil }
        return try? url.bookmarkData()
    }

    public static func isInTrash(_ path: String) -> Bool { path.contains("/.Trash/") || path.contains("/.Trashes/") }

    private static func canonicalPath(_ url: URL) -> String? {
        (try? url.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath
    }

    /// Kayıtlı yollarda geçen bütün adlar (küçük harfle): binlerce dosya taşınırken yalnızca kayıtlı bir yolun parçası
    /// olabilecek adlar için diske bakılır.
    static func parts(of keys: some Sequence<String>) -> Set<String> {
        Set(keys.flatMap { $0.lowercased().split(separator: "/").map(String.init) })
    }

    static func name(of url: URL) -> String { ((url.isRemote ? RemoteURL.path(of: url) : url.path) as NSString).lastPathComponent.lowercased() }

    static func join(_ parent: String, _ name: String) -> String { parent.hasSuffix("/") ? parent + name : parent + "/" + name }

    /// Kesin olarak yok mu: izin verilmeyen ya da takılı olmayan yer "yok" sayılmaz.
    static func isMissing(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) != 0 && errno == ENOENT && isOnMountedDisk(path)
    }

    /// A path under /Volumes/<name> belongs to the disk mounted there. While that disk is not mounted its paths do not
    /// exist either (or lead into a leftover empty folder), which says nothing about the item. The startup disk's entry
    /// is a link to "/".
    private static func isOnMountedDisk(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        guard parts.count > 1, parts[0] == "Volumes" else { return true }
        var volumes = stat(), disk = stat()
        guard stat("/Volumes", &volumes) == 0, lstat("/Volumes/" + parts[1], &disk) == 0 else { return false }
        return disk.st_mode & S_IFMT == S_IFLNK || disk.st_dev != volumes.st_dev
    }
}

extension TrackedFolder {
    public var url: URL {
        if address.contains("://"), let url = URL(string: address), url.isRemote { return url }
        return URL(fileURLWithPath: address, isDirectory: true)
    }

    /// `oldKey`'deki klasör `target`'a taşındı: kayıt o klasör ya da onun içindeki bir klasörse yeni yerini alır.
    public func moved(from oldKey: String, to target: URL) -> Self? {
        guard key == oldKey || key.hasPrefix(FolderTracking.join(oldKey, "")) else { return nil }
        let rest = key == oldKey ? "" : String(key.dropFirst(FolderTracking.join(oldKey, "").count))
        let url = rest.isEmpty ? target
            : target.isRemote ? RemoteURL.replacingPath(target, with: FolderTracking.join(RemoteURL.path(of: target), rest))
            : target.appendingPathComponent(rest, isDirectory: true)
        return relocated(to: url)
    }

    private func relocated(to url: URL) -> Self {
        var copy = self
        copy.address = FolderTracking.address(for: url)
        copy.key = FolderTracking.key(for: url)
        copy.fileBookmark = FolderTracking.fileBookmark(for: url) ?? fileBookmark
        return copy
    }

    /// Klasör başka bir uygulamada (Finder …) taşınmış mı? Diske bakar; arka planda çağrılır. nil: değişiklik yok.
    public func check() -> FolderCheck<Self>? {
        let url = self.url
        guard !url.isRemote else { return nil }
        if FolderTracking.isInTrash(key), FolderTracking.isMissing(address) { return .gone }
        var stale = false
        if let fileBookmark,
           let found = try? URL(resolvingBookmarkData: fileBookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale) {
            // After a case-only rename the old path still opens, but it leads to the new name.
            if FolderTracking.key(for: found) != key, FolderTracking.isMissing(address) || FolderTracking.key(for: url) != key {
                return .updated(relocated(to: found))
            }
            if !stale { return nil }
        }
        // Kimliği olmayan (eski sürümden) ya da kimliği eskiyen kayıt: klasör yerindeyse yenilenir.
        guard let fresh = FolderTracking.fileBookmark(for: url), fresh != fileBookmark else { return nil }
        var copy = self
        copy.fileBookmark = fresh
        return .updated(copy)
    }
}
