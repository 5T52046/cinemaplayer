//
//  VideoPlayerView.swift
//  CinemaPlayer
//
//  视频播放器视图 - 影院风格全屏播放
//

import SwiftUI
import UIKit
import AVKit
import Combine

@MainActor
struct VideoPlayerView: View {
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var videoManager: VideoManager

    let video: VideoItem

    @State private var showControls = true
    @State private var favorites: Set<String> = FavoriteStore.load()
    @State private var playbackRate: Float = 1.0
    @State private var loadError: String?
    @State private var isReady = false

    @StateObject private var avService: AVPlayerService

    let transitionImage: UIImage?

    @State private var showTransitionImage = true
    private var isContinuingExistingPlayer: Bool { avService.player != nil }

    init(video: VideoItem, sharedAVService: AVPlayerService? = nil, transitionImage: UIImage? = nil) {
        self.video = video
        self.transitionImage = transitionImage
        _avService = StateObject(wrappedValue: sharedAVService ?? AVPlayerService())
    }
    @StateObject private var vlcService = VLCPlayerService()

    @State private var controlsTask: Task<Void, Never>?
    @State private var progressSaveTask: Task<Void, Never>?
    @State private var lastSavedProgress: Double = 0
    @State private var hasAppliedResume = false
    /// 手势拖动时的临时进度，松手才提交给播放器
    @State private var dragProgress: Double = 0
    @State private var isDraggingProgress = false

    private var useNativePlayer: Bool {
        video.playbackEngine == .native
    }

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()

            playerSurface

            // 转场冻结帧：盖住新播放器视图挂载的空窗，0.4s 后淡出
            if showTransitionImage, let transitionImage {
                Image(uiImage: transitionImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemBackground))
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            // 手势层：左半屏上下滑调亮度、右半屏调音量、横向滑调进度，
            // 单击显隐控制层。官方没有对应的系统组件，这是规格文档要求的能力。
            PlaybackGestureOverlay(
                progress: Binding(
                    get: { isDraggingProgress ? dragProgress : progress },
                    set: { dragProgress = $0; isDraggingProgress = true }
                ),
                duration: duration,
                onCommit: { value in
                    seek(toProgress: value)
                    isDraggingProgress = false
                    startControlsTimer()
                },
                onTap: { toggleControls() }
            )
            .ignoresSafeArea()

            if !isReady && loadError == nil {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.cyan)
            }

            if let loadError {
                errorView(loadError)
            }

            if showControls {
                controlOverlay
                    .transition(.opacity)
            }
        }
        .statusBar(hidden: !showControls)
        .onAppear {
            AudioSessionManager.activate()
            restoreSettings()
            if useNativePlayer, avService.player != nil { isReady = true }
            preparePlayer()
            if !isContinuingExistingPlayer {
                startPlayback()
            }
            startControlsTimer()
            configureNowPlaying()

        }
        .background {
            // 用转场协调器拿到「弹出动画真正结束」的回调，再续播
            TransitionCoordinatorReader {
                withAnimation(.easeOut(duration: 0.2)) {
                    showTransitionImage = false
                }
                if isContinuingExistingPlayer { startPlayback() }
            }
            .frame(width: 0, height: 0)
        }
        .onDisappear {
            saveProgress(force: true)
            cleanupPlayer()
            NowPlayingService.shared.detachHandlers()
            NowPlayingService.shared.clear()
            AudioSessionManager.deactivate()
            forcePortraitIfNeeded()
        }
        .onChange(of: isPlayerReady) { ready in
            guard ready else { return }
            withAnimation(.easeOut(duration: 0.2)) { isReady = true }
            if !isContinuingExistingPlayer { applyResumeIfNeeded() }
            // 相册视频是异步导出的，onAppear 时 player 还不存在，
            // 就绪后补一次 play（对已经播起来的情况是空操作）
            if !isContinuingExistingPlayer { startPlayback() }
        }
        .onChange(of: vlcErrorMessage) { message in
            if let message { loadError = message }
        }
        .onChange(of: isPlaying) { playing in
            NowPlayingService.shared.update(
                title: video.title,
                duration: duration,
                elapsed: currentTime,
                isPlaying: playing,
                rate: playbackRate
            )
        }
    }

    // MARK: - Now Playing

    /// 锁屏 / 控制中心的官方遥控接口
    private func configureNowPlaying() {
        let service = NowPlayingService.shared
        service.configure()

        service.onPlay = { togglePlayIfPaused() }
        service.onPause = { pauseIfPlaying() }
        service.onToggle = { togglePlayPause() }
        service.onSeek = { seconds in
            if useNativePlayer {
                avService.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
            } else {
                vlcService.seek(to: seconds)
            }
        }
        service.onSkip = { delta in
            let target = max(0, min(currentTime + delta, max(duration, 0)))
            if useNativePlayer {
                avService.seek(to: CMTime(seconds: target, preferredTimescale: 600))
            } else {
                vlcService.seek(to: target)
            }
        }

        service.update(
            title: video.title,
            duration: duration,
            elapsed: currentTime,
            isPlaying: isPlaying,
            rate: playbackRate
        )
    }

    private func togglePlayIfPaused() {
        guard !isPlaying else { return }
        togglePlayPause()
    }

    private func pauseIfPlaying() {
        guard isPlaying else { return }
        togglePlayPause()
    }

    // MARK: - Player Surface

    @ViewBuilder
    private var playerSurface: some View {
        if useNativePlayer {
            if let player = avService.player {
                ZStack {
                    // 背景用同一视频的缩略图做模糊铺底，避免黑边且不裁切画面
                    blurredBackdrop

                    SharedVideoSurface(player: player, videoGravity: .resizeAspect)
                        .clipped()
                }
                .ignoresSafeArea()
            } else {
                Color(.systemBackground)
            }
        } else {
            // VLC 的 video output 必须绑定到具体的 UIView，否则只有声音没有画面
            VLCPlayerView(service: vlcService, url: video.fileURL)
                .ignoresSafeArea()
        }
    }

    /// 完整展示视频（aspectFit），空出来的区域用同一视频画面模糊填充
    @ViewBuilder
    private var blurredBackdrop: some View {
        if let image = video.thumbnail {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .scaleEffect(1.15)
                .blur(radius: 40, opaque: true)
                .overlay(Color.black.opacity(0.12))
                .clipped()
                .ignoresSafeArea()
        } else {
            Color(.systemBackground).ignoresSafeArea()
        }
    }

    // MARK: - Error

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 44))
                .foregroundColor(.orange)

            Text(message)
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.85))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button("返回") { dismiss() }
                .foregroundColor(.cyan)
        }
    }

    // MARK: - Control Overlay（Figma 378-2566 竖屏 / 378-2526 横屏）

    private var controlOverlay: some View {
        GeometryReader { geo in
            if geo.size.width > geo.size.height {
                landscapeControls
            } else {
                portraitControls
            }
        }
    }

    private var portraitControls: some View {
        VStack(spacing: 0) {
            HStack {
                circleButton(systemName: "chevron.left") { exitPlayer() }
                Spacer()
            }
            .padding(.horizontal, 24)
            .padding(.top, 10)

            Spacer()

            VStack(spacing: 36) {
                progressCapsule(spacing: 10)

                HStack {
                    circleButton(systemName: isFavorite ? "heart.fill" : "heart") {
                        toggleFavorite()
                    }
                    Spacer()
                    circleButton(systemName: "rectangle.portrait.rotate") {
                        toggleOrientation()
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        }
    }

    private var landscapeControls: some View {
        VStack(spacing: 0) {
            ZStack {
                HStack {
                    circleButton(systemName: "chevron.left") { exitPlayer() }
                    Spacer()
                    moreMenu
                }

                titlePill
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)

            Spacer()

            HStack(spacing: 12) {
                progressCapsule(spacing: 10)

                circleButton(systemName: isFavorite ? "heart.fill" : "heart") {
                    toggleFavorite()
                }

                circleButton(systemName: "rectangle.landscape.rotate") {
                    toggleOrientation()
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        }
    }

    // MARK: Player controls

    private func progressCapsule(spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            Button {
                togglePlayPause()
                startControlsTimer()
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.black)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Slider(
                value: Binding(
                    get: { isDraggingProgress ? dragProgress : progress },
                    set: { value in
                        dragProgress = value
                        isDraggingProgress = true
                    }
                ),
                in: 0...1,
                onEditingChanged: { editing in
                    guard !editing else { return }
                    seek(toProgress: dragProgress)
                    isDraggingProgress = false
                    startControlsTimer()
                }
            )
            .tint(Color.black.opacity(0.5))

            Button {
                toggleMute()
            } label: {
                Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.black)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .frame(height: 48)
        .liquidGlassButton(in: Capsule())
    }

    private var titlePill: some View {
        Text(video.title.isEmpty ? "视频名称" : video.title)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(Color.black)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 18)
            .frame(height: 50)
            .liquidGlassButton(in: Capsule())
    }

    private var moreMenu: some View {
        Menu {
            ForEach([0.5, 1.0, 1.25, 1.5, 2.0] as [Float], id: \.self) { rate in
                Button {
                    setPlaybackRate(rate)
                } label: {
                    if playbackRate == rate {
                        Label(rateText(rate), systemImage: "checkmark")
                    } else {
                        Text(rateText(rate))
                    }
                }
            }

            Divider()

            Button(role: .destructive) {
                exitPlayer()
            } label: {
                Label("关闭", systemImage: "xmark")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.black)
                .frame(width: 50, height: 50)
                .liquidGlassButton(in: Circle())
        }
    }

    private func circleButton(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.black)
                .frame(width: 50, height: 50)
                .liquidGlassButton(in: Circle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - State Bridges

    private var isPlaying: Bool {
        useNativePlayer ? avService.isPlaying : vlcService.isPlaying
    }

    private var currentTime: Double {
        useNativePlayer ? avService.currentTime.seconds : vlcService.currentTime
    }

    private var duration: Double {
        let value = useNativePlayer ? avService.duration.seconds : vlcService.duration
        return value.isFinite ? value : 0
    }

    private var progress: Double {
        let value = useNativePlayer ? avService.playbackProgress : vlcService.playbackProgress
        return value.isFinite ? min(max(value, 0), 1) : 0
    }

    /// 播放器是否已就绪。用计算属性 + onChange 订阅，
    /// 比在 body 里造新的 AnyPublisher 传给 onReceive 更稳定。
    private var vlcErrorMessage: String? {
        vlcService.errorMessage
    }

    /// 播放器就绪（相册视频要等导出完成，VLC 要等 drawable 绑定）
    private var isPlayerReady: Bool {
        useNativePlayer ? avService.isReady : vlcService.isReady
    }

    // MARK: - Setup

    private func restoreSettings() {
        let stored = UserDefaults.standard.double(forKey: "defaultPlaybackRate")
        playbackRate = stored > 0 ? Float(stored) : 1.0
    }

    private func preparePlayer() {
        if useNativePlayer {
            // 从首页卡片进入时复用正在播放的 player，避免黑屏/重新加载
            if avService.player != nil {
                avService.setRate(playbackRate)
                avService.onPlaybackEnded = { Task { @MainActor in autoPlayNextIfNeeded() } }
                return
            }
            switch video.source {
            case .photoLibrary(let asset):
                // 相册视频必须通过 PHImageManager 导出成 AVAsset
                Task {
                    if let asset = await PhotoAssetLoader.avAsset(for: asset) {
                        avService.createPlayer(with: asset)
                    } else {
                        loadError = "无法读取相册中的这个视频"
                    }
                }
            case .fileSystem(let url):
                guard FileManager.default.fileExists(atPath: url.path) else {
                    loadError = "文件已被移动或删除"
                    return
                }
                avService.createPlayer(for: url)
            }

            avService.setRate(playbackRate)
            avService.onPlaybackEnded = { Task { @MainActor in autoPlayNextIfNeeded() } }

        } else {
            guard let url = video.fileURL, FileManager.default.fileExists(atPath: url.path) else {
                loadError = "文件已被移动或删除"
                return
            }
            // 真正的 player 在 VLCPlayerView.makeUIView 里创建（需要 UIView 作为 drawable）
            vlcService.setRate(playbackRate)
            vlcService.onPlaybackEnded = { Task { @MainActor in autoPlayNextIfNeeded() } }
        }
    }

    private func startPlayback() {
        if useNativePlayer {
            avService.play()
        } else {
            vlcService.play()
        }
        startProgressSaveTimer()
    }

    /// 就绪后跳到上次位置；只做一次，避免每次 ready 抖动都重新 seek
    private func applyResumeIfNeeded() {
        guard hasAppliedResume == false else { return }

        let remembered = UserDefaults.standard.object(forKey: "rememberProgress") as? Bool ?? true
        guard remembered else { hasAppliedResume = true; return }

        let saved = PlaybackProgressStore.shared.resumablePosition(forKey: video.storageKey)
        guard saved > 0 else { hasAppliedResume = true; return }

        hasAppliedResume = true

        if useNativePlayer {
            avService.seek(to: CMTime(seconds: saved, preferredTimescale: 600))
        } else {
            vlcService.seek(to: saved)
        }
        lastSavedProgress = saved
    }

    private func togglePlayPause() {
        if useNativePlayer {
            avService.togglePlayPause()
        } else {
            vlcService.togglePlayPause()
        }
    }

    private func seek(toProgress newProgress: Double) {
        if useNativePlayer {
            avService.seek(toProgress: newProgress)
        } else {
            vlcService.seek(toProgress: newProgress)
        }
    }

    private func setPlaybackRate(_ rate: Float) {
        playbackRate = rate
        UserDefaults.standard.set(Double(rate), forKey: "defaultPlaybackRate")
        if useNativePlayer {
            avService.setRate(rate)
        } else {
            vlcService.setRate(rate)
        }
        startControlsTimer()
    }

    private func rateText(_ rate: Float) -> String {
        rate == 1.0 ? "1.0x 正常速度" : String(format: "%.2gx", rate)
    }

    // MARK: - Favorites / Mute / Rotation

    private var isFavorite: Bool {
        favorites.contains(video.storageKey)
    }

    private func toggleFavorite() {
        if favorites.contains(video.storageKey) {
            favorites.remove(video.storageKey)
        } else {
            favorites.insert(video.storageKey)
        }
        FavoriteStore.save(favorites)
    }

    private var isMuted: Bool {
        useNativePlayer ? avService.isMuted : vlcService.isMuted
    }

    private func toggleMute() {
        if useNativePlayer {
            avService.setMuted(!avService.isMuted)
        } else {
            vlcService.setMuted(!vlcService.isMuted)
        }
    }

    /// 在竖屏与横屏之间主动切换；用户手动转手机依然有效。
    private func toggleOrientation() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { return }

        let target: UIInterfaceOrientationMask = scene.interfaceOrientation.isLandscape
            ? .portrait
            : .landscapeRight

        scene.requestGeometryUpdate(.iOS(interfaceOrientations: target))
        scene.windows.first(where: \.isKeyWindow)?
            .rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }

    // MARK: - Orientation / Exit

    /// 退出播放器：如果当前是横屏，先请求切回竖屏，等转完再关闭，
    /// 避免退回列表后整个 App 还停在横屏。
    private func exitPlayer() {
        if isLandscapeNow {
            forcePortraitIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                dismiss()
            }
        } else {
            dismiss()
        }
    }

    private var isLandscapeNow: Bool {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { return false }
        return scene.interfaceOrientation.isLandscape
    }

    private func forcePortraitIfNeeded() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { return }

        guard scene.interfaceOrientation.isLandscape else { return }

        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        scene.windows.first(where: \.isKeyWindow)?
            .rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }

    // MARK: - Progress Persistence

    private func startProgressSaveTimer() {
        progressSaveTask?.cancel()
        progressSaveTask = Task { @MainActor in
            // 每 5 秒记一次进度。用 Task 而不是 Timer：视图消失时
            // cancel 就会一起停掉，不会留下悬挂的回调。
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5 * 1_000_000_000)
                guard !Task.isCancelled else { return }
                saveProgress()
            }
        }
    }

    private func saveProgress(force: Bool = false) {
        guard UserDefaults.standard.object(forKey: "rememberProgress") as? Bool ?? true else { return }

        let seconds = currentTime
        let total = duration
        guard total > 1, seconds > 0 else { return }
        guard force || abs(seconds - lastSavedProgress) >= 3 else { return }

        lastSavedProgress = seconds
        PlaybackProgressStore.shared.save(seconds: seconds, duration: total, forKey: video.storageKey)
    }

    private func autoPlayNextIfNeeded() {
        showControls = true
        // 单页播放器没有播放队列，播完停在结尾并把控制层亮出来，
        // 用户可以在列表里选下一个。真正的连播在竖向流里实现。
    }

    // MARK: - Controls Visibility

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.2)) {
            showControls.toggle()
        }

        if showControls {
            startControlsTimer()
        } else {
            controlsTask?.cancel()
        }
    }

    private func startControlsTimer() {
        controlsTask?.cancel()
        controlsTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, isPlaying else { return }
            withAnimation {
                showControls = false
            }
        }
    }

    private func cleanupPlayer() {
        controlsTask?.cancel()
        progressSaveTask?.cancel()
        avService.destroyPlayer()
        vlcService.destroyPlayer()
    }

    // MARK: - Helpers

    private func formatTime(_ time: Double) -> String {
        guard time.isFinite, time >= 0 else { return "00:00" }
        let total = Int(time.rounded())
        let hours = total / 3600
        let minutes = total % 3600 / 60
        let seconds = total % 60

        if hours > 0 {
            return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

// MARK: - VLC Player View

/// 把 UIView 交给 VLCMediaPlayer 当 drawable。
/// 之前的实现 makeUIView 只返回了一个黑底 view，从来没让 VLC 绑定，所以 MKV 只有声音或全黑。
@MainActor
struct VLCPlayerView: UIViewRepresentable {
    @ObservedObject var service: VLCPlayerService
    let url: URL?

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black

        if let url {
            service.createPlayer(for: url, in: view)
        }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

#Preview {
    VideoPlayerView(video: VideoItem(
        source: .fileSystem(URL(fileURLWithPath: "/tmp/test.mp4")),
        title: "测试视频"
    ))
    .environmentObject(VideoManager())
    .preferredColorScheme(.dark)
}

// MARK: - Transition completion

/// 监听当前页面 presentation 转场结束（system zoom / sheet / fullScreenCover 都适用）。
struct TransitionCoordinatorReader: UIViewControllerRepresentable {
    let onComplete: () -> Void

    func makeUIViewController(context: Context) -> ObserverViewController {
        ObserverViewController(onComplete: onComplete)
    }

    func updateUIViewController(_ uiViewController: ObserverViewController, context: Context) {}

    final class ObserverViewController: UIViewController {
        private let onComplete: () -> Void
        private var didNotify = false

        init(onComplete: @escaping () -> Void) {
            self.onComplete = onComplete
            super.init(nibName: nil, bundle: nil)
            view.backgroundColor = .clear
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            notifyAfterTransition()
        }

        private func notifyAfterTransition() {
            guard !didNotify else { return }
            if let coordinator = transitionCoordinator {
                coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                    self?.fire()
                }
            } else {
                fire()
            }
        }

        private func fire() {
            guard !didNotify else { return }
            didNotify = true
            onComplete()
        }
    }
}
