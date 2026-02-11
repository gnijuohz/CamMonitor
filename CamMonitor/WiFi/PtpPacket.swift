import Foundation

// MARK: - PTP-IP Packet Types

enum PtpIpPacketType: UInt32, CustomStringConvertible {
    case initCommandRequest = 0x00000001
    case initCommandAck = 0x00000002
    case initEventRequest = 0x00000003
    case initEventAck = 0x00000004
    case initFail = 0x00000005
    case operationRequest = 0x00000006
    case operationResponse = 0x00000007
    case event = 0x00000008
    case startDataPacket = 0x00000009
    case dataPacket = 0x0000000A
    case cancelTransaction = 0x0000000B
    case endDataPacket = 0x0000000C
    case probeRequest = 0x0000000D
    case probeResponse = 0x0000000E

    var description: String {
        switch self {
        case .initCommandRequest: return "InitCommandRequest"
        case .initCommandAck: return "InitCommandAck"
        case .initEventRequest: return "InitEventRequest"
        case .initEventAck: return "InitEventAck"
        case .initFail: return "InitFail"
        case .operationRequest: return "OperationRequest"
        case .operationResponse: return "OperationResponse"
        case .event: return "Event"
        case .startDataPacket: return "StartDataPacket"
        case .dataPacket: return "DataPacket"
        case .cancelTransaction: return "CancelTransaction"
        case .endDataPacket: return "EndDataPacket"
        case .probeRequest: return "ProbeRequest"
        case .probeResponse: return "ProbeResponse"
        }
    }
}

// MARK: - PTP Operation Codes

enum PtpOperationCode: UInt16 {
    // Standard PTP operations
    case undefined = 0x1000
    case getDeviceInfo = 0x1001
    case openSession = 0x1002
    case closeSession = 0x1003
    case getStorageIDs = 0x1004
    case getStorageInfo = 0x1005
    case getNumObjects = 0x1006
    case getObjectHandles = 0x1007
    case getObjectInfo = 0x1008
    case getObject = 0x1009
    case getThumb = 0x100A
    case deleteObject = 0x100B
    case initiateCapture = 0x100E
    case getDevicePropDesc = 0x1014
    case getDevicePropValue = 0x1015
    case setDevicePropValue = 0x1016

    // Sony-specific operations
    case sonySDIOConnect = 0x9201
    case sonyGetExtDeviceInfo = 0x9202
    case sonyGetDevicePropDesc = 0x9203
    case sonyGetDevicePropValue = 0x9204
    case sonySetExtDevicePropValue = 0x9205  // Set a DevicePropValue for a device property
    case sonyGetControlDeviceDesc = 0x9206
    case sonyControlDevice = 0x9207  // SDIO_ControlDevice - for control codes like 0xD2C8
    case sonyGetAllDevicePropData = 0x9209
    case sonyGetAllExtDevicePropInfo = 0x920A  // SDIO_GetAllExtDevicePropInfo - get all properties
    case sonyOpenSession = 0x9210  // SDIO_OpenSession - Open Session with Function Mode
}

// MARK: - PTP Response Codes

enum PtpResponseCode: UInt16, CustomStringConvertible {
    case undefined = 0x2000
    case ok = 0x2001
    case generalError = 0x2002
    case sessionNotOpen = 0x2003
    case invalidTransactionID = 0x2004
    case operationNotSupported = 0x2005
    case parameterNotSupported = 0x2006
    case incompleteTransfer = 0x2007
    case invalidStorageID = 0x2008
    case invalidObjectHandle = 0x2009
    case devicePropNotSupported = 0x200A
    case invalidObjectFormatCode = 0x200B
    case storeFull = 0x200C
    case objectWriteProtected = 0x200D
    case storeReadOnly = 0x200E
    case accessDenied = 0x200F
    case noThumbnailPresent = 0x2010
    case selfTestFailed = 0x2011
    case partialDeletion = 0x2012
    case storeNotAvailable = 0x2013
    case specificationByFormatUnsupported = 0x2014
    case noValidObjectInfo = 0x2015
    case invalidCodeFormat = 0x2016
    case unknownVendorCode = 0x2017
    case captureAlreadyTerminated = 0x2018
    case deviceBusy = 0x2019
    case invalidParentObject = 0x201A
    case invalidDevicePropFormat = 0x201B
    case invalidDevicePropValue = 0x201C
    case invalidParameter = 0x201D
    case sessionAlreadyOpen = 0x201E
    case transactionCancelled = 0x201F
    case specificationOfDestinationUnsupported = 0x2020

    var description: String {
        switch self {
        case .ok: return "OK"
        case .generalError: return "General Error"
        case .sessionNotOpen: return "Session Not Open"
        case .operationNotSupported: return "Operation Not Supported"
        case .invalidObjectHandle: return "Invalid Object Handle"
        case .accessDenied: return "Access Denied"
        case .deviceBusy: return "Device Busy"
        case .sessionAlreadyOpen: return "Session Already Open"
        default: return "0x\(String(format: "%04X", rawValue))"
        }
    }
}

// MARK: - PTP-IP Packet Structure

struct PtpIpPacket {
    let length: UInt32
    let packetType: PtpIpPacketType
    let payload: Data

    init(packetType: PtpIpPacketType, payload: Data = Data()) {
        self.length = UInt32(8 + payload.count) // 4 bytes length + 4 bytes type + payload
        self.packetType = packetType
        self.payload = payload
    }

    func serialize() -> Data {
        var data = Data()
        data.append(contentsOf: withUnsafeBytes(of: length.littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: packetType.rawValue.littleEndian) { Array($0) })
        data.append(payload)
        return data
    }

    static func deserialize(from data: Data) -> PtpIpPacket? {
        guard data.count >= 8 else { return nil }

        // Read UInt32 values byte-by-byte to avoid alignment issues
        let length = UInt32(data[0]) | (UInt32(data[1]) << 8) | (UInt32(data[2]) << 16) | (UInt32(data[3]) << 24)
        let typeRaw = UInt32(data[4]) | (UInt32(data[5]) << 8) | (UInt32(data[6]) << 16) | (UInt32(data[7]) << 24)

        guard let packetType = PtpIpPacketType(rawValue: typeRaw) else { return nil }

        let payloadStart = 8
        let payloadEnd = min(Int(length), data.count)
        let payload = data.subdata(in: payloadStart..<payloadEnd)

        return PtpIpPacket(packetType: packetType, payload: payload)
    }
}

// MARK: - Init Command Request

struct PtpIpInitCommandRequest {
    let guid: UUID
    let friendlyName: String
    let protocolVersion: UInt32

    init(guid: UUID = UUID(), friendlyName: String = "CamMonitor", protocolVersion: UInt32 = 0x00010000) {
        self.guid = guid
        self.friendlyName = friendlyName
        self.protocolVersion = protocolVersion
    }

    func toPacket() -> PtpIpPacket {
        var payload = Data()

        // GUID (16 bytes)
        let guidBytes = withUnsafeBytes(of: guid.uuid) { Array($0) }
        payload.append(contentsOf: guidBytes)

        // Friendly name (null-terminated UTF-16LE string)
        let nameData = friendlyName.data(using: .utf16LittleEndian) ?? Data()
        payload.append(nameData)
        payload.append(contentsOf: [0x00, 0x00]) // null terminator

        // Protocol version (4 bytes)
        payload.append(contentsOf: withUnsafeBytes(of: protocolVersion.littleEndian) { Array($0) })

        return PtpIpPacket(packetType: .initCommandRequest, payload: payload)
    }
}

// MARK: - Operation Request

struct PtpOperationRequest {
    let dataPhaseInfo: UInt32
    let operationCode: PtpOperationCode
    let transactionID: UInt32
    let parameters: [UInt32]

    init(operationCode: PtpOperationCode, transactionID: UInt32, parameters: [UInt32] = [], dataPhaseInfo: UInt32 = 1) {
        self.dataPhaseInfo = dataPhaseInfo // 1 = no data, 2 = data out from initiator
        self.operationCode = operationCode
        self.transactionID = transactionID
        self.parameters = parameters
    }

    func toPacket() -> PtpIpPacket {
        var payload = Data()

        // Data phase info (4 bytes)
        payload.append(contentsOf: withUnsafeBytes(of: dataPhaseInfo.littleEndian) { Array($0) })

        // Operation code (2 bytes)
        payload.append(contentsOf: withUnsafeBytes(of: operationCode.rawValue.littleEndian) { Array($0) })

        // Transaction ID (4 bytes)
        payload.append(contentsOf: withUnsafeBytes(of: transactionID.littleEndian) { Array($0) })

        // Parameters (4 bytes each, up to 5)
        for param in parameters.prefix(5) {
            payload.append(contentsOf: withUnsafeBytes(of: param.littleEndian) { Array($0) })
        }

        return PtpIpPacket(packetType: .operationRequest, payload: payload)
    }
}

// MARK: - Operation Response

struct PtpOperationResponse {
    let responseCode: PtpResponseCode
    let transactionID: UInt32
    let parameters: [UInt32]

    static func parse(from packet: PtpIpPacket) -> PtpOperationResponse? {
        guard packet.packetType == .operationResponse,
              packet.payload.count >= 6 else { return nil }

        let data = packet.payload

        // Read UInt16 at offset 0 (little-endian)
        let responseCodeRaw = UInt16(data[0]) | (UInt16(data[1]) << 8)

        // Read UInt32 at offset 2 (little-endian)
        let transactionID = UInt32(data[2]) | (UInt32(data[3]) << 8) | (UInt32(data[4]) << 16) | (UInt32(data[5]) << 24)

        var parameters: [UInt32] = []
        var offset = 6
        while offset + 4 <= data.count {
            let param = UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8) | (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
            parameters.append(param)
            offset += 4
        }

        return PtpOperationResponse(
            responseCode: PtpResponseCode(rawValue: responseCodeRaw) ?? .undefined,
            transactionID: transactionID,
            parameters: parameters
        )
    }
}
