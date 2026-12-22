import Foundation
import CoreImage
import CoreTypes

/// Core Image 濾鏡鏈（修圖調色＋片段濾鏡共用）。
/// FilterStep.kind 與 Windows 端 photo.py 的對照表一致（雙平台同語義）：
/// exposure{ev} / vibrance{amount} / warmth{amount} / vignette{amount} /
/// contrast{amount} / sharpen{amount}。
public enum FilterChain {
    public static func apply(_ chain: [FilterStep], to image: CIImage) -> CIImage {
        var out = image
        for step in chain {
            out = applyStep(step, to: out) ?? out
        }
        return out
    }

    public static func applyStep(_ step: FilterStep, to image: CIImage) -> CIImage? {
        let p = step.params
        switch step.kind {
        case "exposure":
            return filter("CIExposureAdjust", image: image,
                          params: [kCIInputEVKey: p["ev"] ?? 0])
        case "vibrance":
            return filter("CIVibrance", image: image,
                          params: ["inputAmount": p["amount"] ?? 0])
        case "warmth":
            // 以溫度/色調近似：正 amount 往暖色推。
            let amount = p["amount"] ?? 0
            return filter("CITemperatureAndTint", image: image, params: [
                "inputNeutral": CIVector(x: 6500 - CGFloat(amount) * 1200, y: 0),
                "inputTargetNeutral": CIVector(x: 6500, y: 0),
            ])
        case "vignette":
            return filter("CIVignette", image: image, params: [
                kCIInputIntensityKey: (p["amount"] ?? 0) * 1.5,
                kCIInputRadiusKey: 1.2,
            ])
        case "contrast":
            return filter("CIColorControls", image: image, params: [
                kCIInputContrastKey: 1 + (p["amount"] ?? 0),
            ])
        case "sharpen":
            return filter("CISharpenLuminance", image: image, params: [
                kCIInputSharpnessKey: (p["amount"] ?? 0) * 1.2,
            ])
        default:
            return nil
        }
    }

    private static func filter(_ name: String, image: CIImage,
                               params: [String: Any]) -> CIImage? {
        guard let f = CIFilter(name: name) else { return nil }
        f.setValue(image, forKey: kCIInputImageKey)
        for (k, v) in params { f.setValue(v, forKey: k) }
        return f.outputImage
    }
}
