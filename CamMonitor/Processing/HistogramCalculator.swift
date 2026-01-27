import Metal
import CoreVideo

class HistogramCalculator {
    private let device: MTLDevice
    private var computePipeline: MTLComputePipelineState?
    private var histogramBuffer: MTLBuffer?

    init(device: MTLDevice) {
        self.device = device
        setupComputePipeline()
    }

    private func setupComputePipeline() {
        // Create buffer for 256-bin histogram
        histogramBuffer = device.makeBuffer(
            length: 256 * MemoryLayout<UInt32>.size,
            options: .storageModeShared
        )

        // Note: For a production app, we'd create a compute shader to calculate
        // the histogram on the GPU. For now, we'll use CPU-based calculation
        // which is simpler but slightly less performant.
    }

    func calculateHistogram(from pixelBuffer: CVPixelBuffer) -> [Float] {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return Array(repeating: 0, count: 256)
        }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)

        var histogram = [UInt32](repeating: 0, count: 256)

        // Sample every 4th pixel for performance
        let sampleStep = 4
        let pixelData = baseAddress.assumingMemoryBound(to: UInt8.self)

        for y in stride(from: 0, to: height, by: sampleStep) {
            for x in stride(from: 0, to: width, by: sampleStep) {
                let offset = y * bytesPerRow + x * 4

                // BGRA format - calculate luminance
                let b = Float(pixelData[offset])
                let g = Float(pixelData[offset + 1])
                let r = Float(pixelData[offset + 2])

                let luminance = Int(0.299 * r + 0.587 * g + 0.114 * b)
                let clampedLuminance = min(255, max(0, luminance))
                histogram[clampedLuminance] += 1
            }
        }

        // Normalize to 0-1 range
        let maxValue = histogram.max() ?? 1
        return histogram.map { Float($0) / Float(maxValue) }
    }
}
