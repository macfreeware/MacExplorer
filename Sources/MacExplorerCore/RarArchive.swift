import Foundation

/// RAR arşivlerini RARLAB'ın `unrar` aracıyla okumanın arayüzden bağımsız kısmı: aracı bulma, listeyi ayrıştırma, parçalar.
/// `unrar` MacExplorer'la dağıtılmaz; MacRAR'ın paketindeki kullanılır. Parolalı ve çok parçalı arşivleri macOS'un
/// `bsdtar`'ı okuyamadığı için gerekir.
public enum RarArchive {
    // MARK: Araç

    /// MacRAR'ın paketindeki `unrar`; yoksa MacRAR'ın indirdiği ya da elle kurulmuş olan.
    public static func tool(macRAR: URL?, home: URL = MacRARBridge.realHome(),
                            exists: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> URL? {
        #if arch(arm64)
        let arch = "arm"
        #else
        let arch = "x64"
        #endif
        var paths: [String] = []
        if let macRAR { paths.append(macRAR.appendingPathComponent("Contents/Resources/unrar/\(arch)/unrar").path) }
        paths.append(MacRARBridge.supportDirectory(home: home).appendingPathComponent("tools/rar/unrar").path)
        paths += ["/opt/homebrew/bin/unrar", "/usr/local/bin/unrar", "/opt/local/bin/unrar"]
        return paths.first(where: exists).map { URL(fileURLWithPath: $0) }
    }

    /// Uzantıya değil ilk baytlara bakar ("Rar!").
    public static func isRAR(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 6)) == Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07])
    }

    // MARK: Parçalar

    /// Çok parçalı arşivin ilk parçası (diskte varsa), değilse dosyanın kendisi. İki adlandırma: `ad.part1.rar`,
    /// `ad.part2.rar` … (başında sıfır olabilir) ve eski `ad.rar`, `ad.r00`, `ad.r01` …
    public static func firstVolume(of file: URL,
                                   exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        let name = file.lastPathComponent, folder = file.deletingLastPathComponent()
        var first: String?
        if let part = partNumber(name) {
            first = name.replacingCharacters(in: part, with: String(repeating: "0", count: max(0, name[part].count - 1)) + "1")
        } else if isOldVolume(name) {
            let base = file.deletingPathExtension().lastPathComponent
            first = base + (file.pathExtension.hasPrefix("R") ? ".RAR" : ".rar")
        }
        guard let first, first != name else { return file }
        let url = folder.appendingPathComponent(first)
        return exists(url) ? url : file
    }

    /// Adına ve yanındaki dosyaya göre çok parçalı mı.
    public static func isMultiVolume(_ file: URL,
                                     exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> Bool {
        if partNumber(file.lastPathComponent) != nil || isOldVolume(file.lastPathComponent) { return true }
        return file.pathExtension.lowercased() == "rar" && exists(file.deletingPathExtension().appendingPathExtension("r00"))
    }

    /// `ad.part03.rar` içindeki "03".
    private static func partNumber(_ name: String) -> Range<String.Index>? {
        guard let match = name.range(of: #"\.part[0-9]+\.rar$"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return name.range(of: "[0-9]+", options: .regularExpression, range: match)
    }

    /// `ad.r00`, `ad.r01` …
    public static func isOldVolume(_ name: String) -> Bool {
        name.range(of: #"^.+\.[rR][0-9]{2,3}$"#, options: .regularExpression) != nil
    }

    // MARK: Liste

    public struct Item: Equatable, Sendable {
        /// Arşivdeki adı, olduğu gibi (çıkarırken aynen verilir).
        public var name: String
        public var isDirectory: Bool
        public var isLink: Bool
        public var size: Int64
        public var modified: Date?
        public var isEncrypted: Bool
    }

    public struct Listing: Equatable, Sendable {
        public var items: [Item] = []
        /// Dosya RAR olarak açılabildi.
        public var isRecognized = false
        /// Adlar da şifreli ve parola yok ya da yanlış.
        public var needsPassword = false
        /// Çok parçalı arşivin bulunamayan parçasının adı.
        public var missingVolume: String?
    }

    /// `unrar lt -v` çıktısı: her öğe için "Ad: değer" satırlarından oluşan bir blok.
    public static func parse(_ text: String) -> Listing {
        var listing = Listing()
        var block: [String: String] = [:]

        func flush() {
            defer { block.removeAll(keepingCapacity: true) }
            guard let name = block["Name"], !name.isEmpty else { return }
            let type = (block["Type"] ?? "File").lowercased(), ratio = block["Ratio"]
            // Parçalara bölünen dosya her parçada yeniden yazılır: "-->" ilk, "<->" ortadaki, "<--" son. Bir kez alınır;
            // ilk parça yoksa (arşiv ortasından açıldıysa) dosya zaten çıkarılamaz.
            guard !type.hasPrefix("service"), ratio != "<->", ratio != "<--" else { return }
            let isDirectory = type.hasPrefix("directory")
            listing.items.append(Item(name: name, isDirectory: isDirectory, isLink: type.contains("link"),
                                      size: isDirectory ? 0 : Int64(block["Size"] ?? "") ?? 0,
                                      modified: block["mtime"].flatMap { dates.date(from: String($0.prefix(19))) },
                                      isEncrypted: (block["Flags"] ?? "").contains("encrypted")))
        }

        for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("Incorrect password") { listing.needsPassword = true; continue }
            if line.hasPrefix("Cannot find volume ") {
                let path = line.dropFirst("Cannot find volume ".count).trimmingCharacters(in: .whitespaces)
                listing.missingVolume = (path as NSString).lastPathComponent
                continue
            }
            guard let colon = line.range(of: ": ") else { continue }
            let key = line[..<colon.lowerBound].trimmingCharacters(in: .whitespaces), value = String(line[colon.upperBound...])
            switch key {
            case "Archive": listing.isRecognized = true
            case "Name":
                flush()
                block[key] = value   // sondaki boşluk adın parçası olabilir
            case "Type", "Size", "Ratio", "mtime", "Flags":
                if block["Name"] != nil { block[key] = value.trimmingCharacters(in: .whitespaces) }
            default: break
            }
        }
        flush()
        return listing
    }

    private static let dates: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    /// Adın `unrar` liste dosyasındaki biçimi. Satır sonundaki boşluklar orada atılır; joker olarak yazılır.
    public static func listLine(_ name: String) -> String {
        let spaces = name.reversed().prefix { $0 == " " }.count
        return name.dropLast(spaces) + String(repeating: "?", count: spaces)
    }
}

/// İnternetten inen dosyaların "indirildi" işareti (`com.apple.quarantine`). Arşiv araçları bunu çıkardıkları dosyalara
/// taşımaz; taşınmazsa arşivden çıkan bir uygulama macOS'un denetimine (Gatekeeper) takılmadan açılabilir.
public enum Quarantine {
    private static let attribute = "com.apple.quarantine"

    public static func value(of file: URL) -> Data? {
        let size = getxattr(file.path, attribute, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(file.path, attribute, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        return read == size ? data : nil
    }

    /// Arşiv işaretliyse öğeleri de işaretler; klasörler içindekilerle birlikte.
    public static func propagate(from archive: URL, to items: [URL]) {
        guard let value = value(of: archive) else { return }
        for item in items {
            mark(item, value)
            guard let inside = FileManager.default.enumerator(at: item, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in inside { mark(url, value) }
        }
    }

    private static func mark(_ url: URL, _ value: Data) {
        _ = value.withUnsafeBytes { setxattr(url.path, attribute, $0.baseAddress, value.count, 0, XATTR_NOFOLLOW) }
    }
}
