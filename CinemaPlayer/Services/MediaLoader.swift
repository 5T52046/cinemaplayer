//
//  MediaLoader.swift
//  CinemaPlayer
//
//  相册资源解析与缩略图缓存
//

import Foundation
import Photos
import UIKit
import AVFoundation

// MARK: - 相册资源 -> AVAsset

enum PhotoAssetLoader {
    /// 把 PHAsset 解析成可播放的 AVAsset。
    ///
    /// 相册里的视频没有可直接读取的 URL，必须走 PHImageManager 请求。
    /// 之前的实现拼了一个临时文件路径去播放，文件根本不存在，所以打开就是黑的。
    static func avAsset(for asset: PHAsset) async -> AVAsset? {
        await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.version = .current

            // requestAVAsset 正常只回调一次，但取消/失败分支也要保证 continuation 被 resume
            let once = AssetResumeOnce(continuation)

            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, info in
                let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                if cancelled {
                    once.finish(nil)
                } else {
                    once.finish(avAsset)
                }
            }
        }
    }

    /// 导出到临时文件的 URL，供需要文件路径的场景（VLC、元数据）使用。
    /// 系统相册视频通常是 AVURLAsset，直接返回其 URL；合成资源交给调用方
    /// 走 PHAssetResourceManager 写盘。
    static func exportURL(for asset: PHAsset) async -> URL? {
        await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.version = .current

            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in
                continuation.resume(returning: (avAsset as? AVURLAsset)?.url)
            }
        }
    }
}

// MARK: - 缩略图缓存

enum ThumbnailLoader {
    /// 内存缓存，避免滚动时反复读磁盘
    private static let memoryCache = NSCache<NSString, UIImage>()

    private static func fileName(for storageKey: String) -> String {
        // storageKey 里有 "/" 和 ":"，做一次稳定散列当文件名
        let hash = storageKey.unicodeScalars.reduce(into: UInt64(5381)) { result, scalar in
            result = (result &* 33) &+ UInt64(scalar.value)
        }
        return String(hash, radix: 16)
    }

    static func cachedImage(in directory: URL, for storageKey: String) -> UIImage? {
        let name = fileName(for: storageKey)
        let key = name as NSString
        if let cached = memoryCache.object(forKey: key) {
            return cached
        }

        let url = directory.appendingPathComponent(name)
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        memoryCache.setObject(image, forKey: key)
        return image
    }

    static func store(_ image: UIImage, in directory: URL, for storageKey: String) {
        let name = fileName(for: storageKey)
        let key = name as NSString
        memoryCache.setObject(image, forKey: key)
        guard let data = image.jpegData(compressionQuality: 0.8) else { return }
        try? data.write(to: directory.appendingPathComponent(name), options: .atomic)
    }

    static func remove(in directory: URL, for storageKey: String) {
        let name = fileName(for: storageKey)
        let key = name as NSString
        memoryCache.removeObject(forKey: key)
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
    }

    /// 从 PHAsset 取缩略图，带磁盘缓存
    static func image(for asset: PHAsset, cacheDirectory: URL, storageKey: String) async -> UIImage? {
        if let cached = cachedImage(in: cacheDirectory, for: storageKey) {
            return cached
        }

        let image: UIImage? = await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true

            // requestImage 在部分场景会回调多次，用 once 保住 continuation 只 resume 一次
            let once = ThumbResumeOnce(continuation)

            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: 600, height: 400),
                contentMode: .aspectFill,
                options: options
            ) { result, info in
                // 降质图先到、高清后到时，先跳过降质那张，等高清的
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false

                if cancelled {
                    // 取消后不会再回调，必须在这里 resume，否则 Task 永久挂起
                    once.finish(nil)
                    return
                }
                if degraded { return }
                once.finish(result)
            }
        }

        if let image {
            store(image, in: cacheDirectory, for: storageKey)
        }
        return image
    }
}

/// 保证 continuation 只被 resume 一次（requestImage / requestAVAsset 都可能重复回调）
private final class ThumbResumeOnce {
    private var continuation: CheckedContinuation<UIImage?, Never>?
    private let lock = NSLock()

    init(_ continuation: CheckedContinuation<UIImage?, Never>) {
        self.continuation = continuation
    }

    func finish(_ image: UIImage?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: image)
    }
}

private final class AssetResumeOnce {
    private var continuation: CheckedContinuation<AVAsset?, Never>?
    private let lock = NSLock()

    init(_ continuation: CheckedContinuation<AVAsset?, Never>) {
        self.continuation = continuation
    }

    func finish(_ asset: AVAsset?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: asset)
    }
}