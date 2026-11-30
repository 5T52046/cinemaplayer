//
//  NowPlayingService.swift
//  CinemaPlayer
//
//  锁屏 / 控制中心的正在播放信息与遥控指令
//

import Foundation
import MediaPlayer
import AVFoundation

/// 锁屏与控制中心的「正在播放」卡片。
///
/// 全部基于官方的 MPRemoteCommandCenter + MPNowPlayingInfoCenter，
/// 没有自造通知通道。后台播放能继续出声靠的是 AVAudioSession，
/// 但锁屏要显示标题、进度并能拖动，就必须把信息写进 NowPlaying。
@MainActor
final class NowPlayingService {
    static let shared = NowPlayingService()

    /// 遥控指令回调
    var onPlay: (() -> Void)?
    var onPause: (() -> Void)?
    var onToggle: (() -> Void)?
    var onSeek: ((TimeInterval) -> Void)?
    var onSkip: ((TimeInterval) -> Void)?

    private var isConfigured = false

    private init() {}

    func configure() {
        guard !isConfigured else { return }
        isConfigured = true

        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onPlay?() }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onPause?() }
            return .success
        }

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onToggle?() }
            return .success
        }

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let position = event.positionTime
            Task { @MainActor in self?.onSeek?(position) }
            return .success
        }

        center.skipForwardCommand.isEnabled = true
        center.skipForwardCommand.preferredIntervals = [15]
        center.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onSkip?(15) }
            return .success
        }

        center.skipBackwardCommand.isEnabled = true
        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onSkip?(-15) }
            return .success
        }
    }

    /// 更新锁屏上的展示信息
    func update(title: String, duration: TimeInterval, elapsed: TimeInterval, isPlaying: Bool, rate: Float = 1.0) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyPlaybackDuration: max(duration, 0),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(elapsed, 0),
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? rate : 0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue
        ]
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = rate

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    /// 播放结束时清空，避免锁屏卡片停在最后一帧
    func clear() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    /// 播放器页面关闭时解除回调，避免单例一直持有已销毁的播放服务
    func detachHandlers() {
        onPlay = nil
        onPause = nil
        onToggle = nil
        onSeek = nil
        onSkip = nil
    }
}