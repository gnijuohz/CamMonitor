import SwiftUI

struct LoupeView: View {
    let image: CGImage?
    let magnification: CGFloat
    let position: CGPoint
    let size: CGFloat

    init(image: CGImage?, magnification: CGFloat = 3.0, position: CGPoint, size: CGFloat = 150) {
        self.image = image
        self.magnification = magnification
        self.position = position
        self.size = size
    }

    var body: some View {
        ZStack {
            if let image = image {
                Image(decorative: image, scale: 1.0)
                    .resizable()
                    .scaledToFill()
                    .scaleEffect(magnification)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else {
                Circle()
                    .fill(Color.black.opacity(0.5))
                    .frame(width: size, height: size)
            }

            // Border
            Circle()
                .stroke(Color.white, lineWidth: 3)
                .frame(width: size, height: size)

            // Crosshair
            Path { path in
                let center = size / 2
                let lineLength: CGFloat = 20

                // Horizontal line
                path.move(to: CGPoint(x: center - lineLength, y: center))
                path.addLine(to: CGPoint(x: center + lineLength, y: center))

                // Vertical line
                path.move(to: CGPoint(x: center, y: center - lineLength))
                path.addLine(to: CGPoint(x: center, y: center + lineLength))
            }
            .stroke(Color.white.opacity(0.7), lineWidth: 1)
            .frame(width: size, height: size)
        }
        .position(position)
        .shadow(color: .black.opacity(0.5), radius: 10)
    }
}

#Preview {
    ZStack {
        Color.gray
        LoupeView(image: nil, position: CGPoint(x: 200, y: 200))
    }
    .ignoresSafeArea()
}
