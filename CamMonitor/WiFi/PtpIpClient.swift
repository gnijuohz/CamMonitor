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

        return try await withCheckedThrowingContinuation { continuation in
            connection?.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    print("PTP-IP: Connected to \(host):\(port)")
                    self?.isConnected = true
                    continuation.resume()
                case .failed(let error):
                    print("PTP-IP: Connection failed: \(error)")
                    self?.isConnected = false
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

        let packetLength = headerData.withUnsafeBytes {
            $0.load(fromByteOffset: 0, as: UInt32.self).littleEndian
        }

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

    func performHandshake(friendlyName: String = "CamMonitor") async throws {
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
            sessionID = initAck.payload.withUnsafeBytes {
                $0.load(fromByteOffset: 0, as: UInt32.self).littleEndian
            }
            print("PTP-IP: Session ID = \(sessionID)")
        }

        print("PTP-IP: Handshake complete")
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

        // Receive response
        let responsePacket = try await receivePacket()

        guard let response = PtpOperationResponse.parse(from: responsePacket) else {
            throw PtpIpError.invalidResponse
        }

        if response.responseCode != .ok {
            print("PTP-IP: Operation \(opCode) returned \(response.responseCode)")
        }

        return response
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
