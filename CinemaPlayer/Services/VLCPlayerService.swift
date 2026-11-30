//
//  VLCPlayerService.swift
//  CinemaPlayer
//
//  VLC 播放服务 - 支持更多格式
//

import Foundation
import UIKit
import Combine

#if canImport(MobileVLCKit)
import MobileVLCKit
#endif

/// VLC 播放服务 - 用于 MKV/AVI/FLV 等非原生格式
///
/// VLCMediaPlayer 的回调来自内部解码线程，所有 `@Published` 更新都切回主线程。
final class VLCPlayerService: NSObject, ObservableObject {

    @Published var isPlaying = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var playbackProgress: Double = 0.0
    @Published var isReady = false
    @Published var isMuted = false
    @Published var errorMessage: String?

    /// 播放到结尾的回调
    var onPlaybackEnded: (() -> Void)?

    #if canImport(MobileVLCKit)
    private var mediaPlayer: VLCMediaPlayer?
    #endif

    private weak var displayView: UIView?
    private var playbackRate: Float = 1.0
    /// 播放器还没绑定到 UIView 时收到的 play 请求，等 drawable 就绪后再执行
    private var pendingPlay = false

    // MARK: - Setup

    /// 创建播放器并把 video output 绑定到指定 view
    func createPlayer(for url: URL, in view: UIView) {
        #if canImport(MobileVLCKit)
        // destroyPlayer 会清掉 pendingPlay，这里先记下来，绑定完成后补播
        let shouldAutoPlay = pendingPlay || isPlaying

        destroyPlayer()

        displayView = view

        let player = VLCMediaPlayer()
        player.delegate = self
        // 关键：没有 drawable 时 VLC 只解码不出画，UI 上就是一片黑
        player.drawable = view
        player.scaleFactor = 0

        let media = VLCMedia(url: url)
        // 打开网络文件时不预缓冲太激进，本地文件立即开始
        media.addOptions([
            "network-caching": 1500,
            "clock-jitter": 0,
            "clock-synchro": 0
        ])
        player.media = media

        mediaPlayer = player

        if shouldAutoPlay {
            play()
        }
        #endif
    }

    // MARK: - Transport

    func play() {
        #if canImport(MobileVLCKit)
        guard let mediaPlayer else {
            // cell 还没渲染出来，先记下，等 drawable 绑定后自动播
            pendingPlay = true
            return
        }
        if mediaPlayer.state == .ended {
            mediaPlayer.stop()
        }
        // 状态变化是异步的，这里先乐观置 true，正常播放后 delegate 会再校正一次
        isPlaying = true
        mediaPlayer.play()
        if playbackRate != 1.0 {
            mediaPlayer.rate = playbackRate
        }
        #endif
    }

    func pause() {
        #if canImport(MobileVLCKit)
        pendingPlay = false
        mediaPlayer?.pause()
        #endif
    }

    func togglePlayPause() {
        #if canImport(MobileVLCKit)
        guard let mediaPlayer else { return }
        switch mediaPlayer.state {
        case .playing, .buffering, .opening:
            mediaPlayer.pause()
        case .paused, .stopped, .ended:
            play()
        default:
            play()
        }
        #endif
    }

    /// 设置静音
    func setMuted(_ muted: Bool) {
        #if canImport(MobileVLCKit)
        isMuted = muted
        mediaPlayer?.audio?.isMuted = muted
        #endif
    }

    /// 跳转到指定时间（秒）
    func seek(to seconds: Double) {
        #if canImport(MobileVLCKit)
        guard let mediaPlayer, duration > 0 else { return }
        let clamped = min(max(seconds, 0), duration)
        // VLCTime(int:) 的单位是毫秒，不是秒
        mediaPlayer.time = VLCTime(int: Int32(clamped * 1000))
        currentTime = clamped
        playbackProgress = clamped / duration
        #endif
    }

    /// 跳转到进度 (0.0 - 1.0)
    func seek(toProgress progress: Double) {
        #if canImport(MobileVLCKit)
        guard let mediaPlayer else { return }
        let clamped = min(max(progress, 0), 1)
        // position 直接接受 0...1，比换算秒数更稳
        mediaPlayer.position = Float(clamped)
        if duration > 0 {
            currentTime = clamped * duration
        }
        playbackProgress = clamped
        #endif
    }

    /// 设置播放速度
    func setRate(_ rate: Float) {
        playbackRate = rate
        #if canImport(MobileVLCKit)
        if isPlaying {
            mediaPlayer?.rate = rate
        }
        #endif
    }

    // MARK: - Teardown

    /// 销毁播放器
    func destroyPlayer() {
        #if canImport(MobileVLCKit)
        mediaPlayer?.stop()
        mediaPlayer?.delegate = nil
        mediaPlayer?.drawable = nil
        mediaPlayer = nil
        #endif

        displayView = nil
        isPlaying = false
        isReady = false
        currentTime = 0
        duration = 0
        playbackProgress = 0
    }

    // MARK: - State Sync

    #if canImport(MobileVLCKit)
    private func syncState() {
        guard let player = mediaPlayer else { return }

        let state = player.state
        let playing = (state == .playing || state == .buffering)
        if isPlaying != playing {
            isPlaying = playing
        }

        let length = Double(player.media?.length.intValue ?? 0) / 1000.0
        if length > 0 {
            if abs(length - duration) > 0.5 {
                duration = length
            }
            if !isReady { isReady = true }
        }

        let time = Double(player.time.intValue) / 1000.0
        if time >= 0, abs(time - currentTime) > 0.1 {
            currentTime = time
            if duration > 0 {
                playbackProgress = min(max(time / duration, 0), 1)
            }
        }
    }
    #endif
}

// MARK: - VLCMediaPlayerDelegate

#if canImport(MobileVLCKit)
extension VLCPlayerService: VLCMediaPlayerDelegate {

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        // 回调在 VLC 内部线程
        DispatchQueue.main.async { [weak self] in
            guard let self, let player = self.mediaPlayer else { return }

            switch player.state {
            case .playing:
                self.isPlaying = true
                self.isReady = true
            case .paused, .stopped:
                self.isPlaying = false
            case .ended:
                self.isPlaying = false
                self.playbackProgress = 1.0
                self.currentTime = self.duration
                self.onPlaybackEnded?()
            case .error:
                self.isPlaying = false
                self.errorMessage = "VLC 无法解码该视频"
            default:
                break
            }
            self.syncState()
        }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        // 用 VLC 自己的时间通知代替 Timer 轮询
        DispatchQueue.main.async { [weak self] in
            self?.syncState()
        }
    }
}
#endif