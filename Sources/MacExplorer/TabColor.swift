import AppKit

/// Sekmeye sağ tık ▸ Sekme rengi. Renk sekmeye bağlıdır: sekmede başka klasöre geçince de kalır, oturumla saklanır.
/// Ham değerler oturum kaydına yazılır; değiştirilirse eski kayıtlardaki renkler kaybolur.
enum TabColor: String, CaseIterable {
    case red, orange, yellow, green, blue, purple, gray

    var title: String {
        switch self {
        case .red: return String(localized: "Kırmızı", bundle: .live)
        case .orange: return String(localized: "Turuncu", bundle: .live)
        case .yellow: return String(localized: "Sarı", bundle: .live)
        case .green: return String(localized: "Yeşil", bundle: .live)
        case .blue: return String(localized: "Mavi", bundle: .live)
        case .purple: return String(localized: "Mor", bundle: .live)
        case .gray: return String(localized: "Gri", bundle: .live)
        }
    }

    var color: NSColor {
        switch self {
        case .red: return .systemRed
        case .orange: return .systemOrange
        case .yellow: return .systemYellow
        case .green: return .systemGreen
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        case .gray: return .systemGray
        }
    }

    /// Sekmenin zemini: temanın kendi zeminine karıştırılmış renk. Seçili sekmede belirgin, ötekilerde hafiftir;
    /// oranlar, sekme yazısı her temada okunur kalacak kadar düşüktür.
    func fill(selected: Bool, hovering: Bool, appearance: NSAppearance) -> NSColor {
        let theme = Theme.current
        let base = (selected ? theme.chromeColor : theme.stripColor).resolved(for: appearance)
        // Koyu görünümde yazı beyazdır: sarı ve yeşil zemini çabuk açtığından oranlar daha düşüktür (karşıtlık ≥ 4,5:1).
        let fraction = appearance.isDark ? (selected ? 0.27 : hovering ? 0.25 : 0.20) : (selected ? 0.46 : hovering ? 0.38 : 0.30)
        return base.blended(withFraction: fraction, of: color.resolved(for: appearance)) ?? base
    }

    /// Menüdeki renkli daire.
    var swatch: NSImage {
        let color = color
        return NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
    }
}
