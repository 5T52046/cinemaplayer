//
//  VideoFormat.swift
//  CinemaPlayer
//
//  视频格式判断
//

import Foundation

/// 实际使用的解码引擎
enum PlaybackEngine {
    case native  // AVPlayer / AVKit
    case vlc     // MobileVLCKit
}

/// 视频编码格式
enum VideoFormat: String {
    case hevc = "HEVC"
    case h264 = "H.264"
    case proRes = "ProRes"
    case vp9 = "VP9"
    case av1 = "AV1"
    case mpeg4 = "MPEG-4"
    case unknown = "Unknown"

    /// 格式图标
    var icon: String {
        switch self {
        case .hevc, .h264, .mpeg4:
            return "video.fill"
        case .proRes:
            return "film.fill"
        case .vp9, .av1:
            return "globe"
        case .unknown:
            return "questionmark.circle"
        }
    }

    /// 格式描述
    var description: String {
        switch self {
        case .hevc:
            return "HEVC (H.265) - 高效编码"
        case .h264:
            return "H.264 - 兼容性佳"
        case .proRes:
            return "ProRes - 专业级"
        case .vp9:
            return "VP9 - Google 编码"
        case .av1:
            return "AV1 - 新一代编码"
        case .mpeg4:
            return "MPEG-4"
        case .unknown:
            return "未知格式"
        }
    }

    /// 是否能交给 AVFoundation 解码
    var isNativelySupported: Bool {
        switch self {
        case .hevc, .h264, .proRes, .mpeg4:
            return true
        case .vp9, .av1, .unknown:
            return false
        }
    }
}

/// 文件容器格式
enum ContainerFormat: String {
    case mp4 = "MP4"
    case mov = "MOV"
    case m4v = "M4V"
    case mkv = "MKV"
    case avi = "AVI"
    case flv = "FLV"
    case webm = "WebM"
    case wmv = "WMV"
    case ts = "TS"
    case unknown = "Unknown"

    /// 从文件扩展名推断
    static func from(url: URL) -> ContainerFormat {
        switch url.pathExtension.lowercased() {
        case "mp4": return .mp4
        case "mov": return .mov
        case "m4v": return .m4v
        case "mkv": return .mkv
        case "avi": return .avi
        case "flv": return .flv
        case "webm": return .webm
        case "wmv": return .wmv
        case "ts", "m2ts", "mts": return .ts
        default: return .unknown
        }
    }

    /// 是否需要第三方解码
    var requiresThirdPartyDecoder: Bool {
        switch self {
        case .mp4, .mov, .m4v:
            return false
        case .mkv, .avi, .flv, .webm, .wmv, .ts, .unknown:
            return true
        }
    }
}