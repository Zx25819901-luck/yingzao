import Foundation
import Vision
import CoreImage
import CoreTypes

/// Vision 封裝（ARCHITECTURE.md §2.4）：臉部 76 點、人體姿態、人物分割備援。
/// 座標一律正規化 0...1、左上原點（與專案檔/UI 一致），換算集中在此。
public protocol LandmarkProvider: Sendable {
    func faceLandmarks(in image: CGImage) async throws -> [FaceLandmarks]
    func bodyPose(in image: CGImage) async throws -> BodyPose?
    func personMask(in image: CGImage) async throws -> CVPixelBuffer?
}

public struct FaceLandmarks: Sendable {
    /// 全部關鍵點（正規化、左上原點）。
    public var points: [CGPoint]
    public var boundingBox: CGRect
    public var roll: Double?
    /// 具名部位（左上原點正規化座標）。
    public var regions: [String: [CGPoint]]
}

public struct BodyPose: Sendable {
    public var joints: [String: CGPoint]
}

public final class VisionLandmarkProvider: LandmarkProvider, @unchecked Sendable {
    public init() {}

    public func faceLandmarks(in image: CGImage) async throws -> [FaceLandmarks] {
        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        return (request.results ?? []).map { face in
            var regions: [String: [CGPoint]] = [:]
            var all: [CGPoint] = []
            if let landmarks = face.landmarks {
                let named: [(String, VNFaceLandmarkRegion2D?)] = [
                    ("faceContour", landmarks.faceContour),
                    ("leftEye", landmarks.leftEye),
                    ("rightEye", landmarks.rightEye),
                    ("leftEyebrow", landmarks.leftEyebrow),
                    ("rightEyebrow", landmarks.rightEyebrow),
                    ("nose", landmarks.nose),
                    ("noseCrest", landmarks.noseCrest),
                    ("outerLips", landmarks.outerLips),
                    ("innerLips", landmarks.innerLips),
                ]
                for (name, region) in named {
                    guard let region else { continue }
                    // 正規化座標（0...1、左上原點）：normalizedPoints 已是 0...1 左下原點，翻 y。
                    let pts = region.normalizedPoints.map {
                        CGPoint(x: $0.x, y: 1 - $0.y)
                    }
                    regions[name] = pts
                    all.append(contentsOf: pts)
                }
            }
            let bb = face.boundingBox
            return FaceLandmarks(
                points: all,
                boundingBox: CGRect(x: bb.origin.x, y: 1 - bb.origin.y - bb.height,
                                    width: bb.width, height: bb.height),
                roll: face.roll?.doubleValue,
                regions: regions)
        }
    }

    public func bodyPose(in image: CGImage) async throws -> BodyPose? {
        let request = VNDetectHumanBodyPoseRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        guard let observation = request.results?.first else { return nil }
        let points = try observation.recognizedPoints(.all)
        var joints: [String: CGPoint] = [:]
        for (key, point) in points where point.confidence > 0.3 {
            joints[String(describing: key)] = CGPoint(
                x: point.location.x,
                y: 1 - point.location.y)
        }
        return BodyPose(joints: joints)
    }

    public func personMask(in image: CGImage) async throws -> CVPixelBuffer? {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .accurate
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        return request.results?.first?.pixelBuffer
    }

}

/// 美顏形變的部位操作產生器：把臉部關鍵點轉成 WarpOperation 清單
/// （語義對齊美顏修圖室 Web 版：控制點＋局部推拉＋平滑衰減）。
public enum BeautyWarpFactory {
    /// 瘦臉：沿臉部輪廓兩側往內推。strength 0...1。座標皆為正規化（左上原點）。
    public static func slimFace(face: FaceLandmarks, strength: Double) -> [WarpOperation] {
        guard let contour = face.regions["faceContour"], contour.count > 8 else { return [] }
        let mid = contour.count / 2
        let left = contour[contour.count / 4]
        let right = contour[mid + contour.count / 4]
        let push = 0.018 * strength
        return [
            WarpOperation(center: [left.x, left.y], radius: 0.09,
                          vector: [push, 0], falloff: 0.7),
            WarpOperation(center: [right.x, right.y], radius: 0.09,
                          vector: [-push, 0], falloff: 0.7),
        ]
    }

    /// 下顎線收緊：下巴兩側輪廓往內上推。
    public static func jawline(face: FaceLandmarks, strength: Double) -> [WarpOperation] {
        guard let contour = face.regions["faceContour"], contour.count > 10 else { return [] }
        let n = contour.count
        let left = contour[n / 3]
        let right = contour[2 * n / 3]
        let push = 0.014 * strength
        return [
            WarpOperation(center: [left.x, left.y], radius: 0.08,
                          vector: [push, -push * 0.5], falloff: 0.7),
            WarpOperation(center: [right.x, right.y], radius: 0.08,
                          vector: [-push, -push * 0.5], falloff: 0.7),
        ]
    }

    /// 大眼：以眼睛中心為錨，把周圍往外擴（vector 由中心向外，透過負位移取樣達成放大感）。
    public static func enlargeEyes(face: FaceLandmarks, strength: Double) -> [WarpOperation] {
        var ops: [WarpOperation] = []
        for key in ["leftEye", "rightEye"] {
            guard let pts = face.regions[key], !pts.isEmpty else { continue }
            let cx = pts.map(\.x).reduce(0, +) / Double(pts.count)
            let cy = pts.map(\.y).reduce(0, +) / Double(pts.count)
            // 放大以多個小推拉近似：上下眼瞼往外推。
            let push = 0.006 * strength
            ops.append(WarpOperation(center: [cx, cy - 0.012], radius: 0.035,
                                     vector: [0, -push], falloff: 0.8))
            ops.append(WarpOperation(center: [cx, cy + 0.012], radius: 0.035,
                                     vector: [0, push], falloff: 0.8))
        }
        return ops
    }
}
