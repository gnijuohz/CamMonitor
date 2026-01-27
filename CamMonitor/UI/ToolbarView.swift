import SwiftUI

struct ToolbarView: View {
    @ObservedObject var settings: AppSettings
    var onSettingsTapped: () -> Void

    var body: some View {
        HStack(spacing: 32) {
            // Focus Peaking
            ToolbarButton(
                icon: "scope",
                label: "Focus",
                isActive: settings.showFocusPeaking,
                activeColor: settings.focusPeakingColor.color
            ) {
                settings.showFocusPeaking.toggle()
            }

            // Zebras
            ToolbarButton(
                icon: "line.diagonal",
                label: "Zebra",
                isActive: settings.showZebras,
                activeColor: .yellow
            ) {
                settings.showZebras.toggle()
            }

            // Histogram
            ToolbarButton(
                icon: "chart.bar.fill",
                label: "Histogram",
                isActive: settings.showHistogram,
                activeColor: .white
            ) {
                settings.showHistogram.toggle()
            }

            // Framing Guide
            ToolbarButton(
                icon: "grid",
                label: settings.framingGuide == .none ? "Guide" : settings.framingGuide.rawValue,
                isActive: settings.framingGuide != .none,
                activeColor: .white
            ) {
                settings.cycleFramingGuide()
            }

            // Settings
            ToolbarButton(
                icon: "gearshape.fill",
                label: "Settings",
                isActive: false,
                activeColor: .white
            ) {
                onSettingsTapped()
            }
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 16)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.black.opacity(0.7))
        )
    }
}

struct ToolbarButton: View {
    let icon: String
    let label: String
    let isActive: Bool
    let activeColor: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    Image(systemName: icon)
                        .font(.system(size: 24))
                        .foregroundColor(isActive ? activeColor : .gray)

                    // Active indicator dot
                    if isActive {
                        Circle()
                            .fill(activeColor)
                            .frame(width: 8, height: 8)
                            .offset(x: 14, y: -10)
                    }
                }

                Text(label)
                    .font(.caption2)
                    .foregroundColor(isActive ? .white : .gray)
            }
            .frame(minWidth: 60)
        }
        .buttonStyle(.plain)
    }
}

#Preview {
    ZStack {
        Color.black.ignoresSafeArea()
        ToolbarView(settings: AppSettings(), onSettingsTapped: {})
    }
}
