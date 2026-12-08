import SwiftUI

enum LibraryPalette {
    static let page = adaptive(dark: 0x070A12, light: 0xEEF2F8)
    static let surface = adaptive(dark: 0x192030, light: 0xFFFFFF)
    static let accent = adaptive(dark: 0x5AC8FA, light: 0x0068C9)
    static let offline = adaptive(dark: 0xFFB454, light: 0x964600)
    static let stack = adaptive(dark: 0x596175, light: 0xFFFFFF)

    private static func adaptive(dark: UInt32, light: UInt32) -> Color {
        Color(
            uiColor: UIColor { traits in
                let rgb = traits.userInterfaceStyle == .dark ? dark : light
                return UIColor(
                    red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: 1)
            })
    }
}

struct LibraryAmbientBackground: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        GeometryReader { proxy in
            let radius = min(400, proxy.size.width * 0.72)
            ZStack {
                LibraryPalette.page
                RadialGradient(
                    colors: [.blue.opacity(scheme == .dark ? 0.23 : 0.17), .clear],
                    center: UnitPoint(x: 0.14, y: 0.04), startRadius: 0, endRadius: radius)
                RadialGradient(
                    colors: [.orange.opacity(scheme == .dark ? 0.14 : 0.16), .clear],
                    center: UnitPoint(x: 0.9, y: 0.12), startRadius: 0, endRadius: radius * 0.85)
            }
        }.ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}
