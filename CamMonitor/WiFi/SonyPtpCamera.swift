import Foundation

/// Sony-specific PTP-IP camera implementation
class SonyPtpCamera {
    private let client: PtpIpClient
    private(set) var isAuthenticated = false
    private(set) var deviceInfo: SonyDeviceInfo?

    var onDisconnected: (() -> Void)? {
        get { client.onDisconnected }
        set { client.onDisconnected = newValue }
    }

    init() {
        self.client = PtpIpClient()
    }

    // MARK: - Connection

    /// Connect to camera and perform full authentication
    func connect(to host: String, port: UInt16 = 15740) async throws {
        Log.wifi.info("Sony: Connecting to \(host):\(port)...")

        // TCP connection
        try await client.connect(to: host, port: port)

        // PTP-IP handshake (includes event connection)
        try await client.performHandshake(friendlyName: "CamMonitor", host: host, port: port)

        // Open PTP session
        try await client.openSession()

        // Sony-specific authentication
        try await performSonyAuth()

        isAuthenticated = true
        Log.wifi.info("Sony: Fully connected and authenticated")
    }

    func disconnect() async {
        if client.isConnected {
            do {
                try await client.closeSession()
            } catch {
                Log.wifi.error("Sony: Error closing session: \(error)")
            }
        }
        client.disconnect()
        isAuthenticated = false
    }

    // MARK: - Sony Authentication

    /// Perform Sony's proprietary 3-step authentication
    private func performSonyAuth() async throws {
        Log.ptp.info("Sony: Starting authentication sequence...")

        // Helper to check if response is acceptable (Sony may use non-standard codes)
        func isAcceptableResponse(_ code: PtpResponseCode) -> Bool {
            // Accept OK, undefined (0x2000), or session already open
            return code == .ok || code == .undefined || code == .sessionAlreadyOpen
        }

        // Step 1: SDIOConnect(1)
        let response1 = try await client.sendOperation(.sonySDIOConnect, parameters: [1, 0, 0])
        guard isAcceptableResponse(response1.responseCode) else {
            Log.ptp.error("Sony: Auth step 1 failed with code: \(response1.responseCode)")
            throw PtpIpError.sonyAuthFailed
        }
        Log.ptp.debug("Sony: Auth step 1 complete (response: \(response1.responseCode))")

        // Step 2: SDIOConnect(2)
        let response2 = try await client.sendOperation(.sonySDIOConnect, parameters: [2, 0, 0])
        guard isAcceptableResponse(response2.responseCode) else {
            Log.ptp.error("Sony: Auth step 2 failed with code: \(response2.responseCode)")
            throw PtpIpError.sonyAuthFailed
        }
        Log.ptp.debug("Sony: Auth step 2 complete (response: \(response2.responseCode))")

        // Step 3: Get extended device info (optional, some cameras don't support it)
        do {
            let response = try await client.sendOperation(.sonyGetExtDeviceInfo, parameters: [])
            Log.ptp.debug("Sony: Got extended device info (response: \(response.responseCode))")
        } catch {
            Log.ptp.debug("Sony: Extended device info not available: \(error)")
        }

        // Step 4: SDIOConnect(3) - final auth step
        let response3 = try await client.sendOperation(.sonySDIOConnect, parameters: [3, 0, 0])
        guard isAcceptableResponse(response3.responseCode) else {
            Log.ptp.error("Sony: Auth step 3 failed with code: \(response3.responseCode)")
            throw PtpIpError.sonyAuthFailed
        }
        Log.ptp.debug("Sony: Auth step 3 complete (response: \(response3.responseCode))")

        Log.ptp.info("Sony: Authentication successful")
    }

    // MARK: - Device Properties

    func getAllDeviceProperties() async throws -> Data? {
        Log.ptp.debug("Sony: Getting all device properties...")

        // This operation returns a large data payload
        let response = try await client.sendOperation(.sonyGetAllDevicePropData)

        if response.responseCode == .ok {
            // TODO: Receive and parse data packet
            Log.ptp.debug("Sony: Device properties request acknowledged")
            return nil
        }

        return nil
    }

    // MARK: - Camera Control

    /// Sony control property codes
    private enum ControlProperty: UInt32, CustomStringConvertible {
        case autofocus = 0xD2C1
        case capture = 0xD2C2
        case aeLock = 0xD2C5
        case movieRecord = 0xD2C8

        var description: String {
            switch self {
            case .autofocus: return "Autofocus"
            case .capture: return "Capture"
            case .aeLock: return "AE Lock"
            case .movieRecord: return "Movie Record"
            }
        }
    }

    /// Take a photo
    func capturePhoto() async throws {
        Log.wifi.info("Sony: Capturing photo...")

        // Half-press (focus) then full press (capture)
        try await setControlValue(.capture, value: 1)  // Half press - AF
        try await Task.sleep(nanoseconds: 100_000_000)  // Brief delay
        try await setControlValue(.capture, value: 2)  // Full press - capture
        try await Task.sleep(nanoseconds: 100_000_000)
        try await setControlValue(.capture, value: 0)  // Release
    }

    /// Trigger autofocus
    func autofocus() async throws {
        Log.wifi.info("Sony: Triggering autofocus...")
        try await setControlValue(.autofocus, value: 2)  // AF-On
        try await Task.sleep(nanoseconds: 500_000_000)   // Hold for 500ms
        try await setControlValue(.autofocus, value: 1)  // AF-Off
    }

    /// Start or stop video recording
    func toggleRecording() async throws {
        Log.wifi.info("Sony: Toggling recording...")
        try await setControlValue(.movieRecord, value: 2)  // Toggle
        try await Task.sleep(nanoseconds: 100_000_000)
        try await setControlValue(.movieRecord, value: 1)  // Release
    }

    /// Set a control property value
    private func setControlValue(_ property: ControlProperty, value: UInt16) async throws {
        // Build the data payload - Sony uses little-endian UInt16
        var data = Data()
        data.append(contentsOf: withUnsafeBytes(of: value.littleEndian) { Array($0) })

        let response = try await client.sendOperationWithData(
            .sonySetControlDeviceA,
            data: data,
            parameters: [property.rawValue]
        )

        if response.responseCode != .ok && response.responseCode != .undefined {
            Log.wifi.error("Sony: Control \(property) failed: \(response.responseCode)")
        }
    }

    /// Legacy capture method
    func initiateCapture() async throws {
        try await capturePhoto()
    }

    // MARK: - Live View
    //
    // Implementation based on Sony Camera Remote Command documentation:
    // - Use standard PTP GetObject (0x1009) with ObjectHandle 0xFFFFC002
    // - LiveView Dataset format: [4-byte offset][4-byte size][reserved][JPEG data]
    // - Max 30 fps (don't poll more than once per 33ms)
    // - Access_Denied (0x200F) means retry for next frame
    //
    // Device property 0xD221 (Live View Status):
    // - 0x01 = Enabled (can fetch live view)
    // - 0x00 = Disabled (wait until enabled)

    /// Magic object handle for live view frames
    private static let liveViewObjectHandle: UInt32 = 0xFFFFC002

    private var liveViewTask: Task<Void, Never>?

    /// Check if live view is available on the camera
    func isLiveViewEnabled() async throws -> Bool {
        // Get Live View Status property (0xD221)
        let response = try await client.sendOperationWithDataResponse(
            .getDevicePropValue,
            parameters: [0xD221]
        )

        if let data = response.data, !data.isEmpty {
            // Property value is typically a single byte or UInt16
            let status = data[0]
            Log.ptp.debug("Sony: Live View Status = \(status) (\(status == 0x01 ? "Enabled" : "Disabled"))")
            return status == 0x01
        }

        // If we can't read the property, assume enabled and let GetObject fail if not
        Log.ptp.debug("Sony: Could not read Live View Status, assuming enabled")
        return true
    }

    /// Start live view streaming using PTP GetObject polling
    func startLiveView() async throws -> AsyncStream<Data> {
        Log.wifi.info("Sony: Starting live view...")

        // Skip property check - go straight to polling
        // Some cameras don't respond to GetDevicePropValue for 0xD221

        return AsyncStream { continuation in
            self.liveViewTask = Task {
                await self.pollLiveViewFrames(continuation: continuation)
            }
        }
    }

    /// Poll for live view frames using GetObject with magic handle 0xFFFFC002
    private func pollLiveViewFrames(continuation: AsyncStream<Data>.Continuation) async {
        Log.ptp.debug("Sony: Starting PTP live view polling (handle=0xFFFFC002)...")

        var frameCount = 0
        var consecutiveErrors = 0
        let maxConsecutiveErrors = 50

        // Minimum interval between requests (33ms = ~30fps max)
        let minInterval: UInt64 = 33_000_000

        while !Task.isCancelled && consecutiveErrors < maxConsecutiveErrors {
            let frameStart = DispatchTime.now()

            do {
                // Use standard PTP GetObject with live view handle
                let response = try await client.sendOperationWithDataResponse(
                    .getObject,
                    parameters: [Self.liveViewObjectHandle]
                )

                // Check response code
                if response.response.responseCode == .accessDenied {
                    // Frame not ready yet, just retry
                    consecutiveErrors += 1
                    try await Task.sleep(nanoseconds: 10_000_000) // 10ms backoff
                    continue
                }

                if response.response.responseCode == .invalidObjectHandle {
                    // Live view not available
                    Log.ptp.debug("Sony: Live view not available (invalid handle)")
                    consecutiveErrors += 1
                    try await Task.sleep(nanoseconds: 100_000_000) // 100ms backoff
                    continue
                }

                if response.response.responseCode != .ok {
                    Log.ptp.error("Sony: GetObject error: \(response.response.responseCode)")
                    consecutiveErrors += 1
                    try await Task.sleep(nanoseconds: 50_000_000)
                    continue
                }

                // Parse LiveView Dataset
                if let data = response.data {
                    if let jpegData = parseLiveViewDataset(data) {
                        frameCount += 1
                        consecutiveErrors = 0

                        if frameCount == 1 || frameCount % 30 == 0 {
                            Log.wifi.debug("Sony: Live view frame \(frameCount) (\(jpegData.count) bytes)")
                        }

                        continuation.yield(jpegData)
                    } else {
                        Log.ptp.debug("Sony: Failed to parse LiveView dataset")
                        consecutiveErrors += 1
                    }
                } else {
                    Log.ptp.debug("Sony: No data in response")
                    consecutiveErrors += 1
                }

                // Respect 30fps limit
                let elapsed = DispatchTime.now().uptimeNanoseconds - frameStart.uptimeNanoseconds
                if elapsed < minInterval {
                    try await Task.sleep(nanoseconds: minInterval - elapsed)
                }

            } catch {
                Log.wifi.error("Sony: Live view error: \(error)")
                consecutiveErrors += 1
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }

        if consecutiveErrors >= maxConsecutiveErrors {
            Log.wifi.error("Sony: Live view stopped - too many consecutive errors")
        }

        Log.wifi.info("Sony: Live view ended after \(frameCount) frames")
        continuation.finish()
    }

    /// Parse Sony's LiveView Dataset format
    /// Format: [4-byte offset to JPEG][4-byte JPEG size][reserved bytes][JPEG data]
    private func parseLiveViewDataset(_ data: Data) -> Data? {
        guard data.count >= 8 else {
            Log.ptp.debug("Sony: LiveView data too small (\(data.count) bytes)")
            return nil
        }

        // Read offset to live view image (bytes 0-3, little-endian)
        let offset = UInt32(data[0]) | (UInt32(data[1]) << 8) | (UInt32(data[2]) << 16) | (UInt32(data[3]) << 24)

        // Read live view image size (bytes 4-7, little-endian)
        let size = UInt32(data[4]) | (UInt32(data[5]) << 8) | (UInt32(data[6]) << 16) | (UInt32(data[7]) << 24)

        // Validate
        if size == 0 {
            // Size is zero means frame not ready (will get Access_Denied in response)
            return nil
        }

        let jpegStart = Int(offset)
        let jpegEnd = jpegStart + Int(size)

        guard jpegStart >= 8, jpegEnd <= data.count else {
            Log.ptp.debug("Sony: Invalid LiveView dataset (offset=\(offset), size=\(size), total=\(data.count))")
            return nil
        }

        let jpegData = data.subdata(in: jpegStart..<jpegEnd)

        // Verify it looks like JPEG (starts with FFD8)
        if jpegData.count >= 2 && jpegData[0] == 0xFF && jpegData[1] == 0xD8 {
            return jpegData
        }

        Log.ptp.debug("Sony: LiveView data doesn't start with JPEG marker")
        return nil
    }

    func stopLiveView() async throws {
        Log.wifi.info("Sony: Stopping live view...")
        liveViewTask?.cancel()
        liveViewTask = nil
    }
}

// MARK: - Device Info

struct SonyDeviceInfo {
    let manufacturer: String
    let model: String
    let serialNumber: String
    let firmwareVersion: String
}

