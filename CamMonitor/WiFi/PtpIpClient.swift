import Foundation
import Network

/// Low-level PTP-IP TCP client for communicating with Sony cameras
final class PtpIpClient {
    private var connection: NWConnection?
    private var eventConnection: NWConnection?
    private let queue = DispatchQueue(label: "com.cammonitor.ptpip")

    private(set) var isConnected = false
    private(set) var sessionID: UInt32 = 0
    private var transactionID: UInt32 = 0
    private let guid = UUID()

    /// Serial operation lock to prevent concurrent PTP commands
    private let operationLock = AsyncLock()

    var onDisconnected: (() -> Void)?
    var onEvent: ((PtpEvent) -> Void)?

    private var eventListenerTask: Task<Void, Never>?
    private var isListeningForEvents = false

    // MARK: - Connection

    func connect(to host: String, port: UInt16 = 15740) async throws {
        let endpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port)!
        )

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true

        connection = NWConnection(to: endpoint, using: parameters)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var hasResumed = false

            connection?.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    guard !hasResumed else { return }
                    Log.ptp.debug("Connected to \(host):\(port)")
                    self?.isConnected = true
                    hasResumed = true
                    continuation.resume()
                case .failed(let error):
                    if !hasResumed {
                        Log.ptp.error("Connection failed: \(error.localizedDescription)")
                        self?.isConnected = false
                        hasResumed = true
                        continuation.resume(throwing: PtpIpError.connectionFailed(error.localizedDescription))
                    } else {
                        // Connection dropped after initial connect
                        Log.ptp.error("Connection lost: \(error.localizedDescription)")
                        self?.isConnected = false
                        self?.onDisconnected?()
                    }
                case .cancelled:
                    Log.ptp.debug("Connection cancelled")
                    self?.isConnected = false
                    if !hasResumed {
                        hasResumed = true
                        continuation.resume(throwing: PtpIpError.connectionFailed("Connection cancelled"))
                    }
                    self?.onDisconnected?()
                default:
                    break
                }
            }

            connection?.start(queue: queue)
        }
    }

    func disconnect() {
        connection?.cancel()
        eventConnection?.cancel()
        connection = nil
        eventConnection = nil
        isConnected = false
        sessionID = 0
        transactionID = 0
    }

    // MARK: - Packet I/O

    func sendPacket(_ packet: PtpIpPacket) async throws {
        guard let connection = connection else {
            throw PtpIpError.notConnected
        }

        let data = packet.serialize()

        return try await withCheckedThrowingContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    func receivePacket() async throws -> PtpIpPacket {
        guard let connection = connection else {
            throw PtpIpError.notConnected
        }

        let headerData = try await receiveData(connection: connection, length: 8)

        let packetLength = UInt32(headerData[0]) | (UInt32(headerData[1]) << 8) | (UInt32(headerData[2]) << 16) | (UInt32(headerData[3]) << 24)

        var fullData = headerData
        if packetLength > 8 {
            let remainingLength = Int(packetLength) - 8
            let payloadData = try await receiveData(connection: connection, length: remainingLength)
            fullData.append(payloadData)
        }

        guard let packet = PtpIpPacket.deserialize(from: fullData) else {
            throw PtpIpError.invalidPacket
        }

        return packet
    }

    private func receiveData(connection: NWConnection, length: Int) async throws -> Data {
        return try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { data, _, _, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else if let data = data {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: PtpIpError.noData)
                }
            }
        }
    }

    // MARK: - PTP-IP Handshake

    func performHandshake(friendlyName: String = "CamMonitor", host: String, port: UInt16 = 15740) async throws {
        let initRequest = PtpIpInitCommandRequest(guid: guid, friendlyName: friendlyName)
        try await sendPacket(initRequest.toPacket())

        let initAck = try await receivePacket()
        guard initAck.packetType == .initCommandAck else {
            if initAck.packetType == .initFail {
                throw PtpIpError.initFailed
            }
            throw PtpIpError.unexpectedPacket(initAck.packetType)
        }

        if initAck.payload.count >= 4 {
            let data = initAck.payload
            sessionID = UInt32(data[0]) | (UInt32(data[1]) << 8) | (UInt32(data[2]) << 16) | (UInt32(data[3]) << 24)
            Log.ptp.debug("Session ID: \(self.sessionID)")
        }

        try await establishEventConnection(host: host, port: port)
        Log.ptp.info("Handshake complete")
    }

    private func establishEventConnection(host: String, port: UInt16) async throws {
        let endpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port)!
        )

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true

        eventConnection = NWConnection(to: endpoint, using: parameters)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var hasResumed = false

            eventConnection?.stateUpdateHandler = { state in
                guard !hasResumed else { return }

                switch state {
                case .ready:
                    hasResumed = true
                    continuation.resume()
                case .failed(let error):
                    Log.ptp.error("Event connection failed: \(error.localizedDescription)")
                    hasResumed = true
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            eventConnection?.start(queue: queue)
        }

        try await sendEventInitRequest()
    }

    private func sendEventInitRequest() async throws {
        guard let eventConnection = eventConnection else {
            throw PtpIpError.notConnected
        }

        var payload = Data()
        payload.append(contentsOf: withUnsafeBytes(of: sessionID.littleEndian) { Array($0) })

        let packet = PtpIpPacket(packetType: .initEventRequest, payload: payload)
        let data = packet.serialize()

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            eventConnection.send(content: data, completion: .contentProcessed { error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }

        let ackData = try await receiveEventData(length: 8)
        let packetLength = ackData.withUnsafeBytes {
            $0.load(fromByteOffset: 0, as: UInt32.self).littleEndian
        }

        var fullData = ackData
        if packetLength > 8 {
            let remaining = try await receiveEventData(length: Int(packetLength) - 8)
            fullData.append(remaining)
        }

        guard let ackPacket = PtpIpPacket.deserialize(from: fullData),
              ackPacket.packetType == .initEventAck else {
            throw PtpIpError.initFailed
        }

        Log.ptp.debug("Event channel ready")
    }

    private func receiveEventData(length: Int) async throws -> Data {
        guard let eventConnection = eventConnection else {
            throw PtpIpError.notConnected
        }

        return try await withCheckedThrowingContinuation { continuation in
            eventConnection.receive(minimumIncompleteLength: length, maximumLength: length) { data, _, _, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else if let data = data {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: PtpIpError.noData)
                }
            }
        }
    }

    // MARK: - Operations

    func nextTransactionID() -> UInt32 {
        transactionID += 1
        return transactionID
    }

    func sendOperation(_ opCode: PtpOperationCode, parameters: [UInt32] = []) async throws -> PtpOperationResponse {
        try await operationLock.withLock {
            try await sendOperationUnlocked(opCode, parameters: parameters)
        }
    }

    private func sendOperationUnlocked(_ opCode: PtpOperationCode, parameters: [UInt32] = []) async throws -> PtpOperationResponse {
        let request = PtpOperationRequest(
            operationCode: opCode,
            transactionID: nextTransactionID(),
            parameters: parameters
        )

        try await sendPacket(request.toPacket())

        var responsePacket = try await receivePacket()

        if responsePacket.packetType == .startDataPacket {
            var collectedData = Data()

            while true {
                let packet = try await receivePacket()

                if packet.packetType == .dataPacket {
                    if packet.payload.count > 4 {
                        collectedData.append(packet.payload.subdata(in: 4..<packet.payload.count))
                    }
                } else if packet.packetType == .endDataPacket {
                    if packet.payload.count > 4 {
                        collectedData.append(packet.payload.subdata(in: 4..<packet.payload.count))
                    }
                    break
                } else if packet.packetType == .operationResponse {
                    responsePacket = packet
                    break
                } else {
                    Log.ptp.warning("Unexpected packet during data phase: \(String(describing: packet.packetType))")
                    break
                }
            }

            if responsePacket.packetType != .operationResponse {
                responsePacket = try await receivePacket()
            }
        }

        guard let response = PtpOperationResponse.parse(from: responsePacket) else {
            throw PtpIpError.invalidResponse
        }

        return response
    }

    func sendOperationWithData(_ opCode: PtpOperationCode, data: Data, parameters: [UInt32] = []) async throws -> PtpOperationResponse {
        try await operationLock.withLock {
            try await sendOperationWithDataUnlocked(opCode, data: data, parameters: parameters)
        }
    }

    private func sendOperationWithDataUnlocked(_ opCode: PtpOperationCode, data: Data, parameters: [UInt32] = []) async throws -> PtpOperationResponse {
        let txnID = nextTransactionID()

        let request = PtpOperationRequest(
            operationCode: opCode,
            transactionID: txnID,
            parameters: parameters,
            dataPhaseInfo: 2
        )
        try await sendPacket(request.toPacket())

        let totalLength = UInt64(data.count)
        var startPayload = Data()
        startPayload.append(contentsOf: withUnsafeBytes(of: txnID.littleEndian) { Array($0) })
        startPayload.append(contentsOf: withUnsafeBytes(of: totalLength.littleEndian) { Array($0) })
        let startPacket = PtpIpPacket(packetType: .startDataPacket, payload: startPayload)
        try await sendPacket(startPacket)

        var endPayload = Data()
        endPayload.append(contentsOf: withUnsafeBytes(of: txnID.littleEndian) { Array($0) })
        endPayload.append(data)
        let endPacket = PtpIpPacket(packetType: .endDataPacket, payload: endPayload)
        try await sendPacket(endPacket)

        let responsePacket = try await receivePacket()
        guard let response = PtpOperationResponse.parse(from: responsePacket) else {
            throw PtpIpError.invalidResponse
        }

        return response
    }

    struct OperationDataResponse {
        let response: PtpOperationResponse
        let data: Data?
    }

    func sendOperationWithDataResponse(_ opCode: PtpOperationCode, parameters: [UInt32] = []) async throws -> OperationDataResponse {
        try await operationLock.withLock {
            try await sendOperationWithDataResponseUnlocked(opCode, parameters: parameters)
        }
    }

    private func sendOperationWithDataResponseUnlocked(_ opCode: PtpOperationCode, parameters: [UInt32] = []) async throws -> OperationDataResponse {
        let request = PtpOperationRequest(
            operationCode: opCode,
            transactionID: nextTransactionID(),
            parameters: parameters
        )

        try await sendPacket(request.toPacket())

        var responsePacket = try await receivePacket()
        var collectedData: Data? = nil

        if responsePacket.packetType == .startDataPacket {
            var data = Data()

            while true {
                let packet = try await receivePacket()

                if packet.packetType == .dataPacket {
                    if packet.payload.count > 4 {
                        data.append(packet.payload.subdata(in: 4..<packet.payload.count))
                    }
                } else if packet.packetType == .endDataPacket {
                    if packet.payload.count > 4 {
                        data.append(packet.payload.subdata(in: 4..<packet.payload.count))
                    }
                    break
                } else if packet.packetType == .operationResponse {
                    responsePacket = packet
                    break
                } else {
                    break
                }
            }

            collectedData = data

            if responsePacket.packetType != .operationResponse {
                responsePacket = try await receivePacket()
            }
        }

        guard let response = PtpOperationResponse.parse(from: responsePacket) else {
            throw PtpIpError.invalidResponse
        }

        return OperationDataResponse(response: response, data: collectedData)
    }

    /// Open session using standard PTP OpenSession (0x1002)
    /// The SDIO_Connect sequence after this enables remote control
    func openSession() async throws {
        // Use standard OpenSession (0x1002) as shown in the Connect diagram
        let response = try await sendOperation(.openSession, parameters: [1])
        guard response.responseCode == .ok || response.responseCode == .sessionAlreadyOpen else {
            Log.ptp.error("OpenSession failed: \(response.responseCode)")
            throw PtpIpError.operationFailed(response.responseCode)
        }
        Log.ptp.info("Session opened")
    }

    func closeSession() async throws {
        let _ = try await sendOperation(.closeSession)
        Log.ptp.debug("Session closed")
    }

    // MARK: - Event Listening

    /// Start listening for events on the event connection
    /// Call this after handshake completes to receive property change notifications
    func startEventListener() {
        guard eventConnection != nil, !isListeningForEvents else {
            Log.ptp.debug("Event listener already running or no event connection")
            return
        }

        isListeningForEvents = true
        eventListenerTask = Task {
            await listenForEvents()
        }
        Log.ptp.info("Event listener started")
    }

    /// Stop listening for events
    func stopEventListener() {
        eventListenerTask?.cancel()
        eventListenerTask = nil
        isListeningForEvents = false
        Log.ptp.debug("Event listener stopped")
    }

    /// Main event listening loop - runs on background task
    private func listenForEvents() async {
        while !Task.isCancelled && isListeningForEvents {
            do {
                // Read event packet header (8 bytes)
                let headerData = try await receiveEventData(length: 8)

                // Parse packet length
                let packetLength = UInt32(headerData[0]) | (UInt32(headerData[1]) << 8) |
                                   (UInt32(headerData[2]) << 16) | (UInt32(headerData[3]) << 24)

                // Read remaining packet data if any
                var fullData = headerData
                if packetLength > 8 {
                    let remainingLength = Int(packetLength) - 8
                    let payloadData = try await receiveEventData(length: remainingLength)
                    fullData.append(payloadData)
                }

                // Parse the packet
                guard let packet = PtpIpPacket.deserialize(from: fullData) else {
                    Log.ptp.warning("Failed to parse event packet")
                    continue
                }

                // Handle event packet type
                if packet.packetType == .event {
                    if let event = PtpEvent.parse(from: packet) {
                        Log.ptp.debug("Received event: \(event.eventCode)")
                        onEvent?(event)
                    }
                } else {
                    Log.ptp.debug("Received non-event packet on event channel: \(packet.packetType)")
                }

            } catch {
                if Task.isCancelled { break }

                // Log the error but keep listening unless connection is closed
                Log.ptp.warning("Event listener error: \(error.localizedDescription)")

                // Brief delay before retry to avoid tight loop on persistent errors
                try? await Task.sleep(nanoseconds: 100_000_000) // 100ms
            }
        }

        isListeningForEvents = false
        Log.ptp.debug("Event listener loop ended")
    }
}

// MARK: - Errors

enum PtpIpError: Error, LocalizedError {
    case notConnected
    case connectionFailed(String)
    case invalidPacket
    case noData
    case initFailed
    case unexpectedPacket(PtpIpPacketType)
    case invalidResponse
    case operationFailed(PtpResponseCode)
    case sonyAuthFailed
    case timeout

    var errorDescription: String? {
        switch self {
        case .notConnected:
            return "Not connected to camera"
        case .connectionFailed(let detail):
            return "Connection failed: \(detail)"
        case .invalidPacket:
            return "Invalid response from camera"
        case .noData:
            return "No response from camera"
        case .initFailed:
            return "Failed to initialize camera connection"
        case .unexpectedPacket:
            return "Unexpected response from camera"
        case .invalidResponse:
            return "Invalid response from camera"
        case .operationFailed(let code):
            return "Camera operation failed (\(code))"
        case .sonyAuthFailed:
            return "Camera authentication failed"
        case .timeout:
            return "Connection timed out"
        }
    }
}

// MARK: - Async Lock

/// Simple async lock to serialize operations using an actor
actor AsyncLock {
    private var isLocked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private func acquireLock() async {
        if isLocked {
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }
        isLocked = true
    }

    private func releaseLock() {
        isLocked = false
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            isLocked = true
            next.resume()
        }
    }

    func withLock<T>(_ operation: () async throws -> T) async rethrows -> T {
        await acquireLock()
        do {
            let result = try await operation()
            releaseLock()
            return result
        } catch {
            releaseLock()
            throw error
        }
    }
}
