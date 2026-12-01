import AppKit
import SwiftUI
import TandemKit

public enum Brand {
    public static let indigo = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(srgbRed: 0.49, green: 0.53, blue: 1.0, alpha: 1) : NSColor(srgbRed: 0.27, green: 0.32, blue: 1.0, alpha: 1)
    })
    public static let mint = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(srgbRed: 0.18, green: 0.83, blue: 0.65, alpha: 1) : NSColor(srgbRed: 0.07, green: 0.68, blue: 0.50, alpha: 1)
    })
    public static let amber = Color(red: 0.96, green: 0.62, blue: 0.0)
    /// Outgoing bubbles: one deep indigo in both themes so white text stays readable (> 4.5:1).
    public static let bubbleOut = Color(red: 0.27, green: 0.31, blue: 0.93)
    public static let rose = Color(red: 0.90, green: 0.28, blue: 0.30)
    public static let bubbleIn = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.22, alpha: 1) : NSColor(srgbRed: 0.925, green: 0.93, blue: 0.95, alpha: 1)
    })
    public static let card = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.055) : NSColor(white: 1, alpha: 1)
    })
    public static let canvas = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(srgbRed: 0.105, green: 0.11, blue: 0.125, alpha: 1) : NSColor(srgbRed: 0.965, green: 0.968, blue: 0.978, alpha: 1)
    })
    public static let hairline = Color.primary.opacity(0.08)
}

/// Deterministic, friendly avatar colours.
enum Palette {
    static let pairs: [(Color, Color)] = [
        (Color(red: 0.36, green: 0.42, blue: 1.0), Color(red: 0.55, green: 0.36, blue: 0.98)),
        (Color(red: 0.07, green: 0.68, blue: 0.55), Color(red: 0.16, green: 0.78, blue: 0.82)),
        (Color(red: 0.98, green: 0.47, blue: 0.33), Color(red: 0.98, green: 0.66, blue: 0.24)),
        (Color(red: 0.86, green: 0.30, blue: 0.56), Color(red: 0.98, green: 0.45, blue: 0.48)),
        (Color(red: 0.20, green: 0.55, blue: 0.95), Color(red: 0.25, green: 0.78, blue: 0.98)),
        (Color(red: 0.45, green: 0.38, blue: 0.85), Color(red: 0.80, green: 0.42, blue: 0.92)),
        (Color(red: 0.30, green: 0.62, blue: 0.30), Color(red: 0.62, green: 0.78, blue: 0.24)),
    ]
    static func pair(for s: String) -> (Color, Color) {
        var h: UInt32 = 2166136261
        for b in s.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return pairs[Int(h % UInt32(pairs.count))]
    }
}

struct Avatar: View {
    let name: String
    var image: NSImage? = nil
    var size: CGFloat = 36

    private var initials: String {
        let letters = name.split(separator: " ").prefix(2).compactMap { $0.first(where: { $0.isLetter }) }
        if letters.isEmpty { return "" }
        return String(letters).uppercased()
    }

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                let p = Palette.pair(for: name)
                LinearGradient(colors: [p.0, p.1], startPoint: .topLeading, endPoint: .bottomTrailing)
                if initials.isEmpty {
                    Image(systemName: "person.fill").font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(.white.opacity(0.92))
                } else {
                    Text(initials).font(.system(size: size * 0.38, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

/// Avatar that loads a contact photo from the phone when it has one.
struct ContactAvatar: View {
    @Environment(PhoneStore.self) private var store
    let name: String
    let number: String?
    var size: CGFloat = 36
    @State private var image: NSImage?

    var body: some View {
        Avatar(name: name, image: image, size: size)
            .task(id: number) {
                guard let c = store.contact(for: number) else { return }
                if let i = store.cached("contact-\(c.id)") { image = i; return }
                image = await store.contactPhoto(c)
            }
    }
}

struct BatteryGlyph: View {
    let level: Int
    let charging: Bool
    var body: some View {
        let symbol: String = {
            if charging { return "battery.100percent.bolt" }
            switch level {
            case ..<13: return "battery.0percent"
            case ..<38: return "battery.25percent"
            case ..<63: return "battery.50percent"
            case ..<88: return "battery.75percent"
            default: return "battery.100percent"
            }
        }()
        Image(systemName: symbol)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(level >= 0 && level < 20 && !charging ? Brand.rose : (charging ? Brand.mint : .primary))
    }
}

struct SignalBars: View {
    let level: Int
    var body: some View {
        HStack(alignment: .bottom, spacing: 1.6) {
            ForEach(0..<4) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i < level ? Color.primary : Color.primary.opacity(0.18))
                    .frame(width: 3, height: 4 + CGFloat(i) * 2.6)
            }
        }
        .frame(height: 12, alignment: .bottom)
    }
}

enum Fmt {
    static let time: DateFormatter = { let f = DateFormatter(); f.dateStyle = .none; f.timeStyle = .short; return f }()
    static let day: DateFormatter = { let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("EEE"); return f }()
    static let date: DateFormatter = { let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("d MMM"); return f }()
    static let full: DateFormatter = { let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f }()
    static let header: DateFormatter = { let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("EEEE d MMMM"); return f }()

    static func short(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return time.string(from: d) }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        if let days = cal.dateComponents([.day], from: d, to: Date()).day, days < 7 { return day.string(from: d) }
        return date.string(from: d)
    }

    static func dayHeader(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        return header.string(from: d)
    }

    static func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

    static func duration(_ s: Int64) -> String {
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \((s % 3600) / 60)m"
    }
}

struct CardStyle: ViewModifier {
    var radius: CGFloat = 14
    func body(content: Content) -> some View {
        content
            .background(Brand.card, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Brand.hairline))
    }
}

extension View {
    func card(_ radius: CGFloat = 14) -> some View { modifier(CardStyle(radius: radius)) }
}

/// An empty-state block with a symbol, a title and one line.
struct EmptyState: View {
    let symbol: String
    let title: String
    let detail: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Brand.indigo.opacity(0.85))
                .frame(width: 72, height: 72)
                .background(Brand.indigo.opacity(0.09), in: Circle())
            Text(title).font(.title3.weight(.semibold))
            Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 340)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A note shown when the phone has not granted a permission for a feature.
struct PermissionNote: View {
    let feature: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield").foregroundStyle(Brand.amber)
            Text("Allow **\(feature)** in Tandem on your phone to see this here.").font(.callout)
            Spacer()
        }
        .padding(12)
        .background(Brand.amber.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }
}
