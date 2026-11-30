//
//  VideoMetadataExtractor.swift
//  CinemaPlayer
//
//  视频元数据提取工具
//

import Foundation
import AVFoundation
import UIKit

struct VideoMetadata {
    var duration: TimeInterval = 0
    var width: Int = 0
    var height: Int = 0
    var frameRate: Float = 0
    var fileSize: Int64 = 0
    var format: VideoFormat = .unknown

    var isValid: Bool {
        duration > 0 || width > 0
    }
}

actor VideoMetadataExtractor {

    /// 提取视频元数据
    func extract(from url: URL) async -> VideoMetadata {
        var metadata = VideoMetadata()

        // 文件大小
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attributes[.size] as? NSNumber {
            metadata.fileSize = size.int64Value
        }

        let asset = AVURLAsset(url: url)

        // 时长
        if let duration = try? await asset.load(.duration) {
            metadata.duration = duration.seconds
        }

        // 视频轨道信息
        guard let videoTrack = try? await asset.loadTracks(withMediaType: .video).first else {
            metadata.format = fallbackFormat(for: url)
            return metadata
        }

        if let naturalSize = try? await videoTrack.load(.naturalSize) {
            let transform = (try? await videoTrack.load(.preferredTransform)) ?? .identity
            // 应用旋转信息，避免竖屏视频宽高颠倒
            let transformed = naturalSize.applying(transform)
            metadata.width = Int(abs(transformed.width).rounded())
            metadata.height = Int(abs(transformed.height).rounded())
        }

        if let frameRate = try? await videoTrack.load(.nominalFrameRate), frameRate > 0 {
            metadata.frameRate = frameRate
        }

        metadata.format = await detectFormat(from: videoTrack) ?? fallbackFormat(for: url)

        return metadata
    }

    /// 检测视频编码格式
    /// AVAssetTrack 没有公开的 codec 属性，编码类型要从 formatDescriptions 的 FourCC 里取。
    private func detectFormat(from track: AVAssetTrack) async -> VideoFormat? {
        guard let formats = try? await track.load(.formatDescriptions),
              let formatDescription = formats.first else {
            return nil
        }

        let subType = CMFormatDescriptionGetMediaSubType(formatDescription)
        return Self.format(forFourCC: subType)
    }

    /// 把 FourCC 转成可读的编码类型
    ///
    /// 直接比较 FourCC 字面量而不是 CMVideoCodecType 常量，避免不同 SDK 版本
    /// 常量缺失（例如 AV1）导致编译失败。
    private static func format(forFourCC code: FourCharCode) -> VideoFormat {
        switch code {
        case Self.fourCC("hvc1"), Self.fourCC("hev1"):
            return .hevc
        case Self.fourCC("avc1"), Self.fourCC("avc3"):
            return .h264
        case Self.fourCC("apch"), Self.fourCC("apcn"), Self.fourCC("apcs"),
             Self.fourCC("apco"), Self.fourCC("ap4h"), Self.fourCC("ap4x"):
            return .proRes
        case Self.fourCC("vp09"):
            return .vp9
        case Self.fourCC("av01"):
            return .av1
        case Self.fourCC("mp4v"):
            return .mpeg4
        default:
            return .unknown
        }
    }

    private static func fourCC(_ string: String) -> FourCharCode {
        string.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
    }

    /// AVFoundation 解不了的时候，按扩展名猜个大概
    private func fallbackFormat(for url: URL) -> VideoFormat {
        switch ContainerFormat.from(url: url) {
        case .mp4, .mov, .m4v, .unknown:
            return .unknown
        default:
            return .unknown
        }
    }

    /// 生成视频缩略图
    func generateThumbnail(from url: URL, at seconds: TimeInterval = 1.0) async -> UIImage? {
        let asset = AVURLAsset(url: url)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 600, height: 400)
        // 允许就近取帧，避免精确 seek 在长 GOP 视频上卡很久
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)

        // 太靠前的帧经常是黑场，从 1 秒处取；短片则取中间
        var target = seconds
        if let duration = try? await asset.load(.duration), duration.seconds > 0 {
            target = min(seconds, max(0, duration.seconds * 0.1))
        }

        do {
            let (image, _) = try await generator.image(at: CMTime(seconds: target, preferredTimescale: 600))
            return UIImage(cgImage: image)
        } catch {
            print("生成缩略图失败: \(error.localizedDescription)")
            return nil
        }
    }
}


/// 按播放位置精确取一帧（用于「返回首页」时的封面，避免闪到片头帧）
enum FrameGrabber {
    static func frame(asset: AVAsset?, at time: CMTime) async -> UIImage? {
        guard let asset else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 900, height: 900)
        // 允许 0.1s 容差，避免长 GOP 视频卡住
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.1, preferredTimescale: 600)

        return await withCheckedContinuation { continuation in
            generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) { _, image, _, _, _ in
                continuation.resume(returning: image.map { UIImage(cgImage: $0) })
            }
        }
    }
}
