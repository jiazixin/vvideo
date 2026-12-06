import SwiftUI

enum LibraryPalette {
    static let page = Color(
        uiColor: UIColor {
            $0.userInterfaceStyle == .dark
                ? UIColor(red: 14 / 255, green: 22 / 255, blue: 33 / 255, alpha: 1)
                : UIColor(red: 227 / 255, green: 234 / 255, blue: 240 / 255, alpha: 1)
        })
    static let surface = Color(
        uiColor: UIColor {
            $0.userInterfaceStyle == .dark ? UIColor(red: 23 / 255, green: 33 / 255, blue: 43 / 255, alpha: 1) : .white
        })
    static let accent = Color(
        uiColor: UIColor {
            $0.userInterfaceStyle == .dark
                ? UIColor(red: 106 / 255, green: 179 / 255, blue: 248 / 255, alpha: 1)
                : UIColor(red: 37 / 255, green: 117 / 255, blue: 204 / 255, alpha: 1)
        })
}
