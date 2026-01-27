import SwiftUI

struct HistogramOverlay: View {
    let histogramData: [Float]
    let position: HistogramPosition
    let size: HistogramSize

    var body: some View {
        GeometryReader { geometry in
            HistogramView(data: histogramData)
                .frame(width: size.dimensions.width, height: size.dimensions.height)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.black.opacity(0.6))
                )
                .position(positionFor(geometry: geometry))
        }
        .allowsHitTesting(false)
    }

    private func positionFor(geometry: GeometryProxy) -> CGPoint {
        let padding: CGFloat = 30
        let halfWidth = size.dimensions.width / 2
        let halfHeight = size.dimensions.height / 2

        switch position {
        case .topLeft:
            return CGPoint(x: padding + halfWidth, y: padding + halfHeight)
        case .topRight:
            return CGPoint(x: geometry.size.width - padding - halfWidth, y: padding + halfHeight)
        case .bottomLeft:
            return CGPoint(x: padding + halfWidth, y: geometry.size.height - padding - halfHeight)
        case .bottomRight:
            return CGPoint(x: geometry.size.width - padding - halfWidth, y: geometry.size.height - padding - halfHeight)
        }
    }
}

struct HistogramView: View {
    let data: [Float]

    var body: some View {
        GeometryReader { geometry in
            Path { path in
                guard !data.isEmpty else { return }

                let maxValue = data.max() ?? 1.0
                guard maxValue > 0 else { return }

                let barWidth = geometry.size.width / CGFloat(data.count)

                path.move(to: CGPoint(x: 0, y: geometry.size.height))

                for (index, value) in data.enumerated() {
                    let normalizedValue = CGFloat(value / maxValue)
                    let barHeight = normalizedValue * geometry.size.height
                    let x = CGFloat(index) * barWidth

                    path.addLine(to: CGPoint(x: x, y: geometry.size.height - barHeight))
                }

                path.addLine(to: CGPoint(x: geometry.size.width, y: geometry.size.height))
                path.closeSubpath()
            }
            .fill(
                LinearGradient(
                    colors: [.white.opacity(0.8), .white.opacity(0.4)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            // Border
            RoundedRectangle(cornerRadius: 4)
                .stroke(Color.white.opacity(0.3), lineWidth: 1)
        }
        .padding(8)
    }
}

#Preview {
    ZStack {
        Color.black

        // Generate sample histogram data (bell curve-ish)
        HistogramOverlay(
            histogramData: (0..<256).map { i in
                let x = Float(i - 128) / 50.0
                return exp(-x * x)
            },
            position: .bottomLeft,
            size: .medium
        )
    }
    .ignoresSafeArea()
}
