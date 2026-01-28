import Foundation
import os.log

/// Centralized logging for CamMonitor
/// Logs are visible in Console.app but not in release builds' stdout
enum Log {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "com.cammonitor.app"

    static let camera = Logger(subsystem: subsystem, category: "Camera")
    static let wifi = Logger(subsystem: subsystem, category: "WiFi")
    static let ptp = Logger(subsystem: subsystem, category: "PTP")
    static let discovery = Logger(subsystem: subsystem, category: "Discovery")
    static let ui = Logger(subsystem: subsystem, category: "UI")

    /// Debug logging - only in DEBUG builds
    static func debug(_ message: String, category: Logger = camera) {
        #if DEBUG
        category.debug("\(message)")
        #endif
    }
}

/// User-facing error messages for WiFi camera operations
enum CameraError: LocalizedError {
    case notConnected
    case connectionFailed(String)
    case connectionTimeout
    case authenticationFailed
    case liveViewNotAvailable
    case liveViewNotEnabled
    case networkUnreachable
    case cameraNotFound
    case cameraBusy
    case unknownError(String)

    var errorDescription: String? {
        switch self {
        case .notConnected:
            return "Not connected to camera"
        case .connectionFailed(let detail):
            return "Connection failed: \(detail)"
        case .connectionTimeout:
            return "Connection timed out. Make sure your iPad is connected to the camera's WiFi network."
        case .authenticationFailed:
            return "Camera authentication failed. Try reconnecting."
        case .liveViewNotAvailable:
            return "Live view is not available. Make sure the camera is in PC Remote mode."
        case .liveViewNotEnabled:
            return "Live view is disabled on the camera. Enable it in camera settings."
        case .networkUnreachable:
            return "Cannot reach camera. Check your WiFi connection."
        case .cameraNotFound:
            return "No camera found. Make sure PC Remote is enabled on your camera."
        case .cameraBusy:
            return "Camera is busy. Wait a moment and try again."
        case .unknownError(let detail):
            return "An error occurred: \(detail)"
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .notConnected, .connectionFailed, .connectionTimeout, .networkUnreachable:
            return "1. Enable PC Remote on your camera\n2. Connect iPad to camera's WiFi\n3. Try connecting again"
        case .authenticationFailed:
            return "Disconnect and reconnect to the camera"
        case .liveViewNotAvailable, .liveViewNotEnabled:
            return "Check camera settings and ensure PC Remote mode is active"
        case .cameraNotFound:
            return "Make sure PC Remote Function is enabled in camera Network settings"
        case .cameraBusy:
            return "Wait for the camera to finish its current operation"
        case .unknownError:
            return "Try disconnecting and reconnecting"
        }
    }
}
