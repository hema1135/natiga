import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import Metal

/// Draws both camera frames into one portrait frame. Use from a single queue.
final class FrameCompositor {
    let size: CGSize
    private let context: CIContext
    private let colorSpace = CGColorSpace(name: CGColorSpace.itur_709)!
    private var pool: CVPixelBufferPool?

    init(size: CGSize = CGSize(width: 1080, height: 1920)) {
        self.size = size
        let options: [CIContextOption: Any] = [.cacheIntermediates: false]
        if let device = MTLCreateSystemDefaultDevice() {
            context = CIContext(mtlDevice: device, options: options)
        } else {
            context = CIContext(options: options)
        }
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: Int(size.width),
            kCVPixelBufferHeightKey: Int(size.height),
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true
        ]
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
    }

    func compose(back: CVPixelBuffer, front: CVPixelBuffer?, layout: SceneLayout) -> CVPixelBuffer? {
        guard let pool else { return nil }
        var output: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output)
        guard let output else { return nil }

        let backImage = turned(CIImage(cvPixelBuffer: back), layout.backTurns)
        let frontImage = front.map { turned(CIImage(cvPixelBuffer: $0), layout.frontTurns) }
        let main = layout.backIsMain ? backImage : frontImage
        let inset = layout.backIsMain ? frontImage : backImage

        let bounds = CGRect(origin: .zero, size: size)
        var canvas = CIImage(color: .black).cropped(to: bounds)
        if let main {
            canvas = fill(main, flipped(layout.mainRect(in: size))).composited(over: canvas)
        }
        if let inset {
            let rect = flipped(layout.insetRect(in: size))
            let picture = fill(inset, rect)
            if layout.mode == .pictureInPicture {
                let border = roundedRect(rect.insetBy(dx: -5, dy: -5), radius: 41).composited(over: canvas)
                let blend = CIFilter.blendWithMask()
                blend.inputImage = picture
                blend.backgroundImage = border
                blend.maskImage = roundedRect(rect, radius: 36)
                canvas = blend.outputImage ?? picture.composited(over: canvas)
            } else {
                canvas = picture.composited(over: canvas)
            }
        }

        context.render(canvas, to: output, bounds: bounds, colorSpace: colorSpace)
        for (key, value) in [
            (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
            (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        ] {
            CVBufferSetAttachment(output, key, value, .shouldPropagate)
        }
        return output
    }

    /// Core Image's origin is bottom-left; layouts use top-left.
    private func flipped(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height)
    }

    private func turned(_ image: CIImage, _ turns: Int) -> CIImage {
        let orientations: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
        return image.oriented(orientations[turns % 4])
    }

    private func fill(_ image: CIImage, _ rect: CGRect) -> CIImage {
        let e = image.extent
        let scale = max(rect.width / e.width, rect.height / e.height)
        return image
            .transformed(by: CGAffineTransform(translationX: -e.midX, y: -e.midY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: rect.midX, y: rect.midY))
            .cropped(to: rect)
    }

    private func roundedRect(_ rect: CGRect, radius: Float) -> CIImage {
        let filter = CIFilter.roundedRectangleGenerator()
        filter.extent = rect
        filter.radius = radius
        filter.color = .white
        return filter.outputImage ?? CIImage(color: .white).cropped(to: rect)
    }
}
