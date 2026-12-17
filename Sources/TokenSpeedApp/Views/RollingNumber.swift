import SwiftUI

/// A number whose digits roll to their new value one by one, like a mechanical counter.
struct RollingNumber: View {
    var value: Int
    var size: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var digits: [(place: Int, digit: Int)] {
        let text = Array(String(max(0, value)))
        // Identified by place, so 99 → 100 adds a digit on the left and keeps the others.
        return text.enumerated().map { (text.count - $0.offset, Int(String($0.element)) ?? 0) }
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(digits, id: \.place) { item in
                DigitWheel(digit: item.digit, size: size)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.8, anchor: .bottom)))
            }
        }
        .animation(reduceMotion ? Motion.fade : Motion.roll, value: value)
        .accessibilityRepresentation { Text(verbatim: "\(value)") }
    }
}

private struct DigitWheel: View {
    var digit: Int
    var size: CGFloat

    private var height: CGFloat { (size * 1.16).rounded() }

    var body: some View {
        glyph(0)
            .hidden()
            .overlay(alignment: .top) {
                VStack(spacing: 0) { ForEach(0..<10, id: \.self, content: glyph) }
                    .fixedSize()
                    .offset(y: -CGFloat(digit) * height)
            }
            .clipped()
            .mask {
                // Digits fade at the rim of the wheel instead of being cut.
                LinearGradient(stops: [
                    .init(color: .clear, location: 0), .init(color: .black, location: 0.13),
                    .init(color: .black, location: 0.87), .init(color: .clear, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
    }

    private func glyph(_ digit: Int) -> some View {
        Text(verbatim: "\(digit)")
            .font(.system(size: size, weight: .semibold, design: .rounded).monospacedDigit())
            .frame(height: height)
    }
}
