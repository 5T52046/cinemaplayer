//
//  VideoItem.swift
//  CinemaPlayer
//
//  视频数据模型
//

import Foundation
import UIKit
import Photos

/// 视频来源类型
enum VideoSource {
    case photoLibrary(PHAsset)  // 相册
    case fileSystem(URL)        // 文件系统
}

/// 视频数据模型
struct VideoItem: Identifiable, Hashable {
    let id: UUID
    let source: VideoSource

    // 元数据
    var title: String
    var duration: TimeInterval = 0
    var creationDate: Date?
    var fileSize: Int64?
    var width: Int?
    var height: Int?
    var frameRate: Float?

    // 格式信息
    var format: VideoFormat = .unknown

    /// 列表缩略图。只在内存里，不参与持久化；
    /// 磁盘缓存由 ThumbnailLoader 按 storageKey 管理。
    var thumbnail: UIImage?

    /// 来自哪个导入文件夹（顶层文件夹名），单文件导入/相册视频为 nil
    var folderName: String?

    /// 外部引用标识：文件 bookmark 的 id，或 "文件夹bookmarkID|相对路径"。
    /// 为空表示旧版本复制进沙盒的文件。
    var referenceKey: String?

    init(id: UUID = UUID(), source: VideoSource, title: String = "") {
        self.id = id
        self.source = source
        self.title = title
    }

    // MARK: - Identity

    /// 跨启动稳定的标识，用于持久化播放进度、缓存缩略图。
    /// 注意不能用 `id`，因为它每次加载视频列表都会重新生成。
    var storageKey: String {
        switch source {
        case .photoLibrary(let asset):
            return "ph:" + asset.localIdentifier
        case .fileSystem(let url):
            return "file:" + url.path
        }
    }

    /// 本地文件地址。相册资源没有稳定的文件地址，需要走 PHImageManager 导出。
    var fileURL: URL? {
        if case .fileSystem(let url) = source { return url }
        return nil
    }

    var photoAsset: PHAsset? {
        if case .photoLibrary(let asset) = source { return asset }
        return nil
    }

    // MARK: - Display Strings

    /// 格式化时长显示 (01:23:45)
    var durationString: String {
        let hours = Int(duration) / 3600
        let minutes = Int(duration) % 3600 / 60
        let seconds = Int(duration) % 60

        if hours > 0 {
            return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
        } else {
            return String(format: "%02d:%02d", minutes, seconds)
        }
    }

    /// 格式化文件大小
    var fileSizeString: String {
        guard let size = fileSize else { return "" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: size)
    }

    /// 分辨率字符串 (4K / 1080p / 720p)
    var resolutionString: String {
        guard let w = width, let h = height, w > 0, h > 0 else { return "" }

        // 竖屏视频比较长边
        let longSide = max(w, h)
        if longSide >= 3840 {
            return "4K"
        } else if longSide >= 1920 {
            return "1080p"
        } else if longSide >= 1280 {
            return "720p"
        } else {
            return "\(w)×\(h)"
        }
    }

    /// 帧率字符串
    var frameRateString: String {
        guard let rate = frameRate, rate > 0 else { return "" }
        return "\(Int(rate.rounded())) fps"
    }

    /// 播放时使用的解码引擎
    var playbackEngine: PlaybackEngine {
        // 相册资源一定是系统可解码的编码（HEVC / H.264 / ProRes）
        switch source {
        case .photoLibrary:
            return .native
        case .fileSystem(let url):
            let container = ContainerFormat.from(url: url)
            if container.requiresThirdPartyDecoder { return .vlc }
            // MP4/MOV 里也可能装 VP9 / AV1，交给 VLC 更稳
            if format == .vp9 || format == .av1 { return .vlc }
            return .native
        }
    }

    /// 是否由第三方解码器播放
    var isNativeFormat: Bool {
        playbackEngine == .native
    }

    // MARK: - Hashable

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: VideoItem, rhs: VideoItem) -> Bool {
        lhs.id == rhs.id
    }
}


// MARK: - 按钮暗层强度

/// HIG（Materials › Liquid Glass）：clear 玻璃压在媒体上时，若背景偏亮应加
/// 35% 黑色暗层，背景够暗则不加。这里按缩略图底部 1/3（按钮所在区域）的
/// 平均亮度算出 0…0.35 的连续暗层强度，结果按 storageKey 缓存。
enum ButtonDimResolver {
    private static var cache: [String: Double] = [:]

    static func dim(for video: VideoItem) -> Double {
        if let cached = cache[video.storageKey] { return cached }
        let value = video.thumbnail.map { dim(for: $0) } ?? 0
        cache[video.storageKey] = value
        return value
    }

    private static func dim(for image: UIImage) -> Double {
        guard let cg = image.cgImage else { return 0 }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let cropRect = CGRect(x: 0, y: h * 2 / 3, width: w, height: h / 3)
        guard let crop = cg.cropping(to: cropRect) else { return 0 }

        var pixel = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(
            data: &pixel, width: 1, height: 1,
            bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return 0 }
        ctx.interpolationQuality = .medium
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))

        let r = Double(pixel[0]) / 255
        let g = Double(pixel[1]) / 255
        let b = Double(pixel[2]) / 255
        let luminance = 0.299 * r + 0.587 * g + 0.114 * b
        let t = min(max((luminance - 0.45) / 0.55, 0), 1)
        return t * 0.35
    }
}


/// 相册视频是否在视频库里显示（已导入项目里可整组移除/恢复）
enum PhotoLibraryVisibility {
    private static let key = "showPhotoLibraryVideos"

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            NotificationCenter.default.post(name: .photoLibraryVisibilityChanged, object: nil)
        }
    }
}

extension Notification.Name {
    static let photoLibraryVisibilityChanged = Notification.Name("photoLibraryVisibilityChanged")
}
