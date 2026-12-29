import AppKit
import MacExplorerCore
import UniformTypeIdentifiers

enum ToolbarDisplay: String, CaseIterable {
    case icon, iconAndLabel, label

    var mode: NSToolbar.DisplayMode {
        switch self {
        case .icon: return .iconOnly
        case .iconAndLabel: return .iconAndLabel
        case .label: return .labelOnly
        }
    }

    init(_ mode: NSToolbar.DisplayMode) {
        switch mode {
        case .iconAndLabel: self = .iconAndLabel
        case .labelOnly: self = .label
        default: self = .icon
        }
    }
}

/// Klavye düzeni (Ayarlar ▸ Klavye).
enum KeyboardMode: String, CaseIterable {
    /// Enter açar, Backspace üst klasöre çıkar, F2 yeniden adlandırır, Delete siler; Ctrl kısayolları ⌘ gibi çalışır.
    case windows
    /// Finder davranışı: ⌘↓ açar, ⌘↑ üst klasör, Enter yeniden adlandırır, ⌘⌫ siler.
    case mac
}

/// Açılıp kapatılabilen arayüz öğeleri (Ayarlar ▸ Arayüz); hepsi varsayılan olarak açık.
enum UIElement: String, CaseIterable {
    case statusBar, viewButtons, functionBar, toolbarEdit, toolbarViewMode, toolbarTerminal, toolbarHidden, toolbarDualPane, toolbarPreview, toolbarNewWindow

    var key: String { "show." + rawValue }
    var isShown: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
}

/// Boyut sütununun biçimi (Ayarlar ▸ Genel).
enum SizeDisplay: String, CaseIterable {
    /// KB, MB, GB … (Finder gibi; varsayılan).
    case automatic
    /// Her zaman KB (Windows Gezgini gibi).
    case kilobytes

    func string(_ bytes: Int64) -> String {
        switch self {
        case .automatic: return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        case .kilobytes: return SizeFormat.kilobytes(bytes)
        }
    }
}

/// Android telefona hangi yolla bağlanılır (Ayarlar ▸ Genel).
enum AndroidConnection: String, CaseIterable {
    /// ADB hazırsa ADB (hızlı, tarihler korunur), değilse MTP ("Dosya aktarımı"). Önerilen.
    case automatic
    case mtp
    case adb
}

enum Preferences {
    enum Key {
        static let keyboardMode = "keyboardMode"
        static let showHidden = "showHidden"
        static let appearance = "appearance"
        static let theme = "theme"
        static let viewMode = "viewMode"
        static let toolbarDisplay = "toolbarDisplay"
        static let editorApp = "editorApp"
        static let f3OpensMacNote = "f3OpensMacNote"
        static let restoreSession = "restoreSession"
        static let bookmarks = "bookmarks"
        static let collapsedSections = "sidebarCollapsedSections"
        static let dimInactivePane = "dimInactivePane"
        static let previewPane = "previewPane"
        static let searchSubfolders = "searchSubfolders"
        static let previewPaneWidth = "previewPaneWidth"
        static let sizeDisplay = "sizeDisplay"
        static let folderSizes = "folderSizes"
        static let openedFolders = "openedFolders"
        static let opensArchives = "opensArchives"
        static let androidConnection = "androidConnection"
        static let columnWidths = "columnWidths"
        static let selectIncludesFolders = "selectIncludesFolders"
        static let confirmTrash = "confirmTrash"
        static let updateAutoCheck = "updateAutoCheck"
        static let updateLastCheck = "updateLastCheck"
        static let updateSkippedVersion = "updateSkippedVersion"
        static let updateSnoozedVersion = "updateSnoozedVersion"
        static let updateSnoozedAt = "updateSnoozedAt"
    }

    /// Güncellemeler açılışta ve açık kaldıkça birkaç saatte bir kendiliğinden denetlenir (Ayarlar ▸ Genel; varsayılan açık).
    static var updateAutoCheck: Bool { UserDefaults.standard.object(forKey: Key.updateAutoCheck) as? Bool ?? true }

    static var updateLastCheck: Double {
        get { UserDefaults.standard.double(forKey: Key.updateLastCheck) }
        set { UserDefaults.standard.set(newValue, forKey: Key.updateLastCheck) }
    }

    /// "Bu sürümü atla" denen sürüm: otomatik denetleme onu bir daha sormaz.
    static var updateSkippedVersion: String? {
        get { UserDefaults.standard.string(forKey: Key.updateSkippedVersion) }
        set { UserDefaults.standard.set(newValue, forKey: Key.updateSkippedVersion) }
    }

    /// "Sonra" denen sürüm ve zamanı: otomatik denetleme onu bir gün boyunca yeniden sormaz.
    static var updateSnoozed: (version: String?, at: Date) {
        get {
            (UserDefaults.standard.string(forKey: Key.updateSnoozedVersion),
             Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: Key.updateSnoozedAt)))
        }
        set {
            UserDefaults.standard.set(newValue.version, forKey: Key.updateSnoozedVersion)
            UserDefaults.standard.set(newValue.at.timeIntervalSince1970, forKey: Key.updateSnoozedAt)
        }
    }

    /// Desene göre seçim (Num + / Num −) ve tersine çevirme (Num *) klasörleri de kapsar mı (Ayarlar ▸ Genel; varsayılan kapalı).
    static var selectIncludesFolders: Bool { UserDefaults.standard.bool(forKey: Key.selectIncludesFolders) }

    /// Ask before moving items to the Trash with Delete / F8 (Settings ▸ General; on by default).
    static var confirmTrash: Bool { UserDefaults.standard.object(forKey: Key.confirmTrash) as? Bool ?? true }

    /// Ayrıntılar görünümünde kullanıcının verdiği sütun genişlikleri (sütun kimliği → genişlik); tüm pencereler için.
    /// "Ad" sütunu kayıtlı değilse kalan alanı doldurur (en çok `Preferences.defaultNameWidth`).
    static var columnWidths: [String: Double] {
        get { testableStore.dictionary(forKey: Key.columnWidths) as? [String: Double] ?? [:] }
        set { testableStore.set(newValue, forKey: Key.columnWidths) }
    }

    /// Kenar çubuğunda kapatılan bölümler (`SidebarNode.sectionID`); sonraki açılışta da kapalı gelirler.
    static var collapsedSections: Set<String> {
        get { Set(testableStore.stringArray(forKey: Key.collapsedSections) ?? []) }
        set { testableStore.set(newValue.sorted(), forKey: Key.collapsedSections) }
    }

    /// Deneme çalıştırmaları (MACEXPLORER_SNAPSHOT) sütun genişliklerini, yer imlerini ve kenar çubuğunu kullanıcının ayarlarına değil, her açılışta
    /// boşalan ayrı bir alana yazar; MACEXPLORER_COLUMN_WIDTHS="left.name=900,right.size=80" ile başlangıç verilebilir.
    static let testableStore: UserDefaults = {
        guard ProcessInfo.processInfo.environment["MACEXPLORER_SNAPSHOT"] != nil,
              let store = UserDefaults(suiteName: "com.freeware2.macexplorer.debug") else { return .standard }
        for key in [Key.columnWidths, Key.bookmarks, Key.collapsedSections, Key.openedFolders] { store.removeObject(forKey: key) }
        var seed: [String: Double] = [:]
        for pair in (ProcessInfo.processInfo.environment["MACEXPLORER_COLUMN_WIDTHS"] ?? "").split(separator: ",") {
            let parts = pair.split(separator: "=")
            if parts.count == 2, let value = Double(parts[1]) { seed[String(parts[0])] = value }
        }
        if !seed.isEmpty { store.set(seed, forKey: Key.columnWidths) }
        return store
    }()

    /// Geniş pencerede "Ad" sütunu en çok bu kadar genişler; diğer sütunlar en sağa kaçmaz (Windows Gezgini gibi).
    static let defaultNameWidth: CGFloat = 480

    static var androidConnection: AndroidConnection {
        AndroidConnection(rawValue: UserDefaults.standard.string(forKey: Key.androidConnection) ?? "") ?? .automatic
    }

    /// Boyut sütununda klasörlerin de boyutu (bkz. FolderSizes); varsayılan kapalı.
    static var folderSizes: Bool { UserDefaults.standard.bool(forKey: Key.folderSizes) }

    /// RAR, 7Z, TAR … çift tıklayınca klasör gibi açılır (bkz. Archives.opensInPlace); varsayılan açık.
    static var opensArchives: Bool { UserDefaults.standard.object(forKey: Key.opensArchives) as? Bool ?? true }

    /// MacExplorer'da açılmış, yani macOS izni verilmiş Masaüstü, Belgeler ve İndirilenler (bkz. FolderSizes.opened).
    static var openedFolders: Set<String> {
        get { Set(testableStore.stringArray(forKey: Key.openedFolders) ?? []) }
        set { testableStore.set(newValue.sorted(), forKey: Key.openedFolders) }
    }

    static var sizeDisplay: SizeDisplay {
        SizeDisplay(rawValue: UserDefaults.standard.string(forKey: Key.sizeDisplay) ?? "") ?? .automatic
    }

    /// Önizleme bölmesi açık mı (tüm pencereler için, Windows Gezgini gibi) ve genişliği.
    static var previewPane: Bool {
        get { UserDefaults.standard.bool(forKey: Key.previewPane) }
        set { UserDefaults.standard.set(newValue, forKey: Key.previewPane) }
    }

    static var previewPaneWidth: CGFloat {
        get { CGFloat(UserDefaults.standard.object(forKey: Key.previewPaneWidth) as? Double ?? 300) }
        set { UserDefaults.standard.set(Double(newValue), forKey: Key.previewPaneWidth) }
    }

    static var keyboardMode: KeyboardMode {
        KeyboardMode(rawValue: UserDefaults.standard.string(forKey: Key.keyboardMode) ?? "") ?? .windows
    }

    /// Araç çubuğu gösterimi: Yalnızca simge / Simge ve metin / Yalnızca metin.
    static var toolbarDisplay: ToolbarDisplay {
        get { ToolbarDisplay(rawValue: UserDefaults.standard.string(forKey: Key.toolbarDisplay) ?? "") ?? .icon }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Key.toolbarDisplay) }
    }

    /// F4 Düzenle'nin uygulaması; seçilmediyse MacNote++, o da kurulu değilse sistemin metin düzenleyicisi.
    static var editorApp: URL? {
        get {
            if let path = UserDefaults.standard.string(forKey: Key.editorApp), FileManager.default.fileExists(atPath: path) {
                return URL(fileURLWithPath: path)
            }
            return MacNoteInstaller.app ?? NSWorkspace.shared.urlForApplication(toOpen: .plainText)
        }
        set { UserDefaults.standard.set(newValue?.path, forKey: Key.editorApp) }
    }

    /// F3 dosyaları MacNote++'ta salt okunur açar; kapalıysa Hızlı Bakış.
    static var f3OpensMacNote: Bool { UserDefaults.standard.bool(forKey: Key.f3OpensMacNote) }

    /// Çift panelde etkin olmayan panel soluk (Ayarlar ▸ Arayüz; varsayılan açık).
    static var dimInactivePane: Bool {
        UserDefaults.standard.object(forKey: Key.dimInactivePane) as? Bool ?? true
    }

    /// Arama kutusu alt klasörlerde de arar (Windows Gezgini gibi; varsayılan açık).
    static var searchSubfolders: Bool {
        get { UserDefaults.standard.object(forKey: Key.searchSubfolders) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Key.searchSubfolders) }
    }

    static var showHidden: Bool {
        get { UserDefaults.standard.bool(forKey: Key.showHidden) }
        set { UserDefaults.standard.set(newValue, forKey: Key.showHidden) }
    }
}

/// Uygulama kimliği `local.macexplorer.app`'ten `com.freeware2.macexplorer`'a geçti: ayarlar (pencereler, sunucular,
/// görünümler, dil …) eski kimliğin ayar dosyasından bir kez kopyalanır. Eski dosya silinmez.
enum SettingsMigration {
    static let oldDomain = "local.macexplorer.app"
    private static let doneKey = "migratedFromLocalDomain"

    static func run() {
        let defaults = UserDefaults.standard
        guard Bundle.main.bundleIdentifier != oldDomain, !defaults.bool(forKey: doneKey) else { return }
        if let old = defaults.persistentDomain(forName: oldDomain) {
            for (key, value) in old where defaults.object(forKey: key) == nil { defaults.set(value, forKey: key) }
        }
        defaults.set(true, forKey: doneKey)
    }
}
