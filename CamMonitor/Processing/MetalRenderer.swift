import Metal
import MetalKit
import simd

struct RenderSettings: Sendable {
    var showFocusPeaking: Bool = false
    var focusPeakingColor: SIMD4<Float> = SIMD4<Float>(1, 0, 0, 1)
    var focusPeakingSensitivity: Float = 0.5
    var showZebras: Bool = false
    var zebraThresholdWarning: Float = 0.95
    var zebraThresholdClip: Float = 1.0
}

class MetalRenderer {
    private let device: MTLDevice
    private var pipelineState: MTLRenderPipelineState?
    private var computePipelineState: MTLComputePipelineState?
    private var samplerState: MTLSamplerState?
    private var vertexBuffer: MTLBuffer?

    // Uniforms for shader parameters
    struct Uniforms {
        var focusPeakingEnabled: Bool = false
        var focusPeakingColor: SIMD4<Float> = SIMD4<Float>(1, 0, 0, 1) // Red
        var focusPeakingSensitivity: Float = 0.5
        var zebraEnabled: Bool = false
        var zebraThresholdWarning: Float = 0.95
        var zebraThresholdClip: Float = 1.0
    }

    // Full-screen quad vertices
    private let quadVertices: [Float] = [
        // Position (x, y), TexCoord (u, v)
        -1.0, -1.0, 0.0, 1.0,
         1.0, -1.0, 1.0, 1.0,
        -1.0,  1.0, 0.0, 0.0,
         1.0,  1.0, 1.0, 0.0,
    ]

    init(device: MTLDevice) {
        self.device = device
        setupPipeline()
        setupVertexBuffer()
        setupSampler()
    }

    private func setupPipeline() {
        guard let library = device.makeDefaultLibrary() else {
            Log.camera.error("Failed to create Metal library")
            return
        }

        // Render pipeline for drawing textured quad with effects
        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.vertexFunction = library.makeFunction(name: "vertexShader")
        pipelineDescriptor.fragmentFunction = library.makeFunction(name: "fragmentShader")
        pipelineDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm

        // Enable blending for overlays
        pipelineDescriptor.colorAttachments[0].isBlendingEnabled = true
        pipelineDescriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        pipelineDescriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha

        do {
            pipelineState = try device.makeRenderPipelineState(descriptor: pipelineDescriptor)
        } catch {
            Log.camera.error("Failed to create render pipeline state: \(error)")
        }
    }

    private func setupVertexBuffer() {
        vertexBuffer = device.makeBuffer(
            bytes: quadVertices,
            length: quadVertices.count * MemoryLayout<Float>.size,
            options: .storageModeShared
        )
    }

    private func setupSampler() {
        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        samplerState = device.makeSamplerState(descriptor: samplerDescriptor)
    }

    func render(
        commandBuffer: MTLCommandBuffer,
        inputTexture: MTLTexture,
        outputTexture: MTLTexture,
        renderPassDescriptor: MTLRenderPassDescriptor,
        settings: RenderSettings
    ) {
        guard let pipelineState = pipelineState,
              let vertexBuffer = vertexBuffer,
              let samplerState = samplerState else { return }

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else { return }

        encoder.setRenderPipelineState(pipelineState)
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        encoder.setFragmentTexture(inputTexture, index: 0)
        encoder.setFragmentSamplerState(samplerState, index: 0)

        // Pass uniforms to shader
        var uniforms = Uniforms()
        uniforms.focusPeakingEnabled = settings.showFocusPeaking
        uniforms.focusPeakingColor = settings.focusPeakingColor
        uniforms.focusPeakingSensitivity = settings.focusPeakingSensitivity
        uniforms.zebraEnabled = settings.showZebras
        uniforms.zebraThresholdWarning = settings.zebraThresholdWarning
        uniforms.zebraThresholdClip = settings.zebraThresholdClip

        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.size, index: 0)

        // Pass texture size for edge detection
        var textureSize = SIMD2<Float>(Float(inputTexture.width), Float(inputTexture.height))
        encoder.setFragmentBytes(&textureSize, length: MemoryLayout<SIMD2<Float>>.size, index: 1)

        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
    }
}
