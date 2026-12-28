import AppKit
import os
import MacExplorerCore

/// Boyut sütununda klasörlerin ve paketlerin (uygulamalar …) boyutları (Ayarlar ▸ Genel, varsayılan kapalı). macOS klasör boyutunu saklamaz, içindeki bütün
/// dosyalar sayılır; bu yüzden liste beklemez: yalnızca ekrandaki klasörler, düşük öncelikle, en çok ikisi birden ölçülür
/// ve sonuç saklanır. Başka klasöre geçince süren ölçüm bırakılır.
@MainActor
enum FolderSizes {
    enum State {
        /// Ölçülmez (ayar kapalı, sunucu, ağ diski, okunamayan klasör).
        case unavailable
        /// macOS'un gizlilik izni yok: hiç ölçülemedi ya da toplam eksik çıktı.
        case needsPermission
        case measuring
        case known(Int64)
    }

    /// Bir klasörün boyutu belli oldu (`object`: yolu) ya da boyutlar eskidi (`object` yok).
    static let didChange = Notification.Name("FolderSizesDidChange")

    private struct Entry {
        var size: Int64?
        var needsPermission = false
        var measured: Date
        var modified: Date?
        /// Last time a list asked for it: the least recently used sizes are dropped first (see `trim`).
        var used = Date()
    }

    private struct Job {
        let id = UUID()
        let path: String
        let modified: Date?
        weak var pane: PaneViewController?
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let key: Key
    }

    private struct Key: Hashable {
        let pane: ObjectIdentifier
        let path: String
    }

    private static var cache: [String: Entry] = [:]
    private static var waiting: [Job] = []
    private static var running: [Job] = []
    /// Bekleyen ve süren işler; aynı klasör aynı panel için bir kez istenir.
    private static var requested: Set<Key> = []
    private static let workers = 2
    private static let maxEntries = 5000
    /// Saklanan boyut bundan eskiyse gösterilmeye devam eder ama arkada yeniden ölçülür (derindeki değişiklikler bildirilmez).
    private static let maxAge: TimeInterval = 120

    static func state(of item: FileItem, for pane: PaneViewController) -> State {
        guard Preferences.folderSizes, item.hasContents, !item.url.isRemote else { return .unavailable }
        let path = item.url.path
        guard let entry = cache[path] else {
            enqueue(path, item.modified, pane)
            return .measuring
        }
        cache[path]?.used = Date()
        if entry.modified != item.modified || Date().timeIntervalSince(entry.measured) > maxAge { enqueue(path, item.modified, pane) }
        return entry.needsPermission ? .needsPermission : entry.size.map(State.known) ?? .unavailable
    }

    /// Ölçülmüş boyut; ölçüm başlatmaz.
    static func known(_ url: URL) -> Int64? {
        guard Preferences.folderSizes, !cache.isEmpty else { return nil }
        let path = url.path
        cache[path]?.used = Date()
        return cache[path]?.size
    }

    /// Boyutu izin olmadığı için gösterilemeyen klasör; ölçüm başlatmaz.
    static func isRefused(_ url: URL) -> Bool { Preferences.folderSizes && cache[url.path]?.needsPermission == true }

    /// Panel bu klasörü listeledi. Masaüstü, Belgeler ya da İndirilenler ise macOS izni verilmiştir: artık ölçülür.
    /// Tam Disk Erişimi açıkken not edilmez; sonradan kapatılırsa ölçüm izin penceresi açardı.
    static func opened(_ url: URL) {
        guard let name = FolderSize.askingFolder(of: url), !Preferences.openedFolders.contains(name),
              !FullDiskAccess.isGranted else { return }
        Preferences.openedFolders.insert(name)
        let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(name).path
        cache[path] = nil
        NotificationCenter.default.post(name: didChange, object: path)
    }

    /// Panel başka klasöre geçti: bekleyenler silinir, süren ölçüm bırakılır.
    static func cancel(for pane: PaneViewController) {
        waiting.removeAll { $0.pane === pane }
        for job in running where job.pane === pane { job.cancelled.withLock { $0 = true } }
        requested = requested.filter { $0.pane != ObjectIdentifier(pane) }
    }

    /// F5: hepsi yeniden ölçülür (yenisi gelene kadar eskisi görünür).
    static func markStale() {
        for path in cache.keys { cache[path]?.measured = .distantPast }
    }

    /// Taşınan, silinen ya da kopyalanan öğeler: kendi kayıtları silinir, üst klasörleri yeniden ölçülür.
    static func changed(_ urls: [URL]) {
        guard !cache.isEmpty else { return }
        let paths = Set(urls.lazy.filter { !$0.isRemote }.map(\.path))
        var parents: Set<String> = []
        for path in paths {
            var parent = (path as NSString).deletingLastPathComponent
            while parents.insert(parent).inserted, parent != "/", !parent.isEmpty { parent = (parent as NSString).deletingLastPathComponent }
        }
        for key in cache.keys {
            if parents.contains(key) { cache[key]?.measured = .distantPast }
            var part = key
            while part != "/", !part.isEmpty {
                if paths.contains(part) { cache[key] = nil; break }
                part = (part as NSString).deletingLastPathComponent
            }
        }
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    private static func enqueue(_ path: String, _ modified: Date?, _ pane: PaneViewController) {
        let key = Key(pane: ObjectIdentifier(pane), path: path)
        guard requested.insert(key).inserted else { return }
        waiting.append(Job(path: path, modified: modified, pane: pane, key: key))
        // Liste çizilirken değil, sonra.
        DispatchQueue.main.async { MainActor.assumeIsolated { startNext() } }
    }

    private static func startNext() {
        while running.count < workers, !waiting.isEmpty {
            let job = waiting.removeFirst()
            guard let pane = job.pane, pane.needsFolderSize(job.path) else {   // ekrandan çıkmış
                requested.remove(job.key)
                continue
            }
            running.append(job)
            let opened = Preferences.openedFolders
            DispatchQueue.global(qos: .utility).async {
                let total = measure(URL(fileURLWithPath: job.path, isDirectory: true), opened: opened) { job.cancelled.withLock { $0 } }
                DispatchQueue.main.async { MainActor.assumeIsolated { finish(job, total) } }
            }
        }
    }

    private static func finish(_ job: Job, _ total: FolderSize.Total?) {
        running.removeAll { $0.id == job.id }
        if !job.cancelled.withLock({ $0 }) {
            requested.remove(job.key)
            if cache.count > maxEntries { trim() }
            cache[job.path] = Entry(size: total.flatMap { $0.isRefused ? nil : $0.bytes }, needsPermission: total?.isRefused == true,
                                    measured: Date(), modified: job.modified)
            NotificationCenter.default.post(name: didChange, object: job.path)
        }
        startNext()
        if let pane = job.pane, !(waiting + running).contains(where: { $0.pane === pane }) { pane.folderSizesSettled() }
    }

    /// Drops the least recently used quarter. Clearing everything would also lose the sizes a list sorted by size is
    /// still using: they are measured again only when asked for.
    private static func trim() {
        let pending = Set((waiting + running).map(\.path))
        let unused = cache.filter { !pending.contains($0.key) }.sorted { $0.value.used < $1.value.used }
        for (path, _) in unused.prefix(cache.count - maxEntries * 3 / 4) { cache[path] = nil }
    }

    nonisolated private static func measure(_ url: URL, opened: Set<String>, isCancelled: () -> Bool) -> FolderSize.Total? {
        let v = try? url.resourceValues(forKeys: [.isVolumeKey, .volumeIsLocalKey])
        guard v?.isVolume != true, v?.volumeIsLocal != false else { return nil }
        // Yalnızca gerekince sorulur: her sorgu korunan bir klasörü okumayı dener.
        lazy var hasFullAccess = FullDiskAccess.isGranted
        let isAllowed = switch FolderSize.access(to: url) {
        case .free: true
        case .onceOpened: FolderSize.askingFolder(of: url).map(opened.contains) == true || hasFullAccess
        case .fullDiskAccess: hasFullAccess
        }
        guard isAllowed else { return FolderSize.Total(isRefused: true) }
        guard var total = FolderSize.measure(url, opensPhotos: { hasFullAccess }, isCancelled: isCancelled) else { return nil }
        // Tam Disk Erişimi'nin de açmadığı yerler (sistemin kendi klasörleri) için yapılacak bir şey yok: toplam gösterilir.
        if total.isRefused, hasFullAccess { total.isRefused = false }
        return total
    }
}
