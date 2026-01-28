import SwiftUI
import simd

enum FramingGuide: String, CaseIterable {
    case none = "None"
    case ruleOfThirds = "Rule of Thirds"
    case ratio16x9 = "16:9"
    case ratio4x3 = "4:3"
    case ratio235x1 = "2.35:1"
}

enum FocusPeakingColorOption: String, CaseIterable {
    case red = "Red"
    case blue = "Blue"
    case yellow = "Yellow"
    case green = "Green"

    var color: Color {
        switch self {
        case .red: return .red
        case .blue: return .blue
        case .yellow: return .yellow
        case .green: return .green
        }
    }

    var simdColor: SIMD4<Float> {
        switch self {
        case .red: return SIMD4<Float>(1, 0, 0, 1)
        case .blue: return SIMD4<Float>(0, 0.5, 1, 1)
        case .yellow: return SIMD4<Float>(1, 1, 0, 1)
        case .green: return SIMD4<Float>(0, 1, 0, 1)
        }
    }
}

enum HistogramPosition: String, CaseIterable {
    case topLeft = "Top Left"
    case topRight = "Top Right"
    case bottomLeft = "Bottom Left"
    case bottomRight = "Bottom Right"
}

enum HistogramSize: String, CaseIterable {
    case small = "Small"
    case medium = "Medium"
    case large = "Large"

    var dimensions: CGSize {
        switch self {
        case .small: return CGSize(width: 100, height: 60)
        case .medium: return CGSize(width: 150, height: 90)
        case .large: return CGSize(width: 200, height: 120)
        }
    }
}

@MainActor
class AppSettings: ObservableObject {
    // Focus Peaking
    @Published var showFocusPeaking: Bool = false {
        didSet { save() }
    }
    @Published var focusPeakingColor: FocusPeakingColorOption = .red {
        didSet { save() }
    }
    @Published var focusPeakingSensitivity: Float = 0.5 {
        didSet { save() }
    }

    // Zebras
    @Published var showZebras: Bool = false {
        didSet { save() }
    }
    @Published var zebraThresholdWarning: Float = 0.95 {
        didSet { save() }
    }
    @Published var zebraThresholdClip: Float = 1.0 {
        didSet { save() }
    }

    // Histogram
    @Published var showHistogram: Bool = false {
        didSet { save() }
    }
    @Published var histogramPosition: HistogramPosition = .bottomLeft {
        didSet { save() }
    }
    @Published var histogramSize: HistogramSize = .small {
        didSet { save() }
    }

    // Framing Guides
    @Published var framingGuide: FramingGuide = .none {
        didSet { save() }
    }
    @Published var guideOpacity: Double = 0.5 {
        didSet { save() }
    }

    // WiFi Live View
    @Published var showLiveViewStats: Bool = true {
        didSet { save() }
    }

    private let defaults = UserDefaults.standard

    init() {
        load()
    }

    func cycleFramingGuide() {
        let allCases = FramingGuide.allCases
        guard let currentIndex = allCases.firstIndex(of: framingGuide) else { return }
        let nextIndex = (currentIndex + 1) % allCases.count
        framingGuide = allCases[nextIndex]
    }

    private func save() {
        defaults.set(showFocusPeaking, forKey: "showFocusPeaking")
        defaults.set(focusPeakingColor.rawValue, forKey: "focusPeakingColor")
        defaults.set(focusPeakingSensitivity, forKey: "focusPeakingSensitivity")
        defaults.set(showZebras, forKey: "showZebras")
        defaults.set(zebraThresholdWarning, forKey: "zebraThresholdWarning")
        defaults.set(zebraThresholdClip, forKey: "zebraThresholdClip")
        defaults.set(showHistogram, forKey: "showHistogram")
        defaults.set(histogramPosition.rawValue, forKey: "histogramPosition")
        defaults.set(histogramSize.rawValue, forKey: "histogramSize")
        defaults.set(framingGuide.rawValue, forKey: "framingGuide")
        defaults.set(guideOpacity, forKey: "guideOpacity")
        defaults.set(showLiveViewStats, forKey: "showLiveViewStats")
    }

    private func load() {
        showFocusPeaking = defaults.bool(forKey: "showFocusPeaking")

        if let colorRaw = defaults.string(forKey: "focusPeakingColor"),
           let color = FocusPeakingColorOption(rawValue: colorRaw) {
            focusPeakingColor = color
        }

        if defaults.object(forKey: "focusPeakingSensitivity") != nil {
            focusPeakingSensitivity = defaults.float(forKey: "focusPeakingSensitivity")
        }

        showZebras = defaults.bool(forKey: "showZebras")

        if defaults.object(forKey: "zebraThresholdWarning") != nil {
            zebraThresholdWarning = defaults.float(forKey: "zebraThresholdWarning")
        }
        if defaults.object(forKey: "zebraThresholdClip") != nil {
            zebraThresholdClip = defaults.float(forKey: "zebraThresholdClip")
        }

        showHistogram = defaults.bool(forKey: "showHistogram")

        if let posRaw = defaults.string(forKey: "histogramPosition"),
           let pos = HistogramPosition(rawValue: posRaw) {
            histogramPosition = pos
        }

        if let sizeRaw = defaults.string(forKey: "histogramSize"),
           let size = HistogramSize(rawValue: sizeRaw) {
            histogramSize = size
        }

        if let guideRaw = defaults.string(forKey: "framingGuide"),
           let guide = FramingGuide(rawValue: guideRaw) {
            framingGuide = guide
        }

        if defaults.object(forKey: "guideOpacity") != nil {
            guideOpacity = defaults.double(forKey: "guideOpacity")
        }

        // Default to true if not set
        if defaults.object(forKey: "showLiveViewStats") != nil {
            showLiveViewStats = defaults.bool(forKey: "showLiveViewStats")
        }
    }
}
