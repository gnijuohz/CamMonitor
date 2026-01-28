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

        // PTP-IP handshake (includes event connection)
        try await client.performHandshake(friendlyName: "CamMonitor", host: host, port: port)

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

        // Helper to check if response is acceptable (Sony may use non-standard codes)
        func isAcceptableResponse(_ code: PtpResponseCode) -> Bool {
            // Accept OK, undefined (0x2000), or session already open
            return code == .ok || code == .undefined || code == .sessionAlreadyOpen
        }

        // Step 1: SDIOConnect(1)
        let response1 = try await client.sendOperation(.sonySDIOConnect, parameters: [1, 0, 0])
        guard isAcceptableResponse(response1.responseCode) else {
            print("Sony: Auth step 1 failed with code: \(response1.responseCode)")
            throw PtpIpError.sonyAuthFailed
        }
        print("Sony: Auth step 1 complete (response: \(response1.responseCode))")

        // Step 2: SDIOConnect(2)
        let response2 = try await client.sendOperation(.sonySDIOConnect, parameters: [2, 0, 0])
        guard isAcceptableResponse(response2.responseCode) else {
            print("Sony: Auth step 2 failed with code: \(response2.responseCode)")
            throw PtpIpError.sonyAuthFailed
        }
        print("Sony: Auth step 2 complete (response: \(response2.responseCode))")

        // Step 3: Get extended device info (optional, some cameras don't support it)
        do {
            let response = try await client.sendOperation(.sonyGetExtDeviceInfo, parameters: [])
            print("Sony: Got extended device info (response: \(response.responseCode))")
        } catch {
            print("Sony: Extended device info not available: \(error)")
        }

        // Step 4: SDIOConnect(3) - final auth step
        let response3 = try await client.sendOperation(.sonySDIOConnect, parameters: [3, 0, 0])
        guard isAcceptableResponse(response3.responseCode) else {
            print("Sony: Auth step 3 failed with code: \(response3.responseCode)")
            throw PtpIpError.sonyAuthFailed
        }
        print("Sony: Auth step 3 complete (response: \(response3.responseCode))")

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
    //
    // STATUS: NOT WORKING - Needs reverse engineering
    //
    // Research findings (January 2026):
    // - Sony a6700 in "PC Remote" mode uses PTP-IP only, no HTTP streaming
    // - Older Sony cameras (pre-2020) used HTTP on port 8080 for live view
    // - Port 60152 responds but returns 404 for all known endpoints
    // - Port 8080 is not listening on a6700
    //
    // Known Sony PTP properties (from libgphoto2/gphoto research):
    // - 0xD221: Live View Status
    // - 0xD2C1: Autofocus
    // - 0xD2C2: Capture
    // - 0xD2C7: Still Image
    // - 0xD2C8: Movie
    //
    // To implement live view, need to either:
    // 1. Download Sony Camera Remote Command docs from:
    //    https://support.d-imaging.sony.co.jp/app/cameraremotecommand/en/index.html
    // 2. Packet capture Imaging Edge Desktop to reverse engineer the protocol
    //
    // References:
    // - https://github.com/frank26080115/alpha-fairy/blob/main/doc/Camera-Reverse-Engineering.md
    // - https://github.com/gphoto/libgphoto2/issues/978
    // - https://github.com/erik-smit/sony-camera-api (older HTTP-based API)

    private var liveViewTask: Task<Void, Never>?
    private var httpStreamTask: URLSessionDataTask?
    private let cameraHost: String = "192.168.122.1"

    /// Start live view streaming
    /// NOTE: Currently not working on a6700 - needs PTP-IP live view implementation
    func startLiveView() async throws -> AsyncStream<Data> {
        print("Sony: Starting live view (experimental - may not work on newer cameras)...")

        return AsyncStream { continuation in
            self.liveViewTask = Task {
                await self.streamLiveViewHTTP(continuation: continuation)
            }
        }
    }

    /// HTTP streaming approach - Sony cameras stream JPEG on port 8080
    private func streamLiveViewHTTP(continuation: AsyncStream<Data>.Continuation) async {
        print("Sony: Trying HTTP live view stream...")

        // Sony live view URLs - the exact format found in reverse engineering
        // Port 60152 with specific URL encoding for live view JPEG stream
        let liveViewURLs = [
            // Exact format from sony-camera-api research
            "http://\(cameraHost):60152/liveview.JPG?%211234%21http%2dget%3a%2a%3aimage%2fjpeg%3a%2a%21%21%21%21%21",
            // Simplified versions
            "http://\(cameraHost):60152/liveview.JPG",
            "http://\(cameraHost):60152/liveview",
            // Legacy HTTP API port
            "http://\(cameraHost):8080/liveview/liveviewstream"
        ]

        for urlString in liveViewURLs {
            guard let url = URL(string: urlString) else { continue }

            print("Sony: Trying \(urlString)...")

            do {
                let (bytes, response) = try await URLSession.shared.bytes(from: url)

                if let httpResponse = response as? HTTPURLResponse {
                    print("Sony: HTTP \(httpResponse.statusCode) from \(urlString)")

                    if httpResponse.statusCode == 200 {
                        print("Sony: Live view stream connected!")

                        // Read the stream - Sony sends multipart JPEG or raw JPEG stream
                        var buffer = Data()
                        var frameCount = 0

                        for try await byte in bytes {
                            buffer.append(byte)

                            // Look for JPEG markers
                            if buffer.count >= 2 {
                                // Check for JPEG end marker (FFD9)
                                if buffer[buffer.count - 2] == 0xFF && buffer[buffer.count - 1] == 0xD9 {
                                    // Found end of JPEG, look for start
                                    if let startIndex = findJPEGStart(in: buffer) {
                                        let jpegData = buffer.subdata(in: startIndex..<buffer.count)
                                        frameCount += 1

                                        if frameCount % 30 == 0 {
                                            print("Sony: HTTP stream frame \(frameCount)")
                                        }

                                        continuation.yield(jpegData)
                                        buffer.removeAll()
                                    }
                                }
                            }

                            // Prevent buffer from growing too large
                            if buffer.count > 5_000_000 {
                                print("Sony: Buffer overflow, resetting")
                                buffer.removeAll()
                            }

                            if Task.isCancelled {
                                break
                            }
                        }

                        print("Sony: HTTP stream ended after \(frameCount) frames")
                        continuation.finish()
                        return
                    }
                }
            } catch {
                print("Sony: HTTP stream error for \(urlString): \(error.localizedDescription)")
            }
        }

        print("Sony: No HTTP live view endpoints responded")

        // Fall back to PTP polling as last resort
        print("Sony: Falling back to PTP polling...")
        await pollLiveViewFramesPTP(continuation: continuation)
    }

    private func findJPEGStart(in data: Data) -> Int? {
        // Look for JPEG SOI marker (FFD8)
        for i in 0..<(data.count - 1) {
            if data[i] == 0xFF && data[i + 1] == 0xD8 {
                return i
            }
        }
        return nil
    }

    /// PTP polling fallback
    private func pollLiveViewFramesPTP(continuation: AsyncStream<Data>.Continuation) async {
        print("Sony: Starting PTP live view polling...")

        var frameCount = 0
        var emptyCount = 0

        while !Task.isCancelled && emptyCount < 100 {
            do {
                let response = try await client.sendOperationWithDataResponse(.sonyGetLiveViewData)

                if let data = response.data, data.count > 100 {
                    frameCount += 1
                    emptyCount = 0
                    continuation.yield(data)
                } else {
                    emptyCount += 1
                }

                try await Task.sleep(nanoseconds: 33_000_000)
            } catch {
                print("Sony: PTP polling error: \(error)")
                break
            }
        }

        print("Sony: PTP polling ended after \(frameCount) frames")
        continuation.finish()
    }

    func stopLiveView() async throws {
        print("Sony: Stopping live view...")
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
