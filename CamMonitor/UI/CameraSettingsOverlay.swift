import SwiftUI

// MARK: - Camera Settings Row

/// Horizontal row showing current exposure settings with swipe-to-adjust
struct CameraSettingsRow: View {
    @ObservedObject var wifiManager: WiFiCameraManager

    var body: some View {
        HStack(spacing: 12) {
            if let settings = wifiManager.exposureSettings {
                // Shutter Speed
                if let shutter = settings.shutterSpeed {
                    SwipeableSettingView(
                        label: "SS",
                        setting: shutter,
                        onValueChanged: { newValue in
                            Task {
                                await wifiManager.setProperty(code: shutter.code, value: newValue)
                            }
                        }
                    )
                }

                // Aperture
                if let aperture = settings.aperture {
                    SwipeableSettingView(
                        label: "F",
                        setting: aperture,
                        onValueChanged: { newValue in
                            Task {
                                await wifiManager.setProperty(code: aperture.code, value: newValue)
                            }
                        }
                    )
                }

                // ISO
                if let iso = settings.iso {
                    SwipeableSettingView(
                        label: "ISO",
                        setting: iso,
                        onValueChanged: { newValue in
                            Task {
                                await wifiManager.setProperty(code: iso.code, value: newValue)
                            }
                        }
                    )
                }

                // White Balance
                if let wb = settings.whiteBalance {
                    SwipeableSettingView(
                        label: "WB",
                        setting: wb,
                        onValueChanged: { newValue in
                            Task {
                                await wifiManager.setProperty(code: wb.code, value: newValue)
                            }
                        }
                    )
                }

                // Exposure Compensation
                if let ev = settings.exposureComp {
                    SwipeableSettingView(
                        label: "EV",
                        setting: ev,
                        onValueChanged: { newValue in
                            Task {
                                await wifiManager.setProperty(code: ev.code, value: newValue)
                            }
                        }
                    )
                }
            } else {
                // Loading state
                Text("Loading...")
                    .font(.system(size: 12))
                    .foregroundColor(.gray)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.black.opacity(0.6))
        )
    }
}

// MARK: - Swipeable Setting View

/// Individual setting that can be swiped to change value
struct SwipeableSettingView: View {
    let label: String
    let setting: CameraSetting
    let onValueChanged: (UInt32) -> Void

    @State private var dragOffset: CGFloat = 0
    @State private var previewIndex: Int?
    @GestureState private var isDragging = false

    // Points of drag per step
    private let pointsPerStep: CGFloat = 25

    var body: some View {
        VStack(spacing: 2) {
            // Label
            Text(label)
                .font(.system(size: 9, weight: .medium))
                .foregroundColor(.gray)

            // Value
            Text(displayValue)
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .foregroundColor(setting.isEnabled ? .white : .gray)
                .scaleEffect(isDragging ? 1.1 : 1.0)
                .animation(.easeOut(duration: 0.1), value: isDragging)
        }
        .frame(minWidth: 50)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 5)
                .updating($isDragging) { _, state, _ in
                    state = true
                }
                .onChanged { value in
                    guard setting.isEnabled, !setting.allowedValues.isEmpty else { return }

                    let steps = Int(value.translation.width / pointsPerStep)
                    if let currentIdx = setting.currentIndex {
                        let newIndex = max(0, min(setting.allowedValues.count - 1, currentIdx + steps))
                        if newIndex != previewIndex {
                            previewIndex = newIndex
                            // Haptic feedback
                            let generator = UIImpactFeedbackGenerator(style: .light)
                            generator.impactOccurred()
                        }
                    }
                }
                .onEnded { _ in
                    guard setting.isEnabled else { return }

                    if let newIndex = previewIndex,
                       newIndex != setting.currentIndex,
                       newIndex >= 0 && newIndex < setting.allowedValues.count {
                        let newValue = setting.allowedValues[newIndex]
                        onValueChanged(newValue)
                    }
                    previewIndex = nil
                }
        )
        .opacity(setting.isEnabled ? 1.0 : 0.5)
    }

    private var displayValue: String {
        if let idx = previewIndex, idx >= 0 && idx < setting.allowedValues.count {
            return CameraSetting.formatValue(setting.allowedValues[idx], forProperty: setting.code)
        }
        return setting.displayString
    }
}

// MARK: - Preview

#Preview("Camera Settings Row") {
    ZStack {
        Color.black
        CameraSettingsRow(wifiManager: WiFiCameraManager())
    }
}
