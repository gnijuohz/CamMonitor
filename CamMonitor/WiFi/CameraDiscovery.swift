import Foundation
import Network

/// Discovers Sony cameras on the network using SSDP (UPnP)
class CameraDiscovery: ObservableObject {
    @Published var discoveredCameras: [DiscoveredCamera] = []
    @Published var isSearching = false

    private var listener: NWListener?
    private var connection: NWConnection?
    private var searchTask: Task<Void, Never>?

    /// SSDP multicast address and port
    private let ssdpAddress = "239.255.255.250"
    private let ssdpPort: UInt16 = 1900

    /// Sony's service type for digital imaging devices
    private let sonyServiceType = "urn:schemas-sony-com:service:DigitalImaging:1"

    struct DiscoveredCamera: Identifiable, Equatable {
        let id: String  // UUID from USN
        let ipAddress: String
        let port: UInt16
        let locationURL: String
        let server: String
        var friendlyName: String?
        var modelName: String?
        var requiresSSH: Bool = false
        var requiresPairing: Bool = false
        var httpLiveViewURL: String?  // For older cameras that support HTTP streaming

        static func == (lhs: DiscoveredCamera, rhs: DiscoveredCamera) -> Bool {
            lhs.id == rhs.id
        }
    }

    init() {}

    deinit {
        stopDiscovery()
    }

    /// Known Sony camera default IPs to probe directly
    private let knownSonyIPs = [
        "192.168.122.1",  // Default Sony WiFi Direct IP
        "192.168.1.1",    // Some camera modes
    ]

    /// Start searching for cameras
    func startDiscovery() {
        guard !isSearching else { return }
        isSearching = true
        discoveredCameras = []

        searchTask = Task {
            // Try direct probe of known IPs first (most reliable)
            await probeKnownIPs()

            // Also try SSDP discovery in parallel
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    await self.sendMSearch()
                }
                group.addTask {
                    await self.listenForResponses()
                }
            }
        }
    }

    /// Directly probe known Sony camera IPs
    private func probeKnownIPs() async {
        Log.discovery.debug("Probing known Sony camera IPs")

        await withTaskGroup(of: Void.self) { group in
            for ip in knownSonyIPs {
                group.addTask {
                    await self.probeIP(ip)
                }
            }
        }
    }

    /// Probe a specific IP for a Sony camera by checking if PTP-IP port is open
    private func probeIP(_ ip: String) async {
        Log.discovery.debug("Probing \(ip):15740")

        // Try to connect to PTP-IP port
        let host = NWEndpoint.Host(ip)
        let port = NWEndpoint.Port(rawValue: 15740)!

        let connection = NWConnection(host: host, port: port, using: .tcp)

        let found = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            var hasResumed = false

            connection.stateUpdateHandler = { state in
                guard !hasResumed else { return }

                switch state {
                case .ready:
                    Log.discovery.info("Found camera at \(ip):15740")
                    hasResumed = true
                    connection.cancel()
                    continuation.resume(returning: true)
                case .failed, .cancelled:
                    hasResumed = true
                    continuation.resume(returning: false)
                default:
                    break
                }
            }

            connection.start(queue: .global())

            // Timeout after 2 seconds
            DispatchQueue.global().asyncAfter(deadline: .now() + 2.0) {
                guard !hasResumed else { return }
                hasResumed = true
                connection.cancel()
                continuation.resume(returning: false)
            }
        }

        guard found else {
            Log.discovery.debug("No camera at \(ip)")
            return
        }

        // Camera found! Create entry
        let camera = DiscoveredCamera(
            id: ip,
            ipAddress: ip,
            port: 15740,
            locationURL: "",
            server: "Sony Camera",
            friendlyName: "Sony Camera (\(ip))"
        )

        await MainActor.run {
            if !self.discoveredCameras.contains(where: { $0.ipAddress == ip }) {
                self.discoveredCameras.append(camera)
            }
        }

        // Try to fetch dd.xml for more info (may not be available)
        await fetchDeviceDetails(for: ip)
    }

    /// Try to fetch device details from dd.xml (optional - may not be available)
    private func fetchDeviceDetails(for ip: String) async {
        let ddURL = "http://\(ip)/dd.xml"
        guard let url = URL(string: ddURL) else { return }

        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 2.0

            let (data, response) = try await URLSession.shared.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse,
                  httpResponse.statusCode == 200,
                  let xml = String(data: data, encoding: .utf8) else {
                return
            }

            Log.discovery.debug("Got dd.xml from \(ip)")

            await MainActor.run {
                if let index = self.discoveredCameras.firstIndex(where: { $0.ipAddress == ip }) {
                    if let friendlyName = self.extractXMLValue(from: xml, tag: "friendlyName") {
                        self.discoveredCameras[index].friendlyName = friendlyName
                    }
                    if let liveViewURL = self.extractXMLValue(from: xml, tag: "X_ScalarWebAPI_LiveView_URL") {
                        self.discoveredCameras[index].httpLiveViewURL = liveViewURL
                    }
                }
            }
        } catch {
            // dd.xml not available - that's fine, we can still connect via PTP-IP
            Log.discovery.debug("dd.xml not available at \(ip)")
        }
    }

    /// Stop searching
    func stopDiscovery() {
        searchTask?.cancel()
        searchTask = nil
        connection?.cancel()
        connection = nil
        listener?.cancel()
        listener = nil
        isSearching = false
    }

    /// Send SSDP M-SEARCH request to discover cameras
    private func sendMSearch() async {
        let searchRequest = """
        M-SEARCH * HTTP/1.1\r
        HOST: \(ssdpAddress):\(ssdpPort)\r
        MAN: "ssdp:discover"\r
        MX: 3\r
        ST: \(sonyServiceType)\r
        \r

        """

        Log.discovery.debug("Sending M-SEARCH for Sony cameras")

        // Create UDP connection to multicast address
        let host = NWEndpoint.Host(ssdpAddress)
        let port = NWEndpoint.Port(rawValue: ssdpPort)!

        let parameters = NWParameters.udp
        parameters.allowLocalEndpointReuse = true

        connection = NWConnection(host: host, port: port, using: parameters)

        connection?.stateUpdateHandler = { state in
            if case .ready = state {
                Log.discovery.debug("UDP connection ready")
            }
        }

        connection?.start(queue: .global())

        // Wait for connection to be ready
        try? await Task.sleep(nanoseconds: 100_000_000)

        // Send the search request
        let data = searchRequest.data(using: .utf8)!
        connection?.send(content: data, completion: .contentProcessed { error in
            if let error = error {
                Log.discovery.error("Send error: \(error.localizedDescription)")
            }
        })

        // Send a few times for reliability
        for _ in 0..<2 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            connection?.send(content: data, completion: .contentProcessed { _ in })
        }
    }

    /// Listen for SSDP responses and NOTIFY messages
    private func listenForResponses() async {
        Log.discovery.debug("Listening for SSDP responses")

        // Create UDP listener on SSDP port
        let parameters = NWParameters.udp
        parameters.allowLocalEndpointReuse = true

        // Join multicast group
        if let multicastGroup = try? NWMulticastGroup(for: [
            .hostPort(host: NWEndpoint.Host(ssdpAddress), port: NWEndpoint.Port(rawValue: ssdpPort)!)
        ]) {
            do {
                listener = try NWListener(using: parameters)

                // Also listen for unicast responses on a random port
                let group = try NWConnectionGroup(with: multicastGroup, using: parameters)

                group.setReceiveHandler(maximumMessageSize: 65536, rejectOversizedMessages: true) { [weak self] message, content, isComplete in
                    if let data = content, let response = String(data: data, encoding: .utf8) {
                        self?.parseSSDP(response: response)
                    }
                }

                group.stateUpdateHandler = { state in
                    Log.discovery.debug("Multicast group state changed")
                }

                group.start(queue: .global())

                // Keep listening for a while
                for _ in 0..<30 {  // 30 seconds max
                    if Task.isCancelled { break }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }

                group.cancel()

            } catch {
                Log.discovery.error("Multicast setup error: \(error.localizedDescription)")
            }
        }

        // Also receive unicast responses on the connection we used to send
        await receiveUnicastResponses()

        await MainActor.run {
            self.isSearching = false
        }
    }

    /// Receive unicast responses to our M-SEARCH
    private func receiveUnicastResponses() async {
        guard let connection = connection else { return }

        for _ in 0..<10 {  // Try to receive multiple responses
            if Task.isCancelled { break }

            do {
                let data = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, Error>) in
                    connection.receiveMessage { data, _, _, error in
                        if let error = error {
                            continuation.resume(throwing: error)
                        } else {
                            continuation.resume(returning: data)
                        }
                    }
                }

                if let data = data, let response = String(data: data, encoding: .utf8) {
                    parseSSDP(response: response)
                }
            } catch {
                // Timeout or error - that's fine
                break
            }
        }
    }

    /// Parse an SSDP response or NOTIFY message
    private func parseSSDP(response: String) {
        Log.discovery.debug("Received SSDP response")

        // Check if it's a Sony imaging device
        guard response.contains("DigitalImaging") || response.contains("SonyImagingDevice") else {
            return
        }

        // Parse headers
        var headers: [String: String] = [:]
        let lines = response.components(separatedBy: "\r\n")

        for line in lines {
            if let colonIndex = line.firstIndex(of: ":") {
                let key = String(line[..<colonIndex]).trimmingCharacters(in: .whitespaces).uppercased()
                let value = String(line[line.index(after: colonIndex)...]).trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }

        // Extract camera info
        guard let location = headers["LOCATION"],
              let url = URL(string: location),
              let host = url.host else {
            Log.discovery.debug("No valid LOCATION in SSDP response")
            return
        }

        let usn = headers["USN"] ?? UUID().uuidString
        let uuid = extractUUID(from: usn)
        let server = headers["SERVER"] ?? "Sony Camera"
        let port = UInt16(url.port ?? 80)

        let camera = DiscoveredCamera(
            id: uuid,
            ipAddress: host,
            port: port,
            locationURL: location,
            server: server
        )

        Log.discovery.info("Found camera at \(host) - \(server)")

        // Fetch detailed info and add to list
        Task {
            let detailedCamera = await self.fetchDeviceInfo(for: camera)

            await MainActor.run {
                if let index = self.discoveredCameras.firstIndex(where: { $0.id == detailedCamera.id }) {
                    self.discoveredCameras[index] = detailedCamera
                } else {
                    self.discoveredCameras.append(detailedCamera)
                }
            }
        }
    }

    /// Extract UUID from USN string
    private func extractUUID(from usn: String) -> String {
        // USN format: uuid:00000000-0000-0000-0000-000000000000::urn:...
        if let uuidRange = usn.range(of: "uuid:") {
            let afterUUID = usn[uuidRange.upperBound...]
            if let endRange = afterUUID.range(of: "::") {
                return String(afterUUID[..<endRange.lowerBound])
            }
            return String(afterUUID)
        }
        return usn
    }

    /// Fetch and parse device info from dd.xml and DigitalImagingDesc.xml
    func fetchDeviceInfo(for camera: DiscoveredCamera) async -> DiscoveredCamera {
        var updatedCamera = camera

        // Fetch dd.xml
        guard let url = URL(string: camera.locationURL) else { return camera }

        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            if let xml = String(data: data, encoding: .utf8) {
                Log.discovery.debug("Got dd.xml for \(camera.ipAddress)")

                // Parse friendly name
                if let friendlyName = extractXMLValue(from: xml, tag: "friendlyName") {
                    updatedCamera.friendlyName = friendlyName
                }

                // Parse HTTP live view URL (for older cameras)
                if let liveViewURL = extractXMLValue(from: xml, tag: "X_ScalarWebAPI_LiveView_URL") {
                    updatedCamera.httpLiveViewURL = liveViewURL
                    Log.discovery.info("Found HTTP live view URL: \(liveViewURL)")
                }

                // Get DigitalImagingDesc.xml path
                if let scpdPath = extractXMLValue(from: xml, tag: "SCPDURL"),
                   scpdPath.contains("DigitalImaging") {
                    let baseURL = "http://\(camera.ipAddress)"
                    let descURL = baseURL + scpdPath

                    // Fetch DigitalImagingDesc.xml
                    if let descUrl = URL(string: descURL) {
                        let (descData, _) = try await URLSession.shared.data(from: descUrl)
                        if let descXml = String(data: descData, encoding: .utf8) {
                            Log.discovery.debug("Got DigitalImagingDesc.xml")

                            // Check if SSH is required
                            if let sshSupport = extractXMLValue(from: descXml, tag: "X_SSH_Support") {
                                updatedCamera.requiresSSH = sshSupport.lowercased() == "enable"
                                if updatedCamera.requiresSSH {
                                    Log.discovery.info("Camera requires SSH connection")
                                }
                            }

                            // Check if pairing is required
                            if let pairing = extractXMLValue(from: descXml, tag: "X_PTP_PairingNecessity") {
                                updatedCamera.requiresPairing = pairing.lowercased() == "necessary"
                            }

                            // Get model name
                            if let model = extractXMLValue(from: descXml, tag: "X_ModelName") {
                                updatedCamera.modelName = model
                            }
                        }
                    }
                }
            }
        } catch {
            Log.discovery.error("Failed to fetch device info: \(error.localizedDescription)")
        }

        return updatedCamera
    }

    /// Simple XML value extraction (no full XML parsing needed)
    private func extractXMLValue(from xml: String, tag: String) -> String? {
        // Try both <tag>value</tag> and <tag>value</tag> patterns
        let patterns = [
            "<\(tag)>([^<]+)</\(tag)>",
            "<\(tag)[^>]*>([^<]+)</\(tag)>"
        ]

        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
               let match = regex.firstMatch(in: xml, range: NSRange(xml.startIndex..., in: xml)),
               let valueRange = Range(match.range(at: 1), in: xml) {
                return String(xml[valueRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }
}
