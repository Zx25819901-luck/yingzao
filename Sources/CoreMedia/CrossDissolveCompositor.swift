import Foundation
import AVFoundation
import CoreImage
import UIKit
import CoreTypes
import FilterEngine

/// 時間軸指令：每片段一條；轉場片段在其時間軸開頭有 transitionDuration 的
/// 重疊窗，compositor 在窗內把上一軌幀與本軌幀做 cross-dissolve。
public final class TransitionInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    public var timeRange: CMTimeRange
    public var enablePostProcessing: Bool = false
    public var containsTweening: Bool = true
    public var requiredSourceTrackIDs: [NSValue]?
    public var passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid

    /// 本片段所屬的 composition video track index（0/1 交替）。
    public var trackIndex: Int
    public var transitionDuration: Double
    public var filterChain: [FilterStep]

    public init(timeRange: CMTimeRange, trackIndex: Int, transitionDuration: Double,
                filterChain: [FilterStep] = []) {
        self.timeRange = timeRange
        self.trackIndex = trackIndex
        self.transitionDuration = transitionDuration
        self.filterChain = filterChain
        super.init()
    }
}

/// 自訂 compositor：負責轉場混合、片段濾鏡鏈、字幕燒入（皆在幀層完成）。
/// 字幕為專案全域設定，建置 composition 時寫入 static 配置（v1 簡化，見 BUILD-LOG）。
public final class CrossDissolveCompositor: NSObject, AVVideoCompositing {
    public static var currentSubtitles: Subtitles?

    private let ciContext = CIContext()
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    public var sourcePixelBufferAttributes: [String: Any]? = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ]
    public var requiredPixelBufferAttributesForRenderContext: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ]

    public func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    public func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? TransitionInstruction else {
            request.finish(with: NSError(domain: "YingZao", code: -1,
                                         userInfo: [NSLocalizedDescriptionKey: "unknown instruction"]))
            return
        }
        let time = request.compositionTime
        let trackIDs = request.sourceTrackIDs.map { CMPersistentTrackID($0.int32Value) }
        guard trackIDs.count >= 2 else {
            request.finish(with: NSError(domain: "YingZao", code: -2,
                                         userInfo: [NSLocalizedDescriptionKey: "need two tracks"]))
            return
        }
        let currentID = trackIDs[instruction.trackIndex]
        let previousID = trackIDs[1 - instruction.trackIndex]
        guard let currentBuffer = request.sourceFrame(byTrackID: currentID) else {
            request.finishCancelledRequest()
            return
        }
        var image = CIImage(cvPixelBuffer: currentBuffer)

        let elapsed = time.seconds - instruction.timeRange.start.seconds
        if instruction.transitionDuration > 0, elapsed < instruction.transitionDuration,
           let previousBuffer = request.sourceFrame(byTrackID: previousID) {
            let progress = max(0, min(1, elapsed / instruction.transitionDuration))
            let previous = CIImage(cvPixelBuffer: previousBuffer)
            if let blend = CIFilter(name: "CIDissolveTransition") {
                blend.setValue(previous, forKey: kCIInputImageKey)
                blend.setValue(image, forKey: kCIInputTargetImageKey)
                blend.setValue(progress, forKey: kCIInputTimeKey)
                if let out = blend.outputImage { image = out }
            }
        }

        if !instruction.filterChain.isEmpty {
            image = FilterChain.apply(instruction.filterChain, to: image)
        }

        if let subtitles = Self.currentSubtitles, subtitles.burnIn,
           let cue = subtitles.cues.first(where: { time.seconds >= $0.start && time.seconds < $0.end }) {
            image = SubtitleRenderer.overlay(text: cue.text, style: subtitles.style,
                                             over: image, context: ciContext)
        }

        guard let outBuffer = request.renderContext.newPixelBuffer() else {
            request.finish(with: NSError(domain: "YingZao", code: -3,
                                         userInfo: [NSLocalizedDescriptionKey: "no output buffer"]))
            return
        }
        ciContext.render(image, to: outBuffer, bounds: image.extent, colorSpace: colorSpace)
        request.finish(withComposedVideoFrame: outBuffer)
    }
}

/// 字幕文字渲染（CoreText → CIImage 疊加於畫面底部/指定位置）。
public enum SubtitleRenderer {
    public static func overlay(text: String, style: SubtitleStyle?, over image: CIImage,
                               context: CIContext) -> CIImage {
        let extent = image.extent
        let fontSize = CGFloat(style?.fontSize ?? 44)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .bold),
            .foregroundColor: UIColor.white,
            .strokeColor: UIColor.black,
            .strokeWidth: -3.0,
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let line = CTLineCreateWithAttributedString(attributed)
        var width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        width = min(width, extent.width * 0.92)
        let textHeight = fontSize * 1.3
        let y: CGFloat
        switch style?.position ?? "bottom" {
        case "top": y = extent.height - textHeight - extent.height * 0.06
        case "center": y = (extent.height - textHeight) / 2
        default: y = extent.height * 0.06
        }
        let x = (extent.width - width) / 2

        guard let cg = CGContext(data: nil, width: Int(extent.width), height: Int(extent.height),
                                 bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return image
        }
        cg.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, cg)
        guard let textImage = cg.makeImage() else { return image }
        let overlay = CIImage(cgImage: textImage)
        return overlay.composited(over: image)
    }
}
