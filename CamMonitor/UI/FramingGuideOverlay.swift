import SwiftUI

struct FramingGuideOverlay: View {
    let guide: FramingGuide
    let opacity: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                switch guide {
                case .none:
                    EmptyView()

                case .ruleOfThirds:
                    RuleOfThirdsGuide()
                        .stroke(Color.white.opacity(opacity), lineWidth: 1)

                case .ratio16x9:
                    AspectRatioGuide(aspectRatio: 16.0 / 9.0, geometry: geometry)
                        .stroke(Color.white.opacity(opacity), lineWidth: 2)

                case .ratio4x3:
                    AspectRatioGuide(aspectRatio: 4.0 / 3.0, geometry: geometry)
                        .stroke(Color.white.opacity(opacity), lineWidth: 2)

                case .ratio235x1:
                    AspectRatioGuide(aspectRatio: 2.35, geometry: geometry)
                        .stroke(Color.white.opacity(opacity), lineWidth: 2)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

struct RuleOfThirdsGuide: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()

        // Vertical lines at 1/3 and 2/3
        let thirdWidth = rect.width / 3
        path.move(to: CGPoint(x: thirdWidth, y: 0))
        path.addLine(to: CGPoint(x: thirdWidth, y: rect.height))

        path.move(to: CGPoint(x: thirdWidth * 2, y: 0))
        path.addLine(to: CGPoint(x: thirdWidth * 2, y: rect.height))

        // Horizontal lines at 1/3 and 2/3
        let thirdHeight = rect.height / 3
        path.move(to: CGPoint(x: 0, y: thirdHeight))
        path.addLine(to: CGPoint(x: rect.width, y: thirdHeight))

        path.move(to: CGPoint(x: 0, y: thirdHeight * 2))
        path.addLine(to: CGPoint(x: rect.width, y: thirdHeight * 2))

        return path
    }
}

struct AspectRatioGuide: Shape {
    let aspectRatio: CGFloat
    let geometry: GeometryProxy

    func path(in rect: CGRect) -> Path {
        var path = Path()

        let screenAspect = rect.width / rect.height
        var guideRect: CGRect

        if aspectRatio > screenAspect {
            // Letterbox (bars on top/bottom)
            let guideHeight = rect.width / aspectRatio
            let yOffset = (rect.height - guideHeight) / 2
            guideRect = CGRect(x: 0, y: yOffset, width: rect.width, height: guideHeight)

            // Draw top bar
            path.addRect(CGRect(x: 0, y: 0, width: rect.width, height: yOffset))
            // Draw bottom bar
            path.addRect(CGRect(x: 0, y: rect.height - yOffset, width: rect.width, height: yOffset))
        } else {
            // Pillarbox (bars on left/right)
            let guideWidth = rect.height * aspectRatio
            let xOffset = (rect.width - guideWidth) / 2
            guideRect = CGRect(x: xOffset, y: 0, width: guideWidth, height: rect.height)

            // Draw left bar
            path.addRect(CGRect(x: 0, y: 0, width: xOffset, height: rect.height))
            // Draw right bar
            path.addRect(CGRect(x: rect.width - xOffset, y: 0, width: xOffset, height: rect.height))
        }

        // Draw the guide frame
        path.addRect(guideRect)

        return path
    }
}

#Preview {
    ZStack {
        Color.gray
        FramingGuideOverlay(guide: .ruleOfThirds, opacity: 0.7)
    }
    .ignoresSafeArea()
}
