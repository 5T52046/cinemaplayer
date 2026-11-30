//
//  AVPlayerService.swift
//  CinemaPlayer
//
//  原生 AVKit 播放服务
//

import Foundation
import AVKit
import Combine

/// 原生播放服务 - 用于 HEVC/H.264/ProRes 等原生支持格式
///
/// 所有状态变更都发生在主线程（时间观察者与 Combine 订阅都指定了 main），
/// 因此不额外标注 @MainActor，以保留在 deinit 中安全移除时间观察者的能力。
final class AVPlayerService: ObservableObject {
    @Published var player: AVPlayer?
    @Published var isPlaying = false
    @Published var currentTime: CMTime = .zero
    @Published var duration: CMTime = .zero
    @Published var playbackProgress: Double = 0.0
    @Published var isReady = false
    @Published var isMuted = false

    /// 播放到结尾的回调（主线程触发）
    var onPlaybackEnded: (() -> Void)?

    private var timeObserver: Any?
    private var cancellables = Set<AnyCancellable>()
    private var endObserver: NSObjectProtocol?

    /// 当前播放速度，rate 会在暂停后丢失，重新 play 时要用它恢复
    private(set) var playbackRate: Float = 1.0

    deinit {
        // deinit 里不能安全读 actor 隔离的属性，用局部引用兜住
        if let observer = timeObserver, let currentPlayer = player {
            currentPlayer.removeTimeObserver(observer)
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
    }

    // MARK: - Setup

    /// 用本地文件创建播放器
    func createPlayer(for url: URL) {
        createPlayer(with: AVURLAsset(url: url))
    }

    /// 用已有 AVAsset 创建播放器（相册资源走这条）
    func createPlayer(with asset: AVAsset) {
        destroyPlayer()

        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        // 换源/首次加载时如果一直等缓冲，会卡在第一帧且点播放没反应
        player.automaticallyWaitsToMinimizeStalling = false
        // 混音场景下不打断其他 App 的音频
        player.isMuted = false
        self.player = player

        observePlayer(player: player, item: item)
    }

    private func observePlayer(player: AVPlayer, item: AVPlayerItem) {
        let interval = CMTime(seconds: 0.25, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        // 同一个 player 只挂一次时间观察者（切换视频会复用 player）
        timeObserver = timeObserver ?? player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self, let player = self.player else { return }
            self.currentTime = time
            // 每 tick 校准：换 item / 重新挂 controller 后 KVO 可能丢失，
            // 会让 UI（播放图标、进度条）和真实播放状态不一致
            let playing = player.timeControlStatus == .playing
            if self.isPlaying != playing { self.isPlaying = playing }
            if let d = player.currentItem?.duration, d.isValid, !d.isIndefinite, self.duration != d {
                self.duration = d
            }
            self.updateProgress()
            // 倍速会在暂停/跳转后被系统重置，播放中持续校正
            if player.timeControlStatus == .playing,
               player.rate != self.playbackRate,
               self.playbackRate > 0 {
                player.rate = self.playbackRate
            }
        }

        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                self?.isPlaying = (status == .playing)
            }
            .store(in: &cancellables)

        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                self?.isReady = (status == .readyToPlay)
            }
            .store(in: &cancellables)

        item.publisher(for: \.duration)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] duration in
                guard duration.isValid, !duration.isIndefinite else { return }
                self?.duration = duration
            }
            .store(in: &cancellables)

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.isPlaying = false
            self.onPlaybackEnded?()
        }
    }

    /// 复用同一个 AVPlayer 只替换播放项。
    /// 切换视频时不能新建 player（会新建 AVPlayerViewController，画面会黑一下），
    /// 也不能新建 service（UI 绑定的状态会跟实际播放脱节）。
    func replaceCurrentItem(with asset: AVAsset) {
        guard let player else {
            createPlayer(with: asset)
            return
        }

        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        cancellables.removeAll()

        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)

        isReady = false
        currentTime = .zero
        duration = .zero
        playbackProgress = 0

        observePlayer(player: player, item: item)
    }

    // MARK: - Transport

    /// 播放
    func play() {
        guard let player else { return }
        // 已经停在「等待起播」状态时，普通 play() 不会再推进，需要强制一次
        if player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
            player.playImmediately(atRate: playbackRate > 0 ? playbackRate : 1)
            return
        }
        // 已经播到结尾时再按播放，从头开始
        if let item = player.currentItem,
           item.duration.isValid,
           currentTime >= item.duration - CMTime(seconds: 0.1, preferredTimescale: 600) {
            player.seek(to: .zero)
        }
        player.play()
        if playbackRate != 1.0 {
            player.rate = playbackRate
        }
    }

    /// 暂停
    func pause() {
        player?.pause()
    }

    /// 切换播放/暂停
    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    /// 设置静音
    func setMuted(_ muted: Bool) {
        isMuted = muted
        player?.isMuted = muted
    }

    /// 强制刷新一帧：AVPlayerViewController 的 view 重新挂载后偶尔画面不更新，
    /// 用零容差 seek 到当前时间可让视频层立刻重绘。
    func nudgeRender() {
        guard let player, player.currentItem != nil else { return }
        let time = player.currentTime()
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// 跳转到指定时间
    func seek(to time: CMTime) {
        guard time.isValid else { return }
        player?.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = time
        updateProgress()
    }

    /// 跳转到进度 (0.0 - 1.0)
    func seek(toProgress progress: Double) {
        let seconds = duration.seconds
        guard seconds.isFinite, seconds > 0 else { return }
        let clamped = min(max(progress, 0), 1)
        seek(to: CMTime(seconds: clamped * seconds, preferredTimescale: 600))
    }

    /// 设置播放速度
    func setRate(_ rate: Float) {
        playbackRate = rate
        if isPlaying {
            player?.rate = rate
        }
    }

    private func updateProgress() {
        let total = duration.seconds
        guard total.isFinite, total > 0 else {
            playbackProgress = 0
            return
        }
        playbackProgress = min(max(currentTime.seconds / total, 0), 1)
    }

    // MARK: - Teardown

    /// 销毁播放器
    func destroyPlayer() {
        if let observer = timeObserver {
            player?.removeTimeObserver(observer)
            timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        cancellables.removeAll()
        isPlaying = false
        isReady = false
        currentTime = .zero
        duration = .zero
        playbackProgress = 0
    }
}