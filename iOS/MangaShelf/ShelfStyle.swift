import SwiftUI
import UIKit

/// Reference-based iPhone point values; final alignment requires native screenshot review.
enum ShelfStyle {
    private static func rgb(_ value: UInt32) -> UIColor {
        UIColor(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }
    private static func mixed(_ base: UInt32, _ tint: UInt32, _ fraction: Double) -> UInt32 {
        let amount = min(1.0, max(0.0, fraction))
        func channel(_ shift: UInt32) -> UInt32 {
            let baseChannel = Double((base >> shift) & 0xFF)
            let tintChannel = Double((tint >> shift) & 0xFF)
            let blended = baseChannel * (1.0 - amount) + tintChannel * amount
            return UInt32(blended.rounded())
        }
        let red = channel(16) << 16
        let green = channel(8) << 8
        let blue = channel(0)
        return red | green | blue
    }
    private static var primary: (dark: UInt32, light: UInt32) {
        switch InterfaceState.shared.palette {
        case "blue": return (0x0A84FF, 0x007AFF)
        case "green": return (0x7BD79C, 0x286541)
        case "purple": return (0xCFB8FF, 0x6A42A7)
        default: return (0xAEC6FF, 0x335CA8)
        }
    }
    private static func color(_ dark: UInt32, light: UInt32, surface: Bool = false) -> Color {
        let black = InterfaceState.shared.pureBlack
        let blend = InterfaceState.shared.blend
        let palette = primary
        func surfaceColor(_ base: UInt32, darkMode: Bool) -> UInt32 {
            guard surface else { return base }
            let level = darkMode && black ? 0 : blend
            return level >= 10 ? mixed(base, darkMode ? palette.dark : palette.light, (level - 10) / 300)
                : mixed(base, darkMode ? 0x000000 : 0xFFFFFF, (10 - level) / 300)
        }
        let darkValue = surfaceColor(dark, darkMode: true), lightValue = surfaceColor(light, darkMode: false)
        return Color(uiColor: UIColor { traits in rgb(traits.userInterfaceStyle == .dark ? darkValue : lightValue) })
    }
    static var background: Color { color(InterfaceState.shared.pureBlack ? 0x000000 : 0x111215, light: 0xF8F9FC, surface: true) }
    static var header: Color { color(0x1C1E24, light: 0xEEF0F6, surface: true) }
    static var menu: Color { color(0x1D1E22, light: 0xF4F5F9, surface: true) }
    static var popup: Color { color(0x1C1D21, light: 0xF5F6FA, surface: true) }
    static var card: Color { color(0x18191E, light: 0xFFFFFF, surface: true) }
    static var selected: Color { color(0x2F323B, light: 0xDFE6F4, surface: true) }
    static var accent: Color { color(primary.dark, light: primary.light) }
    static var text: Color { color(0xECEEF4, light: 0x18191E) }
    static var secondary: Color { color(0x9FA4B2, light: 0x5C616B) }
    static var border: Color { color(0x292B33, light: 0xDFE2EA) }
    static var onAccent: Color { color(0x0B1528, light: 0xFFFFFF) }
    static let pageInset: CGFloat = 12
    static let gridSpacing: CGFloat = 8
    static let coverRatio: CGFloat = 0.69
    static let coverRadius: CGFloat = 7
}

enum ShelfTab: Int, CaseIterable, Identifiable {
    case library, updates, browse, history, more
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .library: return L10n.string("Library")
        case .updates: return L10n.string("Updates")
        case .browse: return L10n.string("Browse")
        case .history: return L10n.string("History")
        case .more: return L10n.string("More")
        }
    }
    var symbol: String {
        switch self {
        case .library: return "books.vertical.fill"
        case .updates: return "bolt.fill"
        case .browse: return "safari"
        case .history: return "clock.fill"
        case .more: return "gearshape.fill"
        }
    }
}

private struct ShelfTabSelectionKey: EnvironmentKey {
    static let defaultValue: Binding<Int> = .constant(0)
}
extension EnvironmentValues {
    var shelfTabSelection: Binding<Int> {
        get { self[ShelfTabSelectionKey.self] }
        set { self[ShelfTabSelectionKey.self] = newValue }
    }
}

struct ShelfIcon: View {
    @Environment(\.locale) private var interfaceLocale
    let symbol: String
    var body: some View {
        TachiIcon(symbol: symbol, size: 21)
            .frame(width: 40, height: 40).contentShape(Rectangle())
    }
}

struct ShelfIconButton: View {
    @Environment(\.locale) private var interfaceLocale
    let title: String
    let symbol: String
    let action: () -> Void
    init(_ title: String, symbol: String, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.action = action
    }
    var body: some View {
        Button(action: action) { ShelfIcon(symbol: symbol) }
            .buttonStyle(.plain).accessibilityLabel(title)
    }
}

struct ShelfHeader<Left: View, Right: View>: View {
    @Environment(\.locale) private var interfaceLocale
    let title: String
    var filled = false
    @ViewBuilder var left: () -> Left
    @ViewBuilder var right: () -> Right
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title2) private var titleSize = 24.0
    var body: some View {
        VStack(spacing: 0) {
            if title.isEmpty {
                HStack(spacing: 0) {
                    left()
                    Spacer(minLength: 4)
                    right()
                }
                .padding(.horizontal, 6)
                .frame(minHeight: 46)
            } else if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).shelfFont(size: min(titleSize, 28), weight: .bold)
                        .foregroundStyle(ShelfStyle.text).accessibilityAddTraits(.isHeader)
                    HStack(spacing: 2) {
                        Spacer(minLength: 0)
                        right()
                        left()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
            } else {
                HStack(spacing: 6) {
                    Text(title).shelfFont(size: min(titleSize, 26), weight: .bold)
                        .foregroundStyle(ShelfStyle.text).lineLimit(1).minimumScaleFactor(0.78)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    right()
                    left()
                }
                .padding(.leading, 14).padding(.trailing, 8)
                .frame(minHeight: 48)
            }
        }
        .frame(maxWidth: .infinity)
        .foregroundStyle(ShelfStyle.text)
        .background((filled ? ShelfStyle.header : ShelfStyle.background).ignoresSafeArea(edges: .top))
    }
}

struct ShelfTabBar: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var interfaceLocale
    @Environment(\.shelfTabSelection) private var selection
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption2) private var labelSize = 10.5
    @Namespace private var activeTabHighlight
    var body: some View {
        HStack(spacing: 2) {
            // Physical order follows the reference: library on the left, more on the right.
            ForEach(InterfaceState.shared.visibleTabs) { tab in
                let isSelected = selection.wrappedValue == tab.rawValue
                Button {
                    withAnimation(DesignTokens.Motion.snappy(reduceMotion: reduceMotion)) {
                        selection.wrappedValue = tab.rawValue
                    }
                } label: {
                    VStack(spacing: 3) {
                        if tab == .library { ShelfBooksIcon().scaleEffect(0.84) }
                        else { TachiIcon(symbol: tab.symbol, size: 22) }
                        if InterfaceState.shared.tabLabels {
                            Text(tab.title).font(.system(size: min(labelSize, 12), weight: isSelected ? .semibold : .medium))
                                .lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: typeSize.isAccessibilitySize ? 76 : 52)
                    .foregroundStyle(isSelected ? ShelfStyle.accent : ShelfStyle.secondary)
                    .background {
                        if isSelected {
                            Capsule().fill(ShelfStyle.accent.opacity(0.16))
                                .matchedGeometryEffect(id: "shelf.tab.pill", in: activeTabHighlight)
                                .padding(.vertical, 2)
                        }
                    }
                    .contentShape(Capsule())
                }.buttonStyle(.plain)
                    .accessibilityLabel(tab.title)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("tab.\(tab.rawValue)")
                    .accessibilityShowsLargeContentViewer {
                        Label(tab.title, systemImage: tab.symbol)
                    }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .padding(.vertical, 4).padding(.horizontal, 6)
        .background {
            if reduceTransparency || !InterfaceState.shared.liquidGlass {
                Capsule().fill(ShelfStyle.menu)
                    .overlay(Capsule().strokeBorder(ShelfStyle.border.opacity(0.75), lineWidth: 0.5))
            }
        }
        .glassEffect(reduceTransparency || !InterfaceState.shared.liquidGlass ? .identity : .regular, in: Capsule())
        .frame(maxWidth: 520).padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 6)
        .frame(maxWidth: .infinity)
    }
}

private struct ShelfRootModifier<Left: View, Right: View>: ViewModifier {
    let title: String
    let filled: Bool
    let showTabs: Bool
    let left: () -> Left
    let right: () -> Right
    func body(content: Content) -> some View {
        content.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ShelfStyle.background)
            .foregroundStyle(ShelfStyle.text)
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                ShelfHeader(title: title, filled: filled, left: left, right: right)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showTabs { ShelfTabBar() }
            }
            .background(ShelfStyle.background.ignoresSafeArea())
    }
}

extension View {
    func shelfRoot<Left: View, Right: View>(_ title: String, filled: Bool = false, showTabs: Bool = true,
                                           @ViewBuilder left: @escaping () -> Left,
                                           @ViewBuilder right: @escaping () -> Right) -> some View {
        modifier(ShelfRootModifier(title: title, filled: filled, showTabs: showTabs, left: left, right: right))
    }
    func shelfPage() -> some View {
        self.scrollContentBackground(.hidden).background(ShelfStyle.background.ignoresSafeArea())
            .foregroundStyle(ShelfStyle.text).tint(ShelfStyle.accent)
            .toolbar(.visible, for: .navigationBar)
            .toolbarBackground(ShelfStyle.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
    }
}

struct ShelfSearchField: View {
    @Environment(\.locale) private var interfaceLocale
    @Binding var text: String
    let prompt: String
    var body: some View {
        HStack(spacing: 10) {
            TachiIcon(symbol: "magnifyingglass", size: 21).foregroundStyle(ShelfStyle.secondary)
            TextField(prompt, text: $text).submitLabel(.search).autocorrectionDisabled()
            if !text.isEmpty {
                ShelfIconButton(L10n.string("Clear search"), symbol: "xmark.circle.fill") { text = "" }
            }
        }.padding(.horizontal, 12).frame(minHeight: 44)
            .background(ShelfStyle.header, in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 12).padding(.vertical, 6)
    }
}

struct ShelfEmptyState: View {
    @Environment(\.locale) private var interfaceLocale
    let title: String
    var message: String? = nil
    var body: some View {
        VStack(spacing: 22) {
            Text("( ˘･_･˘ )").font(.system(size: 44, weight: .light))
                .environment(\.layoutDirection, .leftToRight).accessibilityHidden(true)
            Text(title).shelfFont(.headline).multilineTextAlignment(.center)
            if let message { Text(message).shelfFont(.subheadline).foregroundStyle(ShelfStyle.secondary).multilineTextAlignment(.center) }
        }.padding(24).frame(maxWidth: .infinity)
    }
}

struct ShelfPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.shelfFont(.body).frame(maxWidth: .infinity).padding(.vertical, 16)
            .foregroundStyle(ShelfStyle.onAccent).background(ShelfStyle.accent, in: Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}

struct ShelfCoverLabel: ViewModifier {
    let title: String
    let badge: String?
    var downloadedBadge: String? = nil
    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [.clear, .black.opacity(0.45), .black.opacity(0.88)], startPoint: .top, endPoint: .bottom).frame(height: 80)
            }
            .overlay(alignment: .bottomLeading) {
                Text(title).shelfFont(.caption, weight: .semibold).foregroundStyle(.white).lineLimit(2)
                    .multilineTextAlignment(.leading).padding(8)
            }
            .overlay(alignment: .topTrailing) {
                if let badge {
                    Text(badge).font(.system(size: 11, weight: .bold)).monospacedDigit()
                        .foregroundStyle(ShelfStyle.onAccent).padding(.horizontal, 6).padding(.vertical, 3)
                        .background(ShelfStyle.accent, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .padding(6)
                }
            }
            .overlay(alignment: .topLeading) {
                if let downloadedBadge {
                    HStack(spacing: 2) {
                        Image(systemName: "arrow.down").font(.system(size: 9, weight: .bold))
                        Text(downloadedBadge).font(.system(size: 10.5, weight: .bold)).monospacedDigit()
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 3)
                    .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: ShelfStyle.coverRadius, style: .continuous))
    }
}

struct ShelfBackupLink: View {
    @Environment(\.locale) private var interfaceLocale
    var body: some View {
        NavigationLink { BackupHubView() } label: { ShelfIcon(symbol: "cloud") }
            .buttonStyle(.plain).accessibilityLabel(L10n.string("Backup"))
    }
}

#if DEBUG
#Preview("MangaShelf Dark Shell") {
    VStack {
        ShelfHeader(title: L10n.string("Library"), left: { ShelfIcon(symbol: "magnifyingglass") }, right: { ShelfBackupLink() })
        Spacer()
        ShelfEmptyState(title: L10n.string("No new chapters"))
        Spacer()
        ShelfTabBar()
    }
    .background(ShelfStyle.background)
    .environment(\.layoutDirection, L10n.language.direction)
    .environment(\.locale, L10n.language.locale)
    .preferredColorScheme(.dark)
}
#endif
