import AppKit
import MacExplorerCore

/// Klasörlere verilen renk ve simgeler: `~/Library/Application Support/MacExplorer/klasor-gorunumleri.json`.
/// Klasörlere hiçbir şey yazılmaz; git, kopyalama ve arşivler etkilenmez.
@MainActor
enum FolderStyles {
    static let didChange = Notification.Name("FolderStylesDidChange")

    /// Deneme çalıştırmaları kullanıcının dosyasına dokunmaz.
    private static let file: URL = {
        let name = "klasor-gorunumleri.json"
        if let dir = ProcessInfo.processInfo.environment["MACEXPLORER_SNAPSHOT"] { return URL(fileURLWithPath: dir).appendingPathComponent(name) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MacExplorer/\(name)")
    }()

    private(set) static var book: FolderStyleBook = {
        guard let data = try? Data(contentsOf: file) else { return FolderStyleBook() }
        if let book = try? JSONDecoder().decode(FolderStyleBook.self, from: data) { return book }
        // Okunamayan dosyanın üstüne yazılmaz: yanına ayrılır.
        let backup = file.appendingPathExtension("bozuk")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.moveItem(at: file, to: backup)
        return FolderStyleBook()
    }()

    static func style(for url: URL) -> FolderStyle? { book.style(for: url) }

    /// Değişikliği uygular; kayıt değiştiyse dosyaya yazar ve pencereleri yeniler.
    static func update(_ change: (inout FolderStyleBook) -> Void) {
        var next = book
        change(&next)
        guard next != book else { return }
        book = next
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            try encoder.encode(next).write(to: file, options: .atomic)
        } catch {
            NSLog("Klasör görünümleri kaydedilemedi: %@", error.localizedDescription)
        }
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    private static func change(_ urls: [URL], _ edit: (inout FolderStyle) -> Void) {
        update { book in
            for url in urls {
                var style = book.style(for: url) ?? FolderStyle()
                edit(&style)
                book.set(style, for: url)
            }
        }
    }

    // MARK: Menü

    /// Klasöre sağ tık ▸ Klasör görünümü: renk, simge ya da emoji. Birden çok klasöre birlikte uygulanır.
    static func menuItem(for urls: [URL]) -> NSMenuItem {
        let styles = urls.map { style(for: $0) ?? FolderStyle() }
        func common(_ value: String?, _ path: KeyPath<FolderStyle, String?>) -> NSControl.StateValue {
            styles.allSatisfy { $0[keyPath: path] == value } ? .on : .off
        }
        func submenu(_ title: String, _ symbol: String, in menu: NSMenu) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.setSymbol(symbol)
            let sub = NSMenu()
            sub.autoenablesItems = false
            item.submenu = sub
            menu.addItem(item)
            return sub
        }
        let menu = NSMenu()
        menu.autoenablesItems = false

        func addColor(_ title: String, _ color: TabColor?) {
            let item = ClosureMenuItem(title: title) { change(urls) { $0.color = color?.rawValue } }
            item.image = color.map { FolderIcons.image(FolderStyle(color: $0.rawValue), size: 16) }
            item.state = common(color?.rawValue, \.color)
            menu.addItem(item)
        }
        addColor(String(localized: "Renk yok", bundle: .live), nil)
        for color in TabColor.allCases { addColor(color.title, color) }
        menu.addItem(.separator())

        let symbols = submenu(String(localized: "Simge", bundle: .live), "star", in: menu)
        let noSymbol = ClosureMenuItem(title: String(localized: "Simge yok", bundle: .live)) { change(urls) { $0.symbol = nil } }
        noSymbol.state = common(nil, \.symbol)
        symbols.addItem(noSymbol)
        symbols.addItem(.separator())
        for symbol in FolderIcons.symbols {
            let item = ClosureMenuItem(title: symbol.title, symbol: symbol.name) { change(urls) { $0.symbol = symbol.name; $0.emoji = nil } }
            item.state = common(symbol.name, \.symbol)
            symbols.addItem(item)
        }

        let emojis = submenu(String(localized: "Emoji", bundle: .live), "face.smiling", in: menu)
        let noEmoji = ClosureMenuItem(title: String(localized: "Emoji yok", bundle: .live)) { change(urls) { $0.emoji = nil } }
        noEmoji.state = common(nil, \.emoji)
        emojis.addItem(noEmoji)
        emojis.addItem(.separator())
        // Hazır listede olmayan, daha önce seçilmiş emoji de listede görünür.
        let chosen = Set(styles.compactMap(\.emoji)).subtracting(FolderIcons.emojis).sorted()
        for emoji in FolderIcons.emojis + chosen {
            let item = ClosureMenuItem(title: emoji) { change(urls) { $0.emoji = emoji; $0.symbol = nil } }
            item.state = common(emoji, \.emoji)
            emojis.addItem(item)
        }
        emojis.addItem(.separator())
        emojis.addItem(ClosureMenuItem(title: String(localized: "Başka emoji…", bundle: .live), symbol: "ellipsis.circle") { askEmoji(for: urls) })

        menu.addItem(.separator())
        let reset = ClosureMenuItem(title: String(localized: "Varsayılana dön", bundle: .live), symbol: "arrow.uturn.backward") {
            update { book in urls.forEach { book.set(FolderStyle(), for: $0) } }
        }
        reset.isEnabled = styles.contains { !$0.isEmpty }
        menu.addItem(reset)

        let parent = NSMenuItem(title: String(localized: "Klasör görünümü", bundle: .live), action: nil, keyEquivalent: "")
        parent.setSymbol("paintpalette")
        parent.submenu = menu
        return parent
    }

    private static func askEmoji(for urls: [URL]) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Klasör için emoji", bundle: .live)
        alert.informativeText = String(localized: "Bir emoji yazın ya da macOS’un emoji penceresinden seçin.", bundle: .live)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 90, height: 34))
        field.font = .systemFont(ofSize: 22)
        field.alignment = .center
        let picker = NSButton(title: String(localized: "Emoji Penceresi", bundle: .live), target: NSApp, action: #selector(NSApplication.orderFrontCharacterPalette(_:)))
        picker.refusesFirstResponder = true   // seçilen emoji yazma alanına gelsin
        let stack = NSStackView(views: [field, picker])
        stack.spacing = 10
        field.widthAnchor.constraint(equalToConstant: 90).isActive = true
        stack.frame = NSRect(origin: .zero, size: stack.fittingSize)
        alert.accessoryView = stack
        alert.addButton(withTitle: String(localized: "Tamam", bundle: .live))
        alert.addButton(withTitle: String(localized: "İptal", bundle: .live))
        alert.window.initialFirstResponder = field
        let window = NSApp.keyWindow
        Task {
            guard await RemoteSessions.present(alert, window: window) == .alertFirstButtonReturn else { return }
            guard let emoji = FolderStyle.emoji(in: field.stringValue) else { return NSSound.beep() }
            change(urls) { $0.emoji = emoji; $0.symbol = nil }
        }
    }
}

/// Yer imlerini ve klasör görünümlerini taşınan klasörlerle birlikte yürütür.
@MainActor
enum FolderTracker {
    /// MacExplorer'da taşınan ya da adı değişen öğeler, yapıldıkları sırayla.
    static func moved(_ moves: [(from: URL, to: URL)]) {
        guard !moves.isEmpty else { return }
        FolderStyles.update { $0.move(moves) }
        BookmarkStore.update { $0.move(moves) }
    }

    /// Geri alma adımlarından: "A'yı B'ye geri taşı", B'nin A'ya gittiğini söyler; adımlar yapılışın tersi sıradadır.
    static func moved(undoing ops: [FileUndoOp]) {
        moved(ops.reversed().compactMap { op in
            if case let .move(from, to) = op { return (from: to, to: from) }
            return nil
        })
    }

    /// Permanently deleted items (Shift+Delete, servers, phones): their styles go with them, so a new folder made at the
    /// same path starts plain. Bookmarks stay, as they do for a folder emptied from the Trash.
    static func removed(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        FolderStyles.update { $0.remove(urls) }
    }

    private static var checking = false

    /// Finder'da ya da başka uygulamada taşınanları bulur: açılışta ve MacExplorer'a dönünce, arka planda.
    static func check() {
        let styled = Array(FolderStyles.book.folders.values), bookmarks = BookmarkStore.list.items
        guard !checking, !(styled.isEmpty && bookmarks.isEmpty) else { return }
        checking = true
        Task.detached(priority: .utility) {
            let styleChecks = styled.compactMap { folder in folder.check().map { (folder, $0) } }
            let bookmarkChecks = bookmarks.compactMap { bookmark in bookmark.check().map { (bookmark, $0) } }
            await MainActor.run {
                checking = false
                if !styleChecks.isEmpty { FolderStyles.update { $0.apply(styleChecks) } }
                if !bookmarkChecks.isEmpty { BookmarkStore.update { $0.apply(bookmarkChecks) } }
            }
        }
    }
}
