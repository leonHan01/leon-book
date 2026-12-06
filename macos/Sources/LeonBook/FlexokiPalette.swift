/// Flexoki by Steph Ango. Chromatic accents use step 600 on Paper and 400 on Black.
struct FlexokiPalette {
    let lightTint, lightSelection, lightAccent: UInt32
    let darkTint, darkSelection, darkAccent: UInt32
    var buttonFill: UInt32? = nil

    static let paper = Self(
        lightTint: 0xF2F0E5, lightSelection: 0xE6E4D9, lightAccent: 0x6F6E69,
        darkTint: 0x282726, darkSelection: 0x403E3C, darkAccent: 0x9F9D96)
    static let black = Self(
        lightTint: 0xE6E4D9, lightSelection: 0xCECDC3, lightAccent: 0x100F0F,
        darkTint: 0x1C1B1A, darkSelection: 0x343331, darkAccent: 0xCECDC3, buttonFill: 0x575653)

    static let red = Self(
        lightTint: 0xFFE1D5, lightSelection: 0xFFCABB, lightAccent: 0xAF3029,
        darkTint: 0x3E1715, darkSelection: 0x6C201C, darkAccent: 0xD14D41)
    static let orange = Self(
        lightTint: 0xFFE7CE, lightSelection: 0xFED3AF, lightAccent: 0xBC5215,
        darkTint: 0x40200D, darkSelection: 0x71320D, darkAccent: 0xDA702C)
    static let yellow = Self(
        lightTint: 0xFAEEC6, lightSelection: 0xF6E2A0, lightAccent: 0xAD8301,
        darkTint: 0x3A2D04, darkSelection: 0x664D01, darkAccent: 0xD0A215, buttonFill: 0x8E6B01)
    static let green = Self(
        lightTint: 0xEDEECF, lightSelection: 0xDDE2B2, lightAccent: 0x66800B,
        darkTint: 0x252D09, darkSelection: 0x3D4C07, darkAccent: 0x879A39)
    static let cyan = Self(
        lightTint: 0xDDF1E4, lightSelection: 0xBFE8D9, lightAccent: 0x24837B,
        darkTint: 0x122F2C, darkSelection: 0x164F4A, darkAccent: 0x3AA99F)
    static let blue = Self(
        lightTint: 0xE1ECEB, lightSelection: 0xC6DDE8, lightAccent: 0x205EA6,
        darkTint: 0x12253B, darkSelection: 0x163B66, darkAccent: 0x4385BE)
    static let purple = Self(
        lightTint: 0xF0EAEC, lightSelection: 0xE2D9E9, lightAccent: 0x5E409D,
        darkTint: 0x261C39, darkSelection: 0x3C2A62, darkAccent: 0x8B7EC8)
    static let magenta = Self(
        lightTint: 0xFEE4E5, lightSelection: 0xFCCFDA, lightAccent: 0xA02F6F,
        darkTint: 0x39172B, darkSelection: 0x641F46, darkAccent: 0xCE5D97)

    func hex(_ role: NativeAppPalette.Role, dark: Bool) -> UInt32 {
        switch role {
        case .canvas: return dark ? 0x100F0F : 0xFFFCF0
        case .surface: return dark ? 0x1C1B1A : 0xFFFCF0
        case .soft: return dark ? 0x282726 : 0xF2F0E5
        case .border: return dark ? 0x403E3C : 0xDAD8CE
        case .text: return dark ? 0xCECDC3 : 0x100F0F
        case .muted: return dark ? 0x878580 : 0x6F6E69
        case .rail, .accentSoft: return dark ? darkTint : lightTint
        case .selection: return dark ? darkSelection : lightSelection
        case .accent: return dark ? darkAccent : lightAccent
        case .button: return buttonFill ?? lightAccent
        }
    }
}
