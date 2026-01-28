import AVFoundation
import Combine

@MainActor
class CameraManager: NSObject, ObservableObject {
    @Published var isConnected = false
    @Published var histogramData: [Float] = Array(repeating: 0, count: 256)
    @Published var currentPixelBuffer: CVPixelBuffer?

    private var captureSession: AVCaptureSession?
    private var videoOutput: AVCaptureVideoDataOutput?
    private var deviceDiscoverySession: AVCaptureDevice.DiscoverySession?
    private var currentDevice: AVCaptureDevice?

    private let sessionQueue = DispatchQueue(label: "com.cammonitor.session")
    private let videoOutputQueue = DispatchQueue(label: "com.cammonitor.videooutput")

    private var deviceObserver: NSObjectProtocol?

    override init() {
        super.init()
        requestCameraPermission()
    }

    private func requestCameraPermission() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            print("Camera access already authorized")
            setupDeviceDiscovery()
        case .notDetermined:
            print("Requesting camera permission...")
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor in
                    if granted {
                        print("Camera access granted")
                        self?.setupDeviceDiscovery()
                    } else {
                        print("Camera access denied")
                    }
                }
            }
        case .denied, .restricted:
            print("Camera access denied or restricted")
        @unknown default:
            break
        }
    }

    deinit {
        if let observer = deviceObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func setupDeviceDiscovery() {
        // Log all available video devices for debugging
        let allDevices = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external, .builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera],
            mediaType: .video,
            position: .unspecified
        ).devices

        print("=== Available Video Devices ===")
        for device in allDevices {
            print("Device: \(device.localizedName)")
            print("  - Type: \(device.deviceType)")
            print("  - UniqueID: \(device.uniqueID)")
            print("  - ModelID: \(device.modelID)")
        }
        print("=== End Device List ===")

        // Discover external video devices (USB cameras)
        deviceDiscoverySession = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external],
            mediaType: .video,
            position: .unspecified
        )

        // Listen for device connections/disconnections
        deviceObserver = NotificationCenter.default.addObserver(
            forName: .AVCaptureDeviceWasConnected,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                self?.handleDeviceConnected(notification)
            }
        }

        NotificationCenter.default.addObserver(
            forName: .AVCaptureDeviceWasDisconnected,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                self?.handleDeviceDisconnected(notification)
            }
        }
    }

    private func handleDeviceConnected(_ notification: Notification) {
        guard let device = notification.object as? AVCaptureDevice,
              device.deviceType == .external,
              device.hasMediaType(.video) else { return }

        print("External camera connected: \(device.localizedName)")
        configureSession(with: device)
    }

    private func handleDeviceDisconnected(_ notification: Notification) {
        guard let device = notification.object as? AVCaptureDevice,
              device == currentDevice else { return }

        print("Camera disconnected: \(device.localizedName)")
        isConnected = false
        currentDevice = nil
    }

    func startSession() {
        // Check for already connected external devices
        if let device = deviceDiscoverySession?.devices.first {
            configureSession(with: device)
        }

        sessionQueue.async { [weak self] in
            self?.captureSession?.startRunning()
        }
    }

    func stopSession() {
        sessionQueue.async { [weak self] in
            self?.captureSession?.stopRunning()
        }
    }

    private func configureSession(with device: AVCaptureDevice) {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }

            let session = AVCaptureSession()
            session.beginConfiguration()

            // Prefer high quality preset for monitoring
            if session.canSetSessionPreset(.high) {
                session.sessionPreset = .high
            }

            // Add video input
            do {
                let input = try AVCaptureDeviceInput(device: device)
                if session.canAddInput(input) {
                    session.addInput(input)
                } else {
                    print("Could not add video input")
                    return
                }
            } catch {
                print("Could not create video input: \(error)")
                return
            }

            // Add video output for frame processing
            let output = AVCaptureVideoDataOutput()
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: self.videoOutputQueue)

            if session.canAddOutput(output) {
                session.addOutput(output)
            } else {
                print("Could not add video output")
                return
            }

            session.commitConfiguration()

            self.captureSession = session
            self.videoOutput = output
            self.currentDevice = device

            session.startRunning()

            Task { @MainActor in
                self.isConnected = true
            }
        }
    }

    var session: AVCaptureSession? {
        captureSession
    }
}

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        Task { @MainActor in
            self.currentPixelBuffer = pixelBuffer
        }
    }
}
