import SwiftUI
import TokenSpeedCore

/// A clear day: pale sky above, near-white ground below, ink for text.
enum Palette {
    static let ink = Color(hex: 0x17212C)
    static let secondary = Color(hex: 0x4F5E6E)
    static let tertiary = Color(hex: 0x6E7D8D)
    static let hairline = Color(hex: 0xD9E3ED)
    static let highlight = Color(hex: 0xEAF2FA)
    static let skyTop = Color(hex: 0xB9DAF5)
    static let skyMiddle = Color(hex: 0xDBECFA)
    static let ground = Color(hex: 0xFBFDFF)
    static let sky = Color(hex: 0x3E97E6)
    static let running = Color(hex: 0x27BE73)
    static let stopped = Color(hex: 0xF0473D)
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

extension SpeedTier {
    /// Red, yellow, green, purple: slow to fast.
    var color: Color {
        switch self {
        case .slow: Color(hex: 0xF0473D)
        case .medium: Color(hex: 0xF4AE00)
        case .fast: Color(hex: 0x23B56E)
        case .blazing: Color(hex: 0x8A55F7)
        }
    }

    /// The same hue, dark enough to read as text on white.
    var textColor: Color {
        switch self {
        case .slow: Color(hex: 0xDB352B)
        case .medium: Color(hex: 0xBF8200)
        case .fast: Color(hex: 0x128F54)
        case .blazing: Color(hex: 0x7138E8)
        }
    }

    var label: String {
        switch self {
        case .slow: "<20"
        case .medium: "20–50"
        case .fast: "50–100"
        case .blazing: "≥100"
        }
    }
}

/// One set of motion values, so everything in the panel moves alike.
enum Motion {
    /// The panel opening from the menu bar.
    static let open = Animation.spring(duration: 0.32, bounce: 0.14)
    static let close = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.14)
    /// Rows arriving, leaving and making room.
    static let list = Animation.spring(duration: 0.4, bounce: 0.12)
    /// The hover highlight gliding between rows.
    static let glide = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.22)
    /// Digits rolling to a new value.
    static let roll = Animation.spring(duration: 0.6, bounce: 0.1)
    static let fade = Animation.easeOut(duration: 0.2)
    /// Delay between neighbouring rows when the panel opens.
    static let stagger = 0.03
}

/// Rows come in slightly blurred from above and leave in place, quicker.
struct RowTransition: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .blur(radius: phase.isIdentity ? 0 : 5)
            .offset(y: phase == .willAppear ? -8 : 0)
            .scaleEffect(phase == .didDisappear ? 0.97 : 1, anchor: .leading)
    }
}
