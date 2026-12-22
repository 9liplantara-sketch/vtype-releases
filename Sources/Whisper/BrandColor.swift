import SwiftUI

extension Color {
    init(hex: UInt) {
        self = Color(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0
        )
    }
}

/// VType state colours for the menu bar icon. Cyan marks recording and
/// processing. Error stays a deep red so the glyph remains readable.
enum BrandColor {
    struct Pill {
        let fill: Color
        let glyph: Color
    }

    private static let black = Color(hex: 0x141719)
    private static let white = Color.white

    static func recording(dark: Bool) -> Pill {
        Pill(fill: Color(hex: 0x00D8D8), glyph: black)
    }

    static func rewriting(dark: Bool) -> Pill {
        Pill(fill: Color(hex: 0x00D8D8), glyph: black)
    }

    static func working(dark: Bool) -> Pill {
        Pill(fill: Color(hex: 0x00D8D8), glyph: black)
    }

    static func error(dark: Bool) -> Pill {
        Pill(fill: Color(hex: 0xB42318), glyph: white)
    }
}
