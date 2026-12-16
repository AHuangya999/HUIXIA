import SwiftUI
import EkiCore

enum Ink {
    static let background = Color(red: 0.07, green: 0.06, blue: 0.05)
    static let sidebar = Color(red: 0.11, green: 0.09, blue: 0.08)
    static let card = Color(red: 0.14, green: 0.12, blue: 0.10)
    static let paper = Color(red: 0.93, green: 0.89, blue: 0.82)
    static let muted = Color(red: 0.62, green: 0.56, blue: 0.48)
    static let accent = Color(red: 0.86, green: 0.46, blue: 0.34)
    static let ons = Color(red: 0.86, green: 0.62, blue: 0.28)
    static let krkr = Color(red: 0.58, green: 0.50, blue: 0.78)
    static let line = Color.white.opacity(0.08)
}

enum Typeface {
    static func display(_ size: CGFloat) -> Font { .custom("Songti SC", size: size) }
    static func body(_ size: CGFloat) -> Font { .custom("Songti SC", size: size) }
}

extension EngineKind {
    var tint: Color {
        switch self {
        case .ons: return Ink.ons
        case .krkr: return Ink.krkr
        case .unknown: return Ink.muted
        }
    }
}
