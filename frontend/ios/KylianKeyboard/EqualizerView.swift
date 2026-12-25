import SwiftUI

/// Bars that follow the voice: the low, loud part in the middle, and higher sounds outward.
struct EqualizerView: View {
    let bands: [Float]
    let tint: Color

    private static let barWidth: CGFloat = 3
    private static let spacing: CGFloat = 3

    var body: some View {
        GeometryReader { space in
            let count = max(1, Int((space.size.width + Self.spacing) / (Self.barWidth + Self.spacing)))
            Bars(levels: Levels(values: levels(for: count)), barWidth: Self.barWidth, spacing: Self.spacing)
                .fill(tint)
                .animation(.linear(duration: 0.07), value: bands)
        }
        .accessibilityHidden(true)
    }

    private func levels(for count: Int) -> [Float] {
        guard bands.count > 1 else { return Array(repeating: 0, count: count) }
        let middle = Float(count - 1) / 2
        return (0..<count).map { bar in
            let distance = middle == 0 ? 0 : abs(Float(bar) - middle) / middle
            let position = distance * Float(bands.count - 1)
            let lower = min(Int(position), bands.count - 2)
            let mixed = bands[lower] + (bands[lower + 1] - bands[lower]) * (position - Float(lower))
            return mixed * (1 - 0.35 * distance)
        }
    }

    private struct Levels: VectorArithmetic {
        var values: [Float]

        static let zero = Levels(values: [])

        var magnitudeSquared: Double { values.reduce(0) { $0 + Double($1 * $1) } }
        mutating func scale(by factor: Double) { values = values.map { $0 * Float(factor) } }
        static func + (a: Levels, b: Levels) -> Levels { combine(a, b, +) }
        static func - (a: Levels, b: Levels) -> Levels { combine(a, b, -) }

        private static func combine(_ a: Levels, _ b: Levels, _ operation: (Float, Float) -> Float) -> Levels {
            Levels(values: (0..<max(a.values.count, b.values.count)).map {
                operation($0 < a.values.count ? a.values[$0] : 0, $0 < b.values.count ? b.values[$0] : 0)
            })
        }
    }

    /// One shape for all bars, which costs far less than a view for each.
    private struct Bars: Shape {
        var levels: Levels
        let barWidth: CGFloat
        let spacing: CGFloat

        var animatableData: Levels {
            get { levels }
            set { levels = newValue }
        }

        func path(in rect: CGRect) -> Path {
            var path = Path()
            let total = CGFloat(levels.values.count) * (barWidth + spacing) - spacing
            for (index, level) in levels.values.enumerated() {
                let height = barWidth + (rect.height - barWidth) * CGFloat(min(max(level, 0), 1))
                path.addRoundedRect(
                    in: CGRect(
                        x: (rect.width - total) / 2 + CGFloat(index) * (barWidth + spacing),
                        y: rect.midY - height / 2, width: barWidth, height: height
                    ),
                    cornerSize: CGSize(width: barWidth / 2, height: barWidth / 2)
                )
            }
            return path
        }
    }
}
