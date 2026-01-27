import SwiftUI
import MetalKit
import AVFoundation

struct CameraPreviewView: UIViewRepresentable {
    @ObservedObject var cameraManager: CameraManager
    @ObservedObject var settings: AppSettings

    func makeUIView(context: Context) -> MTKView {
        let mtkView = MTKView()
        mtkView.device = MTLCreateSystemDefaultDevice()
        mtkView.delegate = context.coordinator
        mtkView.framebufferOnly = false
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        mtkView.enableSetNeedsDisplay = false
        mtkView.isPaused = false
        mtkView.preferredFramesPerSecond = 60
        mtkView.contentMode = .scaleAspectFit

        context.coordinator.setupMetal(device: mtkView.device!)

        return mtkView
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.cameraManager = cameraManager
        context.coordinator.renderSettings = RenderSettings(
            showFocusPeaking: settings.showFocusPeaking,
            focusPeakingColor: settings.focusPeakingColor.simdColor,
            focusPeakingSensitivity: settings.focusPeakingSensitivity,
            showZebras: settings.showZebras,
            zebraThresholdWarning: settings.zebraThresholdWarning,
            zebraThresholdClip: settings.zebraThresholdClip
        )
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(cameraManager: cameraManager, settings: settings)
    }

    class Coordinator: NSObject, MTKViewDelegate {
        var cameraManager: CameraManager
        var renderSettings: RenderSettings = RenderSettings()

        private var device: MTLDevice?
        private var commandQueue: MTLCommandQueue?
        private var renderer: MetalRenderer?
        private var textureCache: CVMetalTextureCache?

        init(cameraManager: CameraManager, settings: AppSettings) {
            self.cameraManager = cameraManager
            super.init()
        }

        func setupMetal(device: MTLDevice) {
            self.device = device
            self.commandQueue = device.makeCommandQueue()

            // Create texture cache for efficient CVPixelBuffer -> MTLTexture conversion
            var cache: CVMetalTextureCache?
            CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
            self.textureCache = cache

            // Initialize renderer
            self.renderer = MetalRenderer(device: device)
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard let device = device,
                  let commandQueue = commandQueue,
                  let drawable = view.currentDrawable,
                  let renderPassDescriptor = view.currentRenderPassDescriptor else { return }

            // Get current pixel buffer from camera
            guard let pixelBuffer = cameraManager.currentPixelBuffer,
                  let textureCache = textureCache else {
                // Draw black frame when no video
                guard let commandBuffer = commandQueue.makeCommandBuffer(),
                      let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else { return }
                encoder.endEncoding()
                commandBuffer.present(drawable)
                commandBuffer.commit()
                return
            }

            // Convert CVPixelBuffer to MTLTexture
            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)

            var cvTexture: CVMetalTexture?
            let status = CVMetalTextureCacheCreateTextureFromImage(
                nil,
                textureCache,
                pixelBuffer,
                nil,
                .bgra8Unorm,
                width,
                height,
                0,
                &cvTexture
            )

            guard status == kCVReturnSuccess,
                  let cvTexture = cvTexture,
                  let inputTexture = CVMetalTextureGetTexture(cvTexture) else { return }

            // Render with effects
            guard let commandBuffer = commandQueue.makeCommandBuffer() else { return }

            renderer?.render(
                commandBuffer: commandBuffer,
                inputTexture: inputTexture,
                outputTexture: drawable.texture,
                renderPassDescriptor: renderPassDescriptor,
                settings: renderSettings
            )

            commandBuffer.present(drawable)
            commandBuffer.commit()
        }
    }
}
