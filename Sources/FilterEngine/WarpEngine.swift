import Foundation
import CoreImage
import CoreGraphics
import CoreTypes

/// 美顏形變 warp（liquify）。
///
/// 實作路線（v1）：把 WarpOperation 清單畫成一張 displacement map
/// （每 op 一個徑向漸層，強度=vector、範圍=radius、衰減=falloff），
/// 再以 CIDisplacementDistortion 採樣。與 Web 版已驗證的
/// 「局部變形＋平滑衰減」語義一致；逐像素 Metal kernel 列為二期精修。
public enum WarpEngine {
    public static func warp(_ image: CIImage, operations: [WarpOperation],
                            context: CIContext = CIContext()) -> CIImage {
        guard !operations.isEmpty else { return image }
        let extent = image.extent
        guard let displacement = displacementMap(operations: operations,
                                                 size: extent.size, context: context) else {
            return image
        }
        guard let filter = CIFilter(name: "CIDisplacementDistortion") else { return image }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(displacement, forKey: "inputDisplacementImage")
        // displacement map 以中灰為零點、±64px 為滿格；scale 需涵蓋最大位移。
        let maxShift = operations.map { op -> Double in
            let vx = (op.vector.first ?? 0) * extent.width
            let vy = (op.vector.last ?? 0) * extent.height
            return hypot(vx, vy)
        }.max() ?? 0
        filter.setValue(max(1, maxShift), forKey: kCIInputScaleKey)
        return (filter.outputImage ?? image).cropped(to: extent)
    }

    /// displacement map：R 通道 = x 位移、G 通道 = y 位移，128 為零點，
    /// 位移正規化到 ±maxShift 範圍後編碼。
    private static func displacementMap(operations: [WarpOperation], size: CGSize,
                                        context: CIContext) -> CIImage? {
        let width = Int(size.width), height = Int(size.height)
        guard width > 0, height > 0 else { return nil }
        var r = [UInt8](repeating: 128, count: width * height)
        var g = [UInt8](repeating: 128, count: width * height)
        let maxShift = max(1, operations.map { op -> Double in
            hypot((op.vector.first ?? 0) * size.width, (op.vector.last ?? 0) * size.height)
        }.max() ?? 1)
        for op in operations {
            let cx = (op.center.first ?? 0.5) * size.width
            // CIImage 座標原點在左下；center 以左上原點的正規化座標存（與 UI 一致），需翻 y。
            let cy = (1 - (op.center.last ?? 0.5)) * size.height
            let radius = max(1, op.radius * size.width)
            let vx = (op.vector.first ?? 0) * size.width
            let vy = -(op.vector.last ?? 0) * size.height
            let falloff = op.falloff
            let x0 = max(0, Int(cx - radius)), x1 = min(width, Int(cx + radius) + 1)
            let y0 = max(0, Int(cy - radius)), y1 = min(height, Int(cy + radius) + 1)
            for y in y0..<y1 {
                for x in x0..<x1 {
                    let dx = Double(x) - cx, dy = Double(y) - cy
                    let dist = hypot(dx, dy)
                    if dist >= radius { continue }
                    let t = dist / radius
                    let w = pow(0.5 + 0.5 * cos(Double.pi * t), 0.5 + falloff)
                    let idx = y * width + x
                    r[idx] = clampByte(Double(r[idx]) + (vx * w / maxShift) * 127)
                    g[idx] = clampByte(Double(g[idx]) + (vy * w / maxShift) * 127)
                }
            }
        }
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            rgba[i * 4] = r[i]
            rgba[i * 4 + 1] = g[i]
            rgba[i * 4 + 2] = 128
        }
        let data = Data(rgba)
        return CIImage(bitmapData: data, bytesPerRow: width * 4,
                       size: CGSize(width: width, height: height),
                       format: .RGBA8,
                       colorSpace: CGColorSpaceCreateDeviceRGB())
    }

    private static func clampByte(_ v: Double) -> UInt8 {
        UInt8(max(0, min(255, v.rounded())))
    }
}
