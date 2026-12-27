import Foundation

/// Camera shooting mode
enum CameraMode: String {
    case photo = "Photo"
    case movie = "Movie"
    case unknown = "Unknown"
}

// MARK: - Exposure Settings

/// A single camera setting with current value and allowed values
struct CameraSetting {
    let code: UInt16
    let current: UInt32
    let allowedValues: [UInt32]
    let isEnabled: Bool

    /// Display string for the current value
    var displayString: String {
        return CameraSetting.formatValue(current, forProperty: code)
    }

    /// Get index of current value in allowed values
    var currentIndex: Int? {
        allowedValues.firstIndex(of: current)
    }

    /// Format a raw value for display based on property type
    static func formatValue(_ value: UInt32, forProperty code: UInt16) -> String {
        switch code {
        case 0xD20D, 0xD016, 0xD017: // Shutter Speed variants
            return formatShutterSpeed(value)
        case 0x5007, 0xD20F: // F-Number / Aperture
            return formatAperture(value)
        case 0xD023, 0xD21E, 0x500F: // ISO Sensitivity / Current Sensitivity / Standard PTP Exposure Index
            return formatISO(value)
        case 0x5005: // White Balance
            return formatWhiteBalance(value)
        case 0x5010: // Exposure Compensation
            return formatExposureComp(value)
        default:
            return "\(value)"
        }
    }

    private static func formatShutterSpeed(_ value: UInt32) -> String {
        // Sony encodes shutter as: value / 65536 gives the denominator for 1/x
        // Or for long exposures, direct value in some encoding
        if value == 0 { return "--" }

        // Common Sony encoding: high word is numerator hint, low word is value
        let lowWord = value & 0xFFFF
        let highWord = (value >> 16) & 0xFFFF

        if highWord == 1 && lowWord > 0 {
            // Format as 1/x
            return "1/\(lowWord)"
        } else if lowWord > 0 && lowWord <= 30 {
            // Whole seconds
            return "\(lowWord)\""
        } else {
            // Fallback: try to interpret as 1/x
            if value >= 100 {
                return "1/\(value)"
            }
            return "\(value)"
        }
    }

    private static func formatAperture(_ value: UInt32) -> String {
        // Sony encodes F-number × 100 (e.g., F2.8 = 280)
        if value == 0 { return "--" }
        let fNumber = Double(value) / 100.0
        if fNumber == floor(fNumber) {
            return "F\(Int(fNumber))"
        }
        return String(format: "F%.1f", fNumber)
    }

    private static func formatISO(_ value: UInt32) -> String {
        // Sony 0xD023 ISO Current Sensitivity
        // Value is stored directly: 0x190 = 400, 0x64 = 100, etc.
        // Returns 0 when in Auto ISO mode
        if value == 0 || value == 0xFFFFFFFF {
            return "AUTO"
        }
        return "\(value)"
    }

    private static func formatWhiteBalance(_ value: UInt32) -> String {
        switch value {
        case 0x0001: return "Manual"
        case 0x0002: return "AWB"
        case 0x0004: return "Daylight"
        case 0x0005: return "Fluorescent"
        case 0x0006: return "Tungsten"
        case 0x0007: return "Flash"
        case 0x8001: return "Cloudy"
        case 0x8002: return "AWB"       // Auto variant
        case 0x8003: return "AWB"       // Auto variant (seen in logs)
        case 0x8010: return "Shade"
        case 0x8011: return "C.Temp"
        case 0x8012: return "Custom1"
        case 0x8013: return "Custom2"
        case 0x8014: return "Custom3"
        case 0x8030: return "Underwater"
        default:
            // Check if it's in the auto range (0x8000+)
            if value >= 0x8000 && value <= 0x800F {
                return "AWB"
            }
            return "WB\(value)"
        }
    }

    private static func formatExposureComp(_ value: UInt32) -> String {
        // Sony uses values centered around 5000 (5000 = 0 EV)
        // Each 1000 = 1 EV, so 4700 = -0.3 EV, 5300 = +0.3 EV
        // But also supports direct milli-EV format

        if value == 0 { return "±0" }

        // Check if it's the 5000-centered format (values typically 3000-7000)
        if value >= 2000 && value <= 8000 {
            let ev = (Double(value) - 5000.0) / 1000.0
            if abs(ev) < 0.01 { return "±0" }
            if ev > 0 {
                return String(format: "+%.1f", ev)
            }
            return String(format: "%.1f", ev)
        }

        // Otherwise treat as signed milli-EV
        let signed = Int32(bitPattern: value)
        let ev = Double(signed) / 1000.0
        if abs(ev) < 0.01 { return "±0" }
        if ev > 0 {
            return String(format: "+%.1f", ev)
        }
        return String(format: "%.1f", ev)
    }
}

/// Collection of current exposure-related settings
struct ExposureSettings {
    var shutterSpeed: CameraSetting?
    var aperture: CameraSetting?
    var iso: CameraSetting?
    var whiteBalance: CameraSetting?
    var exposureComp: CameraSetting?
}

/// Sony-specific PTP-IP camera implementation
class SonyPtpCamera {
    private let client: PtpIpClient
    private(set) var isAuthenticated = false
    private(set) var deviceInfo: SonyDeviceInfo?
    private(set) var currentMode: CameraMode = .unknown
    private(set) var exposureSettings: ExposureSettings?

    var onDisconnected: (() -> Void)? {
        get { client.onDisconnected }
        set { client.onDisconnected = newValue }
    }

    /// Called when camera mode changes (Photo <-> Movie)
    var onModeChanged: ((CameraMode) -> Void)?

    /// Called when exposure settings change
    var onExposureSettingsChanged: ((ExposureSettings) -> Void)?

    init() {
        self.client = PtpIpClient()
        setupEventHandler()
    }

    /// Set up handler for PTP events from the camera
    private func setupEventHandler() {
        client.onEvent = { [weak self] event in
            guard let self = self else { return }

            Log.ptp.debug("Event received: \(event.eventCode)")

            // Check if this event might affect camera mode or settings
            if event.isPropertyChange {
                Log.ptp.debug("Property change event - refreshing")
                Task {
                    // Capture old mode BEFORE queryMode() updates it
                    let oldMode = self.currentMode
                    let newMode = await self.queryMode()
                    if newMode != oldMode {
                        Log.ptp.info("Mode changed: \(oldMode.rawValue) -> \(newMode.rawValue)")
                        await MainActor.run {
                            self.onModeChanged?(newMode)
                        }
                    }

                    // Also refresh exposure settings
                    if let settings = await self.queryExposureSettings() {
                        await MainActor.run {
                            self.onExposureSettingsChanged?(settings)
                        }
                    }
                }
            }
        }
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

        // Start event listener for property changes (mode dial, etc.)
        client.startEventListener()
    }

    func disconnect() async {
        // Stop event listener first
        client.stopEventListener()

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
        // Helper to check if response is acceptable (Sony may use non-standard codes)
        func isAcceptableResponse(_ code: PtpResponseCode) -> Bool {
            return code == .ok || code == .undefined || code == .sessionAlreadyOpen
        }

        // Step 1: SDIOConnect(1)
        let response1 = try await client.sendOperation(.sonySDIOConnect, parameters: [1, 0, 0])
        guard isAcceptableResponse(response1.responseCode) else {
            throw PtpIpError.sonyAuthFailed
        }

        // Step 2: SDIOConnect(2)
        let response2 = try await client.sendOperation(.sonySDIOConnect, parameters: [2, 0, 0])
        guard isAcceptableResponse(response2.responseCode) else {
            throw PtpIpError.sonyAuthFailed
        }

        // Step 3: Get extended device info with InitiatorVersion=0x012C (300)
        _ = try? await client.sendOperation(.sonyGetExtDeviceInfo, parameters: [0x012C])

        // Step 4: SDIOConnect(3) - final auth step
        let response3 = try await client.sendOperation(.sonySDIOConnect, parameters: [3, 0, 0])
        guard isAcceptableResponse(response3.responseCode) else {
            throw PtpIpError.sonyAuthFailed
        }
    }

    // MARK: - Device Properties

    /// Sony device property codes
    private enum DeviceProperty: UInt32 {
        case exposureProgramMode = 0xD20A    // P/A/S/M etc - values >= 0x8000 indicate movie mode
        case stillCaptureMode = 0x5013       // Standard PTP
        case focusMode = 0xD20C
    }

    /// Get all device properties using SDIO_GetAllExtDevicePropInfo (0x9209)
    /// Parameter 1: 0 = get all data, 1 = get only difference
    /// Parameter 2: Device Property Option flag
    func getAllExtDevicePropInfo() async throws -> Data? {
        Log.ptp.info("Calling SDIO_GetAllExtDevicePropInfo (0x9209)...")

        let response = try await client.sendOperationWithDataResponse(
            .sonyGetAllDevicePropData,
            parameters: [0, 0]  // Get all data, no extended option
        )

        Log.ptp.info("Response: \(response.response.responseCode), data: \(response.data?.count ?? 0) bytes")

        if response.response.responseCode == .ok, let data = response.data, data.count > 0 {
            return data
        }

        return nil
    }

    /// Parse SDIDevicePropInfo Dataset Array to find a specific property's current value
    /// Returns the current value bytes for the given property code, or nil if not found
    func findPropertyValue(in data: Data, propertyCode: UInt16) -> Data? {
        guard data.count >= 8 else { return nil }

        // First 8 bytes: Num of Elements (UINT64, little-endian)
        var offset = 8

        while offset + 6 < data.count {
            // Device Property Code (2 bytes)
            let propCode = UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
            offset += 2

            // DataType (2 bytes)
            let dataType = UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
            offset += 2

            // GetSet (1 byte)
            offset += 1

            // IsEnabled (1 byte)
            let isEnabled = data[offset]
            offset += 1

            // Determine value size based on DataType
            let valueSize = getValueSize(dataType: dataType)

            // Factory Default Value (variable)
            guard offset + valueSize <= data.count else { break }
            offset += valueSize

            // Current Value (variable)
            guard offset + valueSize <= data.count else { break }
            let currentValueStart = offset
            offset += valueSize

            // Form Flag (1 byte)
            guard offset < data.count else { break }
            let formFlag = data[offset]
            offset += 1

            // Skip enum values if FormFlag == 0x02 (Enumeration)
            if formFlag == 0x02 {
                // Skip enum data - this is complex, just skip ahead
                guard offset + 2 <= data.count else { break }
                let numEnums = UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
                offset += 2 + Int(numEnums) * valueSize
            }

            // Check if this is the property we want
            if propCode == propertyCode && isEnabled == 0x01 {
                return data.subdata(in: currentValueStart..<(currentValueStart + valueSize))
            }
        }

        return nil
    }

    /// Get value size based on PTP DataType
    /// Returns -1 for string types (0xFFFF) which need special handling
    private func getValueSize(dataType: UInt16) -> Int {
        switch dataType {
        case 0x0001: return 1  // INT8
        case 0x0002: return 1  // UINT8
        case 0x0003: return 2  // INT16
        case 0x0004: return 2  // UINT16
        case 0x0005: return 4  // INT32
        case 0x0006: return 4  // UINT32
        case 0x0007: return 8  // INT64
        case 0x0008: return 8  // UINT64
        case 0xFFFF: return -1 // String type - variable length
        default: return 4      // Default to 4 bytes
        }
    }

    /// Read a PTP string from data at offset, returns the string length in bytes
    private func readPtpStringLength(from data: Data, at offset: Int) -> Int {
        guard offset < data.count else { return 0 }
        // PTP strings: first byte is character count, followed by UTF-16 characters (2 bytes each)
        let charCount = Int(data[offset])
        return 1 + charCount * 2  // 1 byte for length + characters
    }

    /// Scan raw data for a property code, verifying it looks like a real property structure
    /// Returns the IsEnabled value (0=disabled, 1=enabled, 2=display only) or -1 if not found
    private func scanForPropertyCodeEnabled(_ data: Data, code: UInt16) -> Int {
        let lowByte = UInt8(code & 0xFF)
        let highByte = UInt8((code >> 8) & 0xFF)

        // Need at least 8 bytes after the code for a valid property structure
        for i in 0..<(data.count - 9) {
            if data[i] == lowByte && data[i + 1] == highByte {
                // Check if this looks like a property structure:
                // Bytes 2-3: DataType (should be 0x0001-0x0008 for standard types)
                let dataType = UInt16(data[i + 2]) | (UInt16(data[i + 3]) << 8)
                let isValidDataType = dataType >= 0x0001 && dataType <= 0x0008

                // Byte 4: GetSet (should be 0x00 or 0x01)
                let getSet = data[i + 4]
                let isValidGetSet = getSet <= 0x01

                // Byte 5: IsEnabled (should be 0x00, 0x01, or 0x02)
                let isEnabled = data[i + 5]
                let isValidEnabled = isEnabled <= 0x02

                if isValidDataType && isValidGetSet && isValidEnabled {
                    Log.ptp.info("Found 0x\(String(format: "%04X", code)) at offset \(i): enabled=\(isEnabled)")
                    return Int(isEnabled)
                }
            }
        }
        return -1  // Not found
    }

    /// Query the camera's current mode (Photo vs Movie)
    /// Uses SDIO_GetAllExtDevicePropInfo to get all properties and parses them properly
    func queryMode() async -> CameraMode {
        do {
            guard let propData = try await getAllExtDevicePropInfo() else {
                currentMode = .unknown
                return .unknown
            }

            // Parse the property data to extract actual property codes and values
            let properties = parsePropertyCodes(propData)

            // Log first few property codes for debugging
            let firstCodes = properties.prefix(10).map { String(format: "0x%04X", $0.code) }.joined(separator: ", ")
            Log.ptp.info("First property codes: \(firstCodes)")

            // Method 1: Check for Exposure Program Mode (0xD20A)
            // Values >= 0x8000 typically indicate movie mode
            if let exposureMode = properties.first(where: { $0.code == 0xD20A }) {
                Log.ptp.info("ExposureProgramMode(0xD20A) value: 0x\(String(format: "%08X", exposureMode.value))")
                if exposureMode.value >= 0x8000 {
                    currentMode = .movie
                    return .movie
                } else if exposureMode.value > 0 {
                    currentMode = .photo
                    return .photo
                }
            }

            // Method 1b: Check for Still Capture Mode (0x5013) and Movie Recording State (0xD21D)
            // The one with isEnabled=1 indicates the current mode
            let stillMode = properties.first(where: { $0.code == 0x5013 })
            let movieState = properties.first(where: { $0.code == 0xD21D })

            if let still = stillMode {
                Log.ptp.info("StillCaptureMode(0x5013): enabled=\(still.isEnabled), value=0x\(String(format: "%08X", still.value))")
            }
            if let movie = movieState {
                Log.ptp.info("MovieRecordingState(0xD21D): enabled=\(movie.isEnabled), value=0x\(String(format: "%08X", movie.value))")
            }

            // isEnabled=1 means the mode is active and controllable
            if let still = stillMode, still.isEnabled == 1 {
                currentMode = .photo
                return .photo
            }
            if let movie = movieState, movie.isEnabled == 1 {
                currentMode = .movie
                return .movie
            }

            // Fallback: if StillCapture is disabled (0) but MovieRecState exists with enabled > 0
            if let still = stillMode, let movie = movieState {
                if still.isEnabled == 0 && movie.isEnabled > 0 {
                    Log.ptp.info("Mode detected: Movie (StillCapture disabled, MovieRecState enabled)")
                    currentMode = .movie
                    return .movie
                }
                if movie.isEnabled == 0 && still.isEnabled > 0 {
                    Log.ptp.info("Mode detected: Photo (MovieRecState disabled, StillCapture enabled)")
                    currentMode = .photo
                    return .photo
                }
            }

            // Fallback: scan raw data for mode property codes with structure validation
            let stillCaptureEnabled = scanForPropertyCodeEnabled(propData, code: 0x5013)
            let movieRecStateEnabled = scanForPropertyCodeEnabled(propData, code: 0xD21D)

            Log.ptp.info("Mode scan - StillCapture: \(stillCaptureEnabled), MovieRecState: \(movieRecStateEnabled)")

            // IsEnabled values: 0=disabled, 1=enabled (active), 2=display only
            // enabled=1 means the mode is ACTIVE and controllable
            // enabled=2 means display only (not the current mode)
            // enabled=0 means disabled/not available

            // If StillCapture is fully enabled (=1), we're in Photo mode
            if stillCaptureEnabled == 1 {
                currentMode = .photo
                return .photo
            }
            // If MovieRecState is fully enabled (=1), we're in Movie mode
            if movieRecStateEnabled == 1 {
                currentMode = .movie
                return .movie
            }
            // Fallback: if StillCapture is disabled (0) but MovieRecState exists, probably Movie mode
            if stillCaptureEnabled == 0 && movieRecStateEnabled > 0 {
                currentMode = .movie
                return .movie
            }
            // Fallback: if MovieRecState is disabled (0) but StillCapture exists, probably Photo mode
            if movieRecStateEnabled == 0 && stillCaptureEnabled > 0 {
                currentMode = .photo
                return .photo
            }

            Log.ptp.info("No mode indicators found in \(properties.count) properties")

        } catch {
            Log.ptp.error("Mode query failed: \(error)")
        }

        currentMode = .unknown
        return .unknown
    }

    // MARK: - Exposure Settings

    /// Property codes for exposure settings
    private enum ExposureProperty: UInt16 {
        case shutterSpeed = 0xD20D
        case shutterSpeedValue = 0xD016      // Shutter Speed Value (Get/Set)
        case shutterSpeedCurrent = 0xD017    // Shutter Speed Current Value (read-only)
        case fNumber = 0x5007                // Standard PTP F-number (aperture)
        case iso = 0xD023                    // Sony ISO Current Sensitivity (read-only)
        case isoSetting = 0xD21E             // Sony ISO Sensitivity (Get/Set)
        case isoStandard = 0x500F            // Standard PTP Exposure Index (ISO)
        case whiteBalance = 0x5005
        case exposureComp = 0x5010
    }

    /// Query current exposure settings from camera
    func queryExposureSettings() async -> ExposureSettings? {
        do {
            guard let propData = try await getAllExtDevicePropInfo() else {
                return nil
            }

            let fullProperties = parsePropertiesWithEnums(propData)

            var settings = ExposureSettings()

            // Extract each exposure setting
            if let prop = fullProperties.first(where: { $0.code == ExposureProperty.shutterSpeed.rawValue }) {
                Log.ptp.info("Shutter(0xD20D): raw=\(prop.value) (0x\(String(format: "%08X", prop.value))), enums=\(prop.allowedValues.prefix(5))")
                settings.shutterSpeed = CameraSetting(
                    code: prop.code,
                    current: prop.value,
                    allowedValues: prop.allowedValues,
                    isEnabled: prop.isEnabled == 1
                )
            }

            // F-Number (0x5007) for aperture
            if let prop = fullProperties.first(where: { $0.code == ExposureProperty.fNumber.rawValue }) {
                Log.ptp.info("F-Number(0x5007): raw=\(prop.value) (0x\(String(format: "%08X", prop.value))), enabled=\(prop.isEnabled), enums=\(prop.allowedValues.prefix(5))")
                settings.aperture = CameraSetting(
                    code: prop.code,
                    current: prop.value,
                    allowedValues: prop.allowedValues,
                    isEnabled: prop.isEnabled == 1
                )
            } else {
                Log.ptp.info("F-Number(0x5007) not found in properties")
            }

            // ISO: prefer 0xD21E (ISO Sensitivity Get/Set) over 0xD023 (Current Sensitivity read-only)
            if let prop = fullProperties.first(where: { $0.code == ExposureProperty.isoSetting.rawValue }) {
                Log.ptp.info("ISO(0xD21E): raw=\(prop.value) (0x\(String(format: "%08X", prop.value))), enabled=\(prop.isEnabled), enums=\(prop.allowedValues.prefix(5))")
                settings.iso = CameraSetting(
                    code: prop.code,
                    current: prop.value,
                    allowedValues: prop.allowedValues,
                    isEnabled: prop.isEnabled == 1
                )
            } else if let prop = fullProperties.first(where: { $0.code == ExposureProperty.iso.rawValue }) {
                // Fallback to read-only ISO Current Sensitivity
                Log.ptp.info("ISO(0xD023): raw=\(prop.value) (0x\(String(format: "%08X", prop.value))), enabled=\(prop.isEnabled), enums=\(prop.allowedValues.prefix(5))")
                settings.iso = CameraSetting(
                    code: prop.code,
                    current: prop.value,
                    allowedValues: prop.allowedValues,
                    isEnabled: prop.isEnabled == 1
                )
            } else {
                // ISO property not found - log all exposure props for debugging
                Log.ptp.info("ISO not found. All exposure props found:")
                for prop in fullProperties {
                    Log.ptp.info("  0x\(String(format: "%04X", prop.code)): raw=\(prop.value), enabled=\(prop.isEnabled), enums=\(prop.allowedValues.prefix(3))")
                }
            }

            if let prop = fullProperties.first(where: { $0.code == ExposureProperty.whiteBalance.rawValue }) {
                Log.ptp.info("WB(0x5005): raw=\(prop.value) (0x\(String(format: "%08X", prop.value))), enums=\(prop.allowedValues.prefix(5))")
                settings.whiteBalance = CameraSetting(
                    code: prop.code,
                    current: prop.value,
                    allowedValues: prop.allowedValues,
                    isEnabled: prop.isEnabled == 1
                )
            }

            if let prop = fullProperties.first(where: { $0.code == ExposureProperty.exposureComp.rawValue }) {
                Log.ptp.info("EV(0x5010): raw=\(prop.value) (0x\(String(format: "%08X", prop.value))), enums=\(prop.allowedValues.prefix(5))")
                settings.exposureComp = CameraSetting(
                    code: prop.code,
                    current: prop.value,
                    allowedValues: prop.allowedValues,
                    isEnabled: prop.isEnabled == 1
                )
            }

            exposureSettings = settings
            return settings

        } catch {
            Log.ptp.error("Failed to query exposure settings: \(error)")
            return nil
        }
    }

    /// Set a device property value
    func setDeviceProperty(code: UInt16, value: UInt32) async throws {
        // Use SDIO_SetExtDevicePropValue (0x9205)
        // Parameter 1: Property code
        // Data: New value (size depends on property type, usually 4 bytes)
        var data = Data()
        data.append(contentsOf: withUnsafeBytes(of: value.littleEndian) { Array($0) })

        let response = try await client.sendOperationWithData(
            .sonySetExtDevicePropValue,
            data: data,
            parameters: [UInt32(code)]
        )

        if response.responseCode != .ok && response.responseCode != .undefined {
            Log.ptp.error("SetDeviceProp 0x\(String(format: "%04X", code)) failed: \(response.responseCode)")
            throw PtpIpError.operationFailed(response.responseCode)
        }

        Log.ptp.info("Set property 0x\(String(format: "%04X", code)) = \(value)")
    }

    /// Parsed property with code, value, enabled state, AND allowed values
    private struct FullParsedProperty {
        let code: UInt16
        let value: UInt32
        let isEnabled: UInt8
        let allowedValues: [UInt32]
    }

    /// Parse properties including their enum (allowed) values
    private func parsePropertiesWithEnums(_ data: Data) -> [FullParsedProperty] {
        var properties: [FullParsedProperty] = []
        guard data.count >= 8 else { return properties }

        var offset = 8 // Skip Num of Elements header

        while offset + 8 < data.count && properties.count < 400 {
            // 1. Property Code (2 bytes)
            let propCode = UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
            offset += 2

            // 2. DataType (2 bytes)
            let dataType = UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
            offset += 2

            // 3. GetSet (1 byte)
            offset += 1

            // 4. IsEnabled (1 byte)
            let isEnabled = data[offset]
            offset += 1

            // Determine value size
            var valueSize = getValueSize(dataType: dataType)
            let isStringType = valueSize == -1

            var currentValue: UInt32 = 0
            var allowedValues: [UInt32] = []

            if isStringType {
                // Skip string types for now - exposure settings are numeric
                let defaultStrLen = readPtpStringLength(from: data, at: offset)
                guard offset + defaultStrLen <= data.count else { break }
                offset += defaultStrLen

                let currentStrLen = readPtpStringLength(from: data, at: offset)
                guard offset + currentStrLen <= data.count else { break }
                offset += currentStrLen

                valueSize = 0
            } else {
                // 5. Factory Default Value
                guard offset + valueSize <= data.count else { break }
                offset += valueSize

                // 6. Current Value
                guard offset + valueSize <= data.count else { break }
                if valueSize >= 4 {
                    currentValue = UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8) |
                                   (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
                } else if valueSize >= 2 {
                    currentValue = UInt32(UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8))
                } else if valueSize == 1 {
                    currentValue = UInt32(data[offset])
                }
                offset += valueSize
            }

            // 7. Form Flag (1 byte)
            guard offset < data.count else { break }
            let formFlag = data[offset]
            offset += 1

            // Extract enum values if formFlag == 0x02
            if formFlag == 0x02 && !isStringType && valueSize > 0 {
                // First enum array (Set values)
                guard offset + 2 <= data.count else { break }
                let numEnumsSet = Int(UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8))
                offset += 2

                if numEnumsSet > 0 && numEnumsSet < 500 && offset + numEnumsSet * valueSize <= data.count {
                    // Skip Set enum array - we want Get/Set array
                    offset += numEnumsSet * valueSize
                }

                // Second enum array (Get/Set values - these are the ones we can set)
                guard offset + 2 <= data.count else { break }
                let numEnumsGetSet = Int(UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8))
                offset += 2

                if numEnumsGetSet > 0 && numEnumsGetSet < 500 && offset + numEnumsGetSet * valueSize <= data.count {
                    for i in 0..<numEnumsGetSet {
                        let enumOffset = offset + i * valueSize
                        var enumValue: UInt32 = 0
                        if valueSize >= 4 {
                            enumValue = UInt32(data[enumOffset]) | (UInt32(data[enumOffset + 1]) << 8) |
                                        (UInt32(data[enumOffset + 2]) << 16) | (UInt32(data[enumOffset + 3]) << 24)
                        } else if valueSize >= 2 {
                            enumValue = UInt32(UInt16(data[enumOffset]) | (UInt16(data[enumOffset + 1]) << 8))
                        } else if valueSize == 1 {
                            enumValue = UInt32(data[enumOffset])
                        }
                        allowedValues.append(enumValue)
                    }
                    offset += numEnumsGetSet * valueSize
                }
            } else if formFlag == 0x02 && isStringType {
                // String enums - skip them
                guard offset + 2 <= data.count else { break }
                let numEnumsSet = Int(UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8))
                offset += 2
                for _ in 0..<numEnumsSet {
                    let strLen = readPtpStringLength(from: data, at: offset)
                    guard offset + strLen <= data.count else { break }
                    offset += strLen
                }
                guard offset + 2 <= data.count else { break }
                let numEnumsGetSet = Int(UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8))
                offset += 2
                for _ in 0..<numEnumsGetSet {
                    let strLen = readPtpStringLength(from: data, at: offset)
                    guard offset + strLen <= data.count else { break }
                    offset += strLen
                }
            } else if formFlag == 0x01 && !isStringType {
                // Range form - skip
                offset += valueSize * 3
            }

            // Only add exposure-related properties
            let isExposureProp = propCode == ExposureProperty.shutterSpeed.rawValue ||
                                  propCode == ExposureProperty.shutterSpeedValue.rawValue ||
                                  propCode == ExposureProperty.shutterSpeedCurrent.rawValue ||
                                  propCode == ExposureProperty.fNumber.rawValue ||
                                  propCode == ExposureProperty.iso.rawValue ||
                                  propCode == ExposureProperty.isoSetting.rawValue ||
                                  propCode == ExposureProperty.isoStandard.rawValue ||
                                  propCode == ExposureProperty.whiteBalance.rawValue ||
                                  propCode == ExposureProperty.exposureComp.rawValue

            if isExposureProp {
                properties.append(FullParsedProperty(
                    code: propCode,
                    value: currentValue,
                    isEnabled: isEnabled,
                    allowedValues: allowedValues
                ))
            }
        }

        return properties
    }

    /// Parsed property with code, value, and enabled state
    private struct ParsedProperty {
        let code: UInt16
        let value: UInt32
        let isEnabled: UInt8  // 0=disabled, 1=enabled, 2=display only
    }

    /// Parse property codes from SDIExtDevicePropInfo format
    /// Format per property:
    /// - PropertyCode (2 bytes)
    /// - Datatype (2 bytes)
    /// - Get/Set (1 byte)
    /// - IsEnabled (1 byte)
    /// - Reserved (2 bytes)
    /// - CurrentValue (variable, based on Datatype)
    /// - FormFlag (1 byte)
    /// - Form data (variable, based on FormFlag)
    private func parsePropertyCodes(_ data: Data) -> [ParsedProperty] {
        var properties: [ParsedProperty] = []
        guard data.count >= 8 else { return properties }

        // First 8 bytes: Num of Elements (UINT64, little-endian)
        let numElements = UInt64(data[0]) | (UInt64(data[1]) << 8) | (UInt64(data[2]) << 16) | (UInt64(data[3]) << 24)
        Log.ptp.debug("Parsing \(numElements) properties from \(data.count) bytes")

        var offset = 8

        for i in 0..<min(Int(numElements), 200) {  // Limit to avoid infinite loop
            guard offset + 8 < data.count else {
                Log.ptp.debug("End of data at property \(i), offset \(offset)")
                break
            }

            let startOffset = offset

            // 1. Device Property Code (2 bytes)
            let propCode = UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
            offset += 2

            // 2. DataType (2 bytes)
            let dataType = UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
            offset += 2

            // 3. GetSet (1 byte)
            offset += 1

            // 4. IsEnabled (1 byte)
            let isEnabled = data[offset]
            offset += 1

            // Determine value size based on DataType
            var valueSize = getValueSize(dataType: dataType)
            let isStringType = valueSize == -1

            var currentValue: UInt32 = 0

            // Handle string types specially
            if isStringType {
                // 5. Factory Default Value (string)
                let defaultStrLen = readPtpStringLength(from: data, at: offset)
                guard offset + defaultStrLen <= data.count else { break }
                offset += defaultStrLen

                // 6. Current Value (string)
                let currentStrLen = readPtpStringLength(from: data, at: offset)
                guard offset + currentStrLen <= data.count else { break }
                offset += currentStrLen

                // For string properties, we don't extract a numeric value
                valueSize = 0  // For form data, strings use 0-length enum values typically
            } else {
                // 5. Factory Default Value (variable) - may be undefined if IsEnabled==0
                guard offset + valueSize <= data.count else { break }
                offset += valueSize

                // 6. Current Value (variable) - may be undefined if IsEnabled==0
                guard offset + valueSize <= data.count else { break }
                if isEnabled != 0x00 {
                    if valueSize >= 4 {
                        currentValue = UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8) |
                                       (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
                    } else if valueSize >= 2 {
                        currentValue = UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8)
                    } else if valueSize == 1 {
                        currentValue = UInt32(data[offset])
                    }
                }
                offset += valueSize
            }

            // 7. Form Flag (1 byte)
            guard offset < data.count else { break }
            let formFlag = data[offset]
            offset += 1

            // Only add if it looks like a valid property code
            let isValidCode = (propCode >= 0x5000 && propCode <= 0x5FFF) ||
                              (propCode >= 0xD000 && propCode <= 0xDFFF)
            if isValidCode {
                properties.append(ParsedProperty(code: propCode, value: currentValue, isEnabled: isEnabled))
            }


            // Skip form data based on FormFlag

            // For string types with enumeration, skip the enum data carefully
            if isStringType && formFlag == 0x02 {
                // String enumerations: NumEnums (2 bytes) + array of strings
                guard offset + 2 <= data.count else { break }
                let numEnumsSet = Int(UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8))
                offset += 2

                // Skip each string in Set enum
                for _ in 0..<numEnumsSet {
                    let strLen = readPtpStringLength(from: data, at: offset)
                    guard offset + strLen <= data.count else { break }
                    offset += strLen
                }

                // Get/Set enum array
                guard offset + 2 <= data.count else { break }
                let numEnumsGetSet = Int(UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8))
                offset += 2

                for _ in 0..<numEnumsGetSet {
                    let strLen = readPtpStringLength(from: data, at: offset)
                    guard offset + strLen <= data.count else { break }
                    offset += strLen
                }
            } else if formFlag == 0x02 {
                // Enumeration has TWO arrays: "Set" and "Get/Set"

                // Num of Enum lists (Set)
                guard offset + 2 <= data.count else { break }
                let numEnumsSet = Int(UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8))
                offset += 2

                // Sanity check - skip bad properties but try to continue
                if numEnumsSet > 500 || numEnumsSet * valueSize > data.count - offset {
                    break
                }

                let setSize = numEnumsSet * valueSize
                offset += setSize

                // Num of Enum lists (Get/Set)
                guard offset + 2 <= data.count else { break }
                let numEnumsGetSet = Int(UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8))
                offset += 2

                // Sanity check
                if numEnumsGetSet > 500 || numEnumsGetSet * valueSize > data.count - offset {
                    break
                }

                let getSetSize = numEnumsGetSet * valueSize
                offset += getSetSize

            } else if formFlag == 0x01 && !isStringType {
                // Range: MinValue, MaxValue, StepSize (not applicable to strings)
                let rangeSize = valueSize * 3
                guard offset + rangeSize <= data.count else { break }
                offset += rangeSize
            } else if formFlag == 0x01 && isStringType {
                // String with Range form - unusual, skip 3 strings
                for _ in 0..<3 {
                    let strLen = readPtpStringLength(from: data, at: offset)
                    guard offset + strLen <= data.count else { break }
                    offset += strLen
                }
            }
            // formFlag == 0x00 means no form data
        }

        Log.ptp.debug("Parsed \(properties.count) properties")
        return properties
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
        // Half-press (focus) then full press (capture)
        try await sendControlDevice(.capture, value: 1)  // Half press - AF
        try await Task.sleep(nanoseconds: 100_000_000)   // Brief delay
        try await sendControlDevice(.capture, value: 2)  // Full press - capture
        try await Task.sleep(nanoseconds: 100_000_000)
        try await sendControlDevice(.capture, value: 0)  // Release
    }

    /// Trigger autofocus
    func autofocus() async throws {
        try await sendControlDevice(.autofocus, value: 2)  // AF-On
        try await Task.sleep(nanoseconds: 500_000_000)     // Hold for 500ms
        try await sendControlDevice(.autofocus, value: 1)  // AF-Off
    }

    /// Start or stop video recording
    /// Note: Camera must be in Movie mode (dial set to movie icon)
    func toggleRecording() async throws {
        try await sendControlDevice(.movieRecord, value: 2)  // Press
        try await Task.sleep(nanoseconds: 300_000_000)       // Hold 300ms
        try await sendControlDevice(.movieRecord, value: 1)  // Release
    }

    /// Send control command using SDIO_ControlDevice (0x9207)
    private func sendControlDevice(_ property: ControlProperty, value: UInt16) async throws {
        var data = Data()
        data.append(contentsOf: withUnsafeBytes(of: value.littleEndian) { Array($0) })

        let response = try await client.sendOperationWithData(
            .sonyControlDevice,
            data: data,
            parameters: [property.rawValue]
        )

        if response.responseCode != .ok && response.responseCode != .undefined {
            Log.wifi.error("Control 0x\(String(property.rawValue, radix: 16)) failed: \(response.responseCode)")
            throw PtpIpError.operationFailed(response.responseCode)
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
        let response = try await client.sendOperationWithDataResponse(
            .getDevicePropValue,
            parameters: [0xD221]
        )

        if let data = response.data, !data.isEmpty {
            return data[0] == 0x01
        }

        // If we can't read the property, assume enabled
        return true
    }

    /// Start live view streaming using PTP GetObject polling
    func startLiveView() async throws -> AsyncStream<Data> {
        return AsyncStream { continuation in
            self.liveViewTask = Task {
                await self.pollLiveViewFrames(continuation: continuation)
            }
        }
    }

    /// Poll for live view frames using GetObject with magic handle 0xFFFFC002
    private func pollLiveViewFrames(continuation: AsyncStream<Data>.Continuation) async {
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
                    consecutiveErrors += 1
                    try await Task.sleep(nanoseconds: 100_000_000) // 100ms backoff
                    continue
                }

                if response.response.responseCode != .ok {
                    consecutiveErrors += 1
                    try await Task.sleep(nanoseconds: 50_000_000)
                    continue
                }

                // Parse LiveView Dataset
                if let data = response.data {
                    if let jpegData = parseLiveViewDataset(data) {
                        frameCount += 1
                        consecutiveErrors = 0
                        continuation.yield(jpegData)
                    } else {
                        consecutiveErrors += 1
                    }
                } else {
                    consecutiveErrors += 1
                }

                // Respect 30fps limit
                let elapsed = DispatchTime.now().uptimeNanoseconds - frameStart.uptimeNanoseconds
                if elapsed < minInterval {
                    try await Task.sleep(nanoseconds: minInterval - elapsed)
                }

            } catch {
                consecutiveErrors += 1
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }

        if consecutiveErrors >= maxConsecutiveErrors {
            Log.wifi.error("Sony: Live view stopped - too many errors")
        }

        continuation.finish()
    }

    /// Parse Sony's LiveView Dataset format
    /// Format: [4-byte offset to JPEG][4-byte JPEG size][reserved bytes][JPEG data]
    private func parseLiveViewDataset(_ data: Data) -> Data? {
        guard data.count >= 8 else { return nil }

        // Read offset to live view image (bytes 0-3, little-endian)
        let offset = UInt32(data[0]) | (UInt32(data[1]) << 8) | (UInt32(data[2]) << 16) | (UInt32(data[3]) << 24)

        // Read live view image size (bytes 4-7, little-endian)
        let size = UInt32(data[4]) | (UInt32(data[5]) << 8) | (UInt32(data[6]) << 16) | (UInt32(data[7]) << 24)

        // Validate
        if size == 0 { return nil }

        let jpegStart = Int(offset)
        let jpegEnd = jpegStart + Int(size)

        guard jpegStart >= 8, jpegEnd <= data.count else { return nil }

        let jpegData = data.subdata(in: jpegStart..<jpegEnd)

        // Verify it looks like JPEG (starts with FFD8)
        if jpegData.count >= 2 && jpegData[0] == 0xFF && jpegData[1] == 0xD8 {
            return jpegData
        }

        return nil
    }

    func stopLiveView() async throws {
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

