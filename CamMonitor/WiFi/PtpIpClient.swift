import Foundation
import Network

/// Low-level PTP-IP TCP client for communicating with cameras
class PtpIpClient {
    private var connection: NWConnection?
    private var eventConnection: NWConnection?
    private let queue = DispatchQueue(label: "com.cammonitor.ptpip")

    private(set) var isConnected = false
    private(set) var sessionID: UInt32 = 0
    private var transactionID: UInt32 = 0
    private let guid = UUID()

    var onDisconnected: (() -> Void)?
    var onEvent: ((PtpIpPacket) -> Void)?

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
                guard !hasResumed else { return }

                switch state {
                case .ready:
                    print("PTP-IP: Connected to \(host):\(port)")
                    self?.isConnected = true
                    hasResumed = true
                    continuation.resume()
                case .failed(let error):
                    print("PTP-IP: Connection failed: \(error)")
                    self?.isConnected = false
                    hasResumed = true
                    continuation.resume(throwing: error)
                case .cancelled:
                    print("PTP-IP: Connection cancelled")
                    self?.isConnected = false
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
        print("PTP-IP TX: \(packet.packetType) (\(data.count) bytes)")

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

        // First read the header (8 bytes) to get the length
        let headerData = try await receiveData(connection: connection, length: 8)

        // Read UInt32 byte-by-byte to avoid alignment issues
        let packetLength = UInt32(headerData[0]) | (UInt32(headerData[1]) << 8) | (UInt32(headerData[2]) << 16) | (UInt32(headerData[3]) << 24)

        // Read remaining payload if any
        var fullData = headerData
        if packetLength > 8 {
            let remainingLength = Int(packetLength) - 8
            let payloadData = try await receiveData(connection: connection, length: remainingLength)
            fullData.append(payloadData)
        }

        guard let packet = PtpIpPacket.deserialize(from: fullData) else {
            throw PtpIpError.invalidPacket
        }

        print("PTP-IP RX: \(packet.packetType) (\(fullData.count) bytes)")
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
        // Step 1: Send Init Command Request
        let initRequest = PtpIpInitCommandRequest(guid: guid, friendlyName: friendlyName)
        try await sendPacket(initRequest.toPacket())

        // Step 2: Receive Init Command Ack
        let initAck = try await receivePacket()
        guard initAck.packetType == .initCommandAck else {
            if initAck.packetType == .initFail {
                throw PtpIpError.initFailed
            }
            throw PtpIpError.unexpectedPacket(initAck.packetType)
        }

        // Parse session ID from ack (first 4 bytes of payload)
        if initAck.payload.count >= 4 {
            let data = initAck.payload
            sessionID = UInt32(data[0]) | (UInt32(data[1]) << 8) | (UInt32(data[2]) << 16) | (UInt32(data[3]) << 24)
            print("PTP-IP: Session ID = \(sessionID)")
        }

        print("PTP-IP: Command handshake complete")

        // Step 3: Establish event connection
        try await establishEventConnection(host: host, port: port)
    }

    private func establishEventConnection(host: String, port: UInt16) async throws {
        let endpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port)!
        )

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true

        eventConnection = NWConnection(to: endpoint, using: parameters)

        // Wait for event connection to be ready
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var hasResumed = false

            eventConnection?.stateUpdateHandler = { state in
                guard !hasResumed else { return }

                switch state {
                case .ready:
                    print("PTP-IP: Event connection established")
                    hasResumed = true
                    continuation.resume()
                case .failed(let error):
                    print("PTP-IP: Event connection failed: \(error)")
                    hasResumed = true
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            eventConnection?.start(queue: queue)
        }

        // Send Init Event Request with session ID
        try await sendEventInitRequest()
    }

    private func sendEventInitRequest() async throws {
        guard let eventConnection = eventConnection else {
            throw PtpIpError.notConnected
        }

        // Build Init Event Request packet
        var payload = Data()
        payload.append(contentsOf: withUnsafeBytes(of: sessionID.littleEndian) { Array($0) })

        let packet = PtpIpPacket(packetType: .initEventRequest, payload: payload)
        let data = packet.serialize()

        print("PTP-IP TX (event): initEventRequest (\(data.count) bytes)")

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            eventConnection.send(content: data, completion: .contentProcessed { error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }

        // Receive Init Event Ack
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

        print("PTP-IP RX (event): initEventAck - Event channel ready")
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
        let request = PtpOperationRequest(
            operationCode: opCode,
            transactionID: nextTransactionID(),
            parameters: parameters
        )

        try await sendPacket(request.toPacket())

        // Receive response - may include data packets first
        var responsePacket = try await receivePacket()

        // Handle data phase if present
        if responsePacket.packetType == .startDataPacket {
            // Read total data length from startDataPacket payload
            var collectedData = Data()

            // Keep reading until we get endDataPacket
            while true {
                let packet = try await receivePacket()

                if packet.packetType == .dataPacket {
                    // Payload contains transaction ID (4 bytes) + actual data
                    if packet.payload.count > 4 {
                        collectedData.append(packet.payload.subdata(in: 4..<packet.payload.count))
                    }
                } else if packet.packetType == .endDataPacket {
                    // End of data, payload may have final chunk
                    if packet.payload.count > 4 {
                        collectedData.append(packet.payload.subdata(in: 4..<packet.payload.count))
                    }
                    break
                } else if packet.packetType == .operationResponse {
                    // Some cameras send response directly after startDataPacket
                    responsePacket = packet
                    break
                } else {
                    print("PTP-IP: Unexpected packet during data phase: \(packet.packetType)")
                    break
                }
            }

            // Now get the actual operation response
            if responsePacket.packetType != .operationResponse {
                responsePacket = try await receivePacket()
            }

            print("PTP-IP: Received \(collectedData.count) bytes of data")
        }

        guard let response = PtpOperationResponse.parse(from: responsePacket) else {
            throw PtpIpError.invalidResponse
        }

        if response.responseCode != .ok {
            print("PTP-IP: Operation \(opCode) returned \(response.responseCode)")
        }

        return response
    }

    /// Send an operation that includes data payload (e.g., setting a property value)
    func sendOperationWithData(_ opCode: PtpOperationCode, data: Data, parameters: [UInt32] = []) async throws -> PtpOperationResponse {
        let txnID = nextTransactionID()

        // Send operation request with dataPhaseInfo = 2 (data out from initiator)
        let request = PtpOperationRequest(
            operationCode: opCode,
            transactionID: txnID,
            parameters: parameters,
            dataPhaseInfo: 2
        )
        try await sendPacket(request.toPacket())

        // Send start data packet
        let totalLength = UInt64(data.count)
        var startPayload = Data()
        startPayload.append(contentsOf: withUnsafeBytes(of: txnID.littleEndian) { Array($0) })
        startPayload.append(contentsOf: withUnsafeBytes(of: totalLength.littleEndian) { Array($0) })
        let startPacket = PtpIpPacket(packetType: .startDataPacket, payload: startPayload)
        try await sendPacket(startPacket)

        // Send end data packet with actual data
        var endPayload = Data()
        endPayload.append(contentsOf: withUnsafeBytes(of: txnID.littleEndian) { Array($0) })
        endPayload.append(data)
        let endPacket = PtpIpPacket(packetType: .endDataPacket, payload: endPayload)
        try await sendPacket(endPacket)

        // Receive response
        let responsePacket = try await receivePacket()
        guard let response = PtpOperationResponse.parse(from: responsePacket) else {
            throw PtpIpError.invalidResponse
        }

        return response
    }

    /// Response that includes data
    struct OperationDataResponse {
        let response: PtpOperationResponse
        let data: Data?
    }

    /// Send an operation and return both the response and any data received
    func sendOperationWithDataResponse(_ opCode: PtpOperationCode, parameters: [UInt32] = []) async throws -> OperationDataResponse {
        let request = PtpOperationRequest(
            operationCode: opCode,
            transactionID: nextTransactionID(),
            parameters: parameters
        )

        try await sendPacket(request.toPacket())

        var responsePacket = try await receivePacket()
        var collectedData: Data? = nil

        // Handle data phase if present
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

    func openSession() async throws {
        let response = try await sendOperation(.openSession, parameters: [1])
        guard response.responseCode == .ok || response.responseCode == .sessionAlreadyOpen else {
            throw PtpIpError.operationFailed(response.responseCode)
        }
        print("PTP-IP: Session opened")
    }

    func closeSession() async throws {
        let _ = try await sendOperation(.closeSession)
        print("PTP-IP: Session closed")
    }
}

// MARK: - Errors

enum PtpIpError: Error, LocalizedError {
    case notConnected
    case invalidPacket
    case noData
    case initFailed
    case unexpectedPacket(PtpIpPacketType)
    case invalidResponse
    case operationFailed(PtpResponseCode)
    case sonyAuthFailed

    var errorDescription: String? {
        switch self {
        case .notConnected:
            return "Not connected to camera"
        case .invalidPacket:
            return "Invalid PTP-IP packet received"
        case .noData:
            return "No data received"
        case .initFailed:
            return "PTP-IP initialization failed"
        case .unexpectedPacket(let type):
            return "Unexpected packet type: \(type)"
        case .invalidResponse:
            return "Invalid operation response"
        case .operationFailed(let code):
            return "Operation failed with code: \(code)"
        case .sonyAuthFailed:
            return "Sony authentication failed"
        }
    }
}
