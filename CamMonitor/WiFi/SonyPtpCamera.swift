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
        print("Sony: Connecting to \(host):\(port)...")

        // TCP connection
        try await client.connect(to: host, port: port)

        // PTP-IP handshake
        try await client.performHandshake(friendlyName: "CamMonitor")

        // Open PTP session
        try await client.openSession()

        // Sony-specific authentication
        try await performSonyAuth()

        isAuthenticated = true
        print("Sony: Fully connected and authenticated")
    }

    func disconnect() async {
        if client.isConnected {
            do {
                try await client.closeSession()
            } catch {
                print("Sony: Error closing session: \(error)")
            }
        }
        client.disconnect()
        isAuthenticated = false
    }

    // MARK: - Sony Authentication

    /// Perform Sony's proprietary 3-step authentication
    private func performSonyAuth() async throws {
        print("Sony: Starting authentication sequence...")

        // Step 1: SDIOConnect(1)
        let response1 = try await client.sendOperation(.sonySDIOConnect, parameters: [1, 0, 0])
        guard response1.responseCode == .ok else {
            throw PtpIpError.sonyAuthFailed
        }
        print("Sony: Auth step 1 complete")

        // Step 2: SDIOConnect(2)
        let response2 = try await client.sendOperation(.sonySDIOConnect, parameters: [2, 0, 0])
        guard response2.responseCode == .ok else {
            throw PtpIpError.sonyAuthFailed
        }
        print("Sony: Auth step 2 complete")

        // Step 3: Get extended device info
        // This may return data, so we need to handle it
        do {
            let _ = try await client.sendOperation(.sonyGetExtDeviceInfo, parameters: [])
            print("Sony: Got extended device info")
        } catch {
            // Some cameras may not support this, continue anyway
            print("Sony: Extended device info not available: \(error)")
        }

        // Step 4: SDIOConnect(3) - final auth step
        let response3 = try await client.sendOperation(.sonySDIOConnect, parameters: [3, 0, 0])
        guard response3.responseCode == .ok else {
            throw PtpIpError.sonyAuthFailed
        }
        print("Sony: Auth step 3 complete")

        print("Sony: Authentication successful")
    }

    // MARK: - Device Properties

    func getAllDeviceProperties() async throws -> Data? {
        print("Sony: Getting all device properties...")

        // This operation returns a large data payload
        let response = try await client.sendOperation(.sonyGetAllDevicePropData)

        if response.responseCode == .ok {
            // TODO: Receive and parse data packet
            print("Sony: Device properties request acknowledged")
            return nil
        }

        return nil
    }

    // MARK: - Camera Control

    func initiateCapture() async throws {
        print("Sony: Initiating capture...")
        let response = try await client.sendOperation(.initiateCapture, parameters: [0, 0])
        if response.responseCode != .ok {
            print("Sony: Capture failed: \(response.responseCode)")
        }
    }

    // MARK: - Live View

    /// Start live view streaming
    /// Note: This is a placeholder - actual implementation requires discovering
    /// the live view protocol used by the specific camera model
    func startLiveView() async throws -> AsyncStream<Data> {
        print("Sony: Starting live view...")

        // TODO: Implement live view
        // This likely involves:
        // 1. Sending a specific operation code to start live view
        // 2. Opening a separate TCP connection for the stream
        // 3. Receiving JPEG frames in Sony's format

        // For now, return an empty stream
        return AsyncStream { continuation in
            continuation.finish()
        }
    }

    func stopLiveView() async throws {
        print("Sony: Stopping live view...")
        // TODO: Implement
    }
}

// MARK: - Device Info

struct SonyDeviceInfo {
    let manufacturer: String
    let model: String
    let serialNumber: String
    let firmwareVersion: String
}

// MARK: - Live View Frame

struct SonyLiveViewFrame {
    let jpegData: Data
    let timestamp: Date

    /// Parse a live view frame from Sony's stream format
    /// Format: [8-byte common header][128-byte payload header][JPEG data][padding]
    static func parse(from data: Data) -> SonyLiveViewFrame? {
        guard data.count > 136 else { return nil } // 8 + 128 minimum

        // Common header (8 bytes)
        // let startMarker = data[0]
        // let payloadType = data[1]

        // Payload header starts at offset 8
        let payloadHeader = data.subdata(in: 8..<136)

        // JPEG size is at bytes 4-7 of payload header (big-endian, 3 bytes)
        let jpegSize = Int(payloadHeader[4]) << 16 | Int(payloadHeader[5]) << 8 | Int(payloadHeader[6])

        // Padding size is at byte 7 of payload header
        // let paddingSize = Int(payloadHeader[7])

        // JPEG data starts at offset 136
        let jpegStart = 136
        let jpegEnd = jpegStart + jpegSize

        guard jpegEnd <= data.count else { return nil }

        let jpegData = data.subdata(in: jpegStart..<jpegEnd)

        return SonyLiveViewFrame(jpegData: jpegData, timestamp: Date())
    }
}
