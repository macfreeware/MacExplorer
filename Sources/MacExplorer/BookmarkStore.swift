import AppKit
import MacExplorerCore

/// Kenar çubuğundaki yer imleri, kullanıcı ayarlarında JSON olarak; değişince tüm pencerelerin kenar çubuğu yenilenir.
@MainActor
enum BookmarkStore {
    static let didChange = Notification.Name("BookmarkStoreDidChange")

    static var list: BookmarkList {
        guard let data = Preferences.testableStore.data(forKey: Preferences.Key.bookmarks),
              let list = try? JSONDecoder().decode(BookmarkList.self, from: data) else { return BookmarkList() }
        return list
    }

    static func add(_ folders: [(url: URL, name: String)]) {
        var list = list
        for folder in folders { list.add(folder.url, name: folder.name) }
        save(list)
    }

    static func remove(_ bookmarks: [FolderBookmark]) {
        var list = list
        bookmarks.forEach { list.remove($0) }
        save(list)
    }

    /// Sekme ve klasör menülerindeki komut: klasörlerin hepsi yer imindeyse kaldırır, değilse eksik olanları ekler.
    static func menuItem(for folders: [(url: URL, name: String)]) -> NSMenuItem {
        let list = list
        let existing = folders.compactMap { list.bookmark(for: $0.url) }
        if !folders.isEmpty, existing.count == folders.count {
            return ClosureMenuItem(title: String(localized: "Yer imlerinden kaldır", bundle: .live), symbol: "bookmark.slash") { remove(existing) }
        }
        // Hızlı erişim'deki klasör kenar çubuğunda ikinci kez görünmesin; arşivin içinin kalıcı adresi yoktur.
        let addable = folders.filter { !SidebarViewController.isInQuickAccess($0.url) && !Archives.isArchive($0.url) }
        let item = ClosureMenuItem(title: String(localized: "Yer imlerine ekle", bundle: .live), symbol: "bookmark") { add(addable) }
        item.isEnabled = !addable.isEmpty
        if addable.isEmpty, folders.contains(where: { SidebarViewController.isInQuickAccess($0.url) }) {
            item.toolTip = String(localized: "Bu klasör zaten Hızlı erişim’de.", bundle: .live)
        }
        return item
    }

    private static func save(_ list: BookmarkList) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        Preferences.testableStore.set(data, forKey: Preferences.Key.bookmarks)
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}
