import Foundation
import AVFoundation
import CoreImage
import CoreTypes

/// 把照片片段預渲染成暫存影片（Ken Burns 在此實體化），讓照片與影片片段
/// 在 composition 裡走同一條路（同 Windows 端「先正規化 segment」設計）。
public enum PhotoSegmentRenderer {
    public static func render(imageURL: URL, duration: Double, kenBurns: Effect?,
                              canvas: CGSize, fps: Double) async throws -> URL {
        guard let cgImage = CIImage(contentsOf: imageURL).flatMap({ image -> CGImage? in
            let context = CIContext()
            return context.createCGImage(image, from: image.extent)
        }) else {
            throw ClipAIError.assetUnreadable(imageURL.lastPathComponent)
        }
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("yingzao-photo-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(canvas.width),
            AVVideoHeightKey: Int(canvas.height),
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(canvas.width),
                kCVPixelBufferHeightKey as String: Int(canvas.height),
            ])
        guard writer.canAdd(input) else { throw ClipAIError.exportFailed("writer cannot add input") }
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let context = CIContext()
        let base = CIImage(cgImage: cgImage)
        let frameCount = max(1, Int(duration * fps))
        let fromScale = kenBurns?.fromScale ?? 1.0
        let toScale = kenBurns?.toScale ?? fromScale
        let anchor = kenBurns?.anchor ?? "center"

        for frame in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            let t = frameCount <= 1 ? 0 : Double(frame) / Double(frameCount - 1)
            let scale = fromScale + (toScale - fromScale) * t
            var image = coverImage(base, canvas: canvas)
            image = zoom(image, scale: scale, anchor: anchor, canvas: canvas)
            guard let pool = adaptor.pixelBufferPool,
                  let buffer = try? pixelBuffer(from: pool) else {
                throw ClipAIError.exportFailed("no pixel buffer")
            }
            context.render(image, to: buffer)
            let pts = CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))
            adaptor.append(buffer, withPresentationTime: pts)
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw ClipAIError.exportFailed(writer.error?.localizedDescription ?? "photo render failed")
        }
        return out
    }

    private static func pixelBuffer(from pool: CVPixelBufferPool) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard status == kCVReturnSuccess, let buffer else {
            throw ClipAIError.exportFailed("pixel buffer pool exhausted")
        }
        return buffer
    }

    /// 等比放大填滿 canvas 並置中裁切。
    private static func coverImage(_ image: CIImage, canvas: CGSize) -> CIImage {
        let extent = image.extent
        let scale = max(canvas.width / extent.width, canvas.height / extent.height)
        var out = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let dx = (canvas.width - out.extent.width) / 2 - out.extent.origin.x
        let dy = (canvas.height - out.extent.height) / 2 - out.extent.origin.y
        out = out.transformed(by: CGAffineTransform(translationX: dx, y: dy))
        return out.cropped(to: CGRect(origin: .zero, size: canvas))
    }

    private static func zoom(_ image: CIImage, scale: Double, anchor: String, canvas: CGSize) -> CIImage {
        guard scale != 1 else { return image }
        let anchorPoint: CGPoint
        switch anchor {
        case "top": anchorPoint = CGPoint(x: canvas.width / 2, y: canvas.height)
        case "bottom": anchorPoint = CGPoint(x: canvas.width / 2, y: 0)
        default: anchorPoint = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
        }
        var transform = CGAffineTransform(translationX: anchorPoint.x, y: anchorPoint.y)
        transform = transform.scaledBy(x: scale, y: scale)
        transform = transform.translatedBy(x: -anchorPoint.x, y: -anchorPoint.y)
        return image.transformed(by: transform)
            .cropped(to: CGRect(origin: .zero, size: canvas))
    }
}
