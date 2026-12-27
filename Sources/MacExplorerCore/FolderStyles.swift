import Foundation

/// Bir klasörün MacExplorer'daki görünümü: renk ve bir simge ya da emoji. Adlar olduğu gibi saklanır; bu sürümün
/// tanımadığı bir ad (ileride eklenen renk) kaybolmaz, yalnızca gösterilmez.
public struct FolderStyle: Codable, Hashable, Sendable {
    public var color: String?
    public var symbol: String?
    public var emoji: String?

    public init(color: String? = nil, symbol: String? = nil, emoji: String? = nil) {
        self.color = color
        self.symbol = symbol
        self.emoji = emoji
    }

    public var isEmpty: Bool { color == nil && symbol == nil && emoji == nil }

    /// Yazılan metindeki son emoji; yoksa nil. Rakamlar ve ™ gibi yazı karakterleri emoji sayılmaz.
    public static func emoji(in text: String) -> String? {
        text.last { character in
            guard let first = character.unicodeScalars.first?.properties else { return false }
            return first.isEmojiPresentation || (first.isEmoji && character.unicodeScalars.count > 1)
        }.map(String.init)
    }
}

public struct StyledFolder: TrackedFolder, Codable {
    public var address: String
    public var key: String
    public var fileBookmark: Data?
    public var style: FolderStyle
}

/// Görünüm verilmiş klasörler. Tek bir JSON dosyasında saklanır, klasörlere hiçbir şey yazılmaz.
public struct FolderStyleBook: Equatable, Sendable {
    public private(set) var folders: [String: StyledFolder] = [:] {
        didSet { names = Set(folders.keys.map(Self.name)) }
    }
    /// Klasörlerin küçük harfli adları: listedeki öğelerin çoğu diske bakılmadan elenir.
    private var names: Set<String> = []

    public init() {}

    public var isEmpty: Bool { folders.isEmpty }

    private static func name(_ path: String) -> String { (path as NSString).lastPathComponent.lowercased() }

    public func style(for url: URL) -> FolderStyle? {
        guard !folders.isEmpty else { return nil }
        let path = url.locationKey
        if let folder = folders[path] { return folder.style }
        // Bağ üzerinden ya da başka büyük / küçük harfle gelinen yol: gerçek yola bakılır.
        guard !url.isRemote, names.contains(Self.name(path)) else { return nil }
        return folders[FolderTracking.key(for: url)]?.style
    }

    /// Boş görünüm kaydı siler.
    public mutating func set(_ style: FolderStyle, for url: URL) {
        let key = FolderTracking.key(for: url)
        folders[key] = style.isEmpty ? nil : StyledFolder(address: FolderTracking.address(for: url), key: key,
                                                          fileBookmark: folders[key]?.fileBookmark ?? FolderTracking.fileBookmark(for: url), style: style)
    }

    public mutating func removeAll() { folders = [:] }

    /// Permanently deleted items: their records go, with those of the folders inside them.
    public mutating func remove(_ urls: [URL]) {
        guard !folders.isEmpty else { return }
        let keys = urls.map(FolderTracking.formerKey(for:))
        folders = folders.filter { key, _ in !keys.contains { key == $0 || key.hasPrefix(FolderTracking.join($0, "")) } }
    }

    /// Taşınan ya da adı değişen öğeler, yapıldıkları sırayla. Kayıt değiştiyse true.
    @discardableResult
    public mutating func move(_ moves: [(from: URL, to: URL)]) -> Bool {
        guard !folders.isEmpty else { return false }
        var changed = false
        var parts = FolderTracking.parts(of: folders.keys)
        for (from, to) in moves where parts.contains(FolderTracking.name(of: from)) {
            let oldKey = FolderTracking.formerKey(for: from)
            let moved = folders.values.compactMap { folder in folder.moved(from: oldKey, to: to).map { (folder.key, $0) } }
            guard !moved.isEmpty else { continue }
            var next = folders
            moved.forEach { next[$0.0] = nil }
            moved.forEach { next[$0.1.key] = $0.1 }
            folders = next
            parts = FolderTracking.parts(of: folders.keys)   // sonraki adım yeni adla sürebilir
            changed = true
        }
        return changed
    }

    /// Arka planda yapılan denetimin sonucu; bu arada değişen kayda dokunulmaz.
    public mutating func apply(_ checks: [(StyledFolder, FolderCheck<StyledFolder>)]) {
        var next = folders
        for (old, _) in checks where folders[old.key] == old { next[old.key] = nil }
        for (old, check) in checks where folders[old.key] == old {
            // A folder found at a new path takes it over from a record left there by a folder that is gone.
            if case .updated(let new) = check, next[new.key] == nil || new.key != old.key { next[new.key] = new }
        }
        folders = next
    }
}

extension FolderStyleBook: Codable {
    private enum CodingKeys: String, CodingKey { case version, folders }

    public init(from decoder: Decoder) throws {
        let list = try decoder.container(keyedBy: CodingKeys.self).decode([StyledFolder].self, forKey: .folders)
        folders = Dictionary(list.map { ($0.key, $0) }, uniquingKeysWith: { $1 })
        names = Set(folders.keys.map(Self.name))   // init içinde didSet çalışmaz
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(1, forKey: .version)
        try c.encode(folders.values.sorted { $0.key < $1.key }, forKey: .folders)
    }
}
