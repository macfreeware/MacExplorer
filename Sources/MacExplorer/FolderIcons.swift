import AppKit
import UniformTypeIdentifiers
import MacExplorerCore

/// Renk ve simge verilmiş klasörlerin çizimi. Renkler sekme renkleriyle aynıdır (`TabColor`).
@MainActor
enum FolderIcons {
    /// Hazır simgeler: SF Symbol adı (kayda bu yazılır) ve menüdeki adı.
    static var symbols: [(name: String, title: String)] {
        [
            ("star.fill", String(localized: "Yıldız", bundle: .live)),
            ("heart.fill", String(localized: "Kalp", bundle: .live)),
            ("flag.fill", String(localized: "Bayrak", bundle: .live)),
            ("hammer.fill", String(localized: "Çekiç", bundle: .live)),
            ("gearshape.fill", String(localized: "Dişli", bundle: .live)),
            ("chevron.left.forwardslash.chevron.right", String(localized: "Kod", bundle: .live)),
            ("doc.text.fill", String(localized: "Belge", bundle: .live)),
            ("book.fill", String(localized: "Kitap", bundle: .live)),
            ("briefcase.fill", String(localized: "Çanta", bundle: .live)),
            ("house.fill", String(localized: "Ev", bundle: .live)),
            ("person.fill", String(localized: "Kişi", bundle: .live)),
            ("camera.fill", String(localized: "Fotoğraf makinesi", bundle: .live)),
            ("music.note", String(localized: "Nota", bundle: .live)),
            ("film.fill", String(localized: "Film şeridi", bundle: .live)),
            ("gamecontroller.fill", String(localized: "Oyun kolu", bundle: .live)),
            ("lock.fill", String(localized: "Kilit", bundle: .live)),
            ("cloud.fill", String(localized: "Bulut", bundle: .live)),
            ("archivebox.fill", String(localized: "Arşiv kutusu", bundle: .live)),
        ]
    }

    static let emojis = ["🚀", "⭐️", "🔥", "❤️", "✅", "⚠️", "📌", "💡", "🎯", "💰", "🎨", "🧪"]

    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    /// Klasöre görünüm verildiyse simgesi; verilmediyse nil (çağıran her zamanki simgeyi kullanır).
    static func icon(for url: URL, size: CGFloat) -> NSImage? {
        guard let style = FolderStyles.style(for: url) else { return nil }
        // Yalnızca renk verildiyse klasörün kendi simgesi boyanır: İndirilenler'in oku, özel simgeli klasörün resmi kalır.
        let keepsOwnIcon = style.symbol == nil && style.emoji == nil && !url.isRemote
        return image(style, size: size, path: keepsOwnIcon ? url.path : nil)
    }

    static func image(_ style: FolderStyle, size: CGFloat, path: String? = nil) -> NSImage {
        let scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        let appearance = NSApp.effectiveAppearance
        let key = [style.color, style.symbol, style.emoji, path, "\(size)@\(scale)", appearance.isDark ? "koyu" : "açık"]
            .map { $0 ?? "" }.joined(separator: "|") as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let pixels = Int(size * scale)
        let image = NSImage(size: NSSize(width: size, height: size))
        appearance.performAsCurrentDrawingAppearance {
            if let cg = draw(style, pixels: pixels, path: path) {
                let rep = NSBitmapImageRep(cgImage: cg)
                rep.size = image.size
                image.addRepresentation(rep)
            }
        }
        cache.setObject(image, forKey: key, cost: pixels * pixels * 4)
        return image
    }

    static func clear() { cache.removeAllObjects() }

    private static func draw(_ style: FolderStyle, pixels: Int, path: String?) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: pixels * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let side = CGFloat(pixels), rect = NSRect(x: 0, y: 0, width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        (path.map { NSWorkspace.shared.icon(forFile: $0) } ?? NSWorkspace.shared.icon(for: .folder)).draw(in: rect)

        let color = style.color.flatMap(TabColor.init(rawValue:))?.color.usingColorSpace(.sRGB)
        if let color, let data = context.data {
            tint(data.bindMemory(to: UInt8.self, capacity: pixels * pixels * 4), count: pixels * pixels, with: color)
        }
        // Klasörün ön yüzünün ortası; küçük boyutta simge seçilebilsin diye daha büyük çizilir.
        let center = NSPoint(x: side / 2, y: side * 0.434)
        let extent = side * (pixels <= 48 ? 0.5 : 0.4)
        if let emoji = style.emoji {
            let text = NSAttributedString(string: emoji, attributes: [.font: NSFont.systemFont(ofSize: extent * 0.85)])
            let size = text.size()
            text.draw(at: NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2))
        } else if let name = style.symbol {
            // Beyaz simge sarı klasörde seçilmez: açık renklerde koyu simge.
            let ink = color.map { luminance($0) > 0.55 } == true ? NSColor(white: 0.15, alpha: 0.85) : NSColor(white: 1, alpha: 0.95)
            let configuration = NSImage.SymbolConfiguration(pointSize: extent, weight: .semibold).applying(.init(paletteColors: [ink]))
            if let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) {
                let k = min(extent / symbol.size.width, extent / symbol.size.height)
                let size = NSSize(width: symbol.size.width * k, height: symbol.size.height * k)
                symbol.draw(in: NSRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height))
            }
        }
        return context.makeImage()
    }

    /// Göreli parlaklık (WCAG).
    private static func luminance(_ color: NSColor) -> CGFloat {
        func linear(_ c: CGFloat) -> CGFloat { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
    }

    /// Simgeyi verilen renge boyar: her noktanın, simgenin ortalamasına göre açıklığı korunur (kulak, kenar ve
    /// parlaklık görünür kalır). Gölge siyah olduğundan boyanmaz.
    private static func tint(_ pixels: UnsafeMutablePointer<UInt8>, count: Int, with color: NSColor) {
        func light(_ p: UnsafeMutablePointer<UInt8>) -> Double { 0.2126 * Double(p[0]) + 0.7152 * Double(p[1]) + 0.0722 * Double(p[2]) }
        var sum = 0.0, solid = 0.0
        for i in 0..<count where pixels[i * 4 + 3] > 250 {
            sum += light(pixels + i * 4)
            solid += 1
        }
        guard solid > 0, sum > 0 else { return }
        let mean = sum / solid
        let target = [Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent)]
        for i in 0..<count where pixels[i * 4 + 3] > 0 {
            let p = pixels + i * 4, alpha = Double(p[3])   // renkler alfa ile çarpılmış
            let ratio = light(p) * 255 / alpha / mean
            for c in 0..<3 {
                let value = ratio <= 1 ? target[c] * ratio : target[c] + (1 - target[c]) * min(1, ratio - 1)
                p[c] = UInt8(max(0, min(alpha, (value * alpha).rounded())))
            }
        }
    }
}
