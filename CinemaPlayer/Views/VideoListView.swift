//
//  VideoListView.swift
//  CinemaPlayer
//
//  视频 Tab：卡片流 + 同页全屏（方案 A）
//  - 当前卡片静音自动播放，控件只在当前卡显示
//  - 上滑吸附（iOS 17+）
//  - 点击：同一个播放器、同一个页面放大到全屏；圆角 28→0；胶囊形变为进度条
//  - 顶部文件夹筛选：液态玻璃分段控件（iOS 26 官方 glassEffect，见 topBar 注释）
//

import SwiftUI
import UIKit
import Photos

@MainActor
struct VideoListView: View {
    @EnvironmentObject var videoManager: VideoManager

    @State private var showImport = false
    @State private var pendingDelete: VideoItem?
    @State private var favorites: Set<String> = FavoriteStore.load()
    @State private var currentVideoID: UUID?
    @State private var expanded: ExpandedContext?
    @State private var tabBarHidden = false
    @State private var cardFrames: [UUID: CGRect] = [:]
    @State private var forceScrollTarget: UUID?
    @State private var feedHeight: CGFloat = 0
    @State private var pillScale: CGFloat = 1

    private var videos: [VideoItem] {
        videoManager.videos.sorted {
            ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast)
        }
    }




    // MARK: - 顶部栏
    //
    // iOS 26 App Store 同款分段筛选：液态玻璃胶囊容器 + 独立玻璃滑块 + 文字层。
    // 为什么不用系统 UISegmentedControl：
    //   1. 文件夹数量不定，整条要能横向滚动，系统分段控件不会滚动；
    //   2. 文件夹 chip 要长按弹「移除文件夹」，系统控件没法按分段挂 contextMenu。
    // 材质全部走官方 API（glassEffect，封装见下方 FilterBarGlass），iOS 16–25 回退到旧版系统分段样式。

    private var importButton: some View {
        GlassControl(
            symbols: ["square.and.arrow.down"],
            circle: true,
            dim: 0,
            tint: UIColor.label
        ) { _ in
            showImport = true
        }
        .frame(width: 48, height: 48)
    }


    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()

            if videoManager.isLoading && videoManager.videos.isEmpty {
                ProgressView().tint(Color.gray)
            } else if videos.isEmpty {
                emptyState
            } else {
                feed
            }


            if let context = expanded {
                ExpandedFeedOverlay(
                    context: context,
                    videos: videos,
                    isFavorite: { favorites.contains($0.storageKey) },
                    onToggleFavorite: { toggleFavorite($0) },
                    onWillCollapse: {
                        // 收缩开始就把 TabBar 淡回来
                        setTabBarVisible(true)
                    },
                    onCurrentVideoChanged: { newVideo in
                        // 让首页在后台瞬间定位到当前视频，返回时收缩到它的卡片
                        var t = Transaction()
                        t.disablesAnimations = true
                        withTransaction(t) { currentVideoID = newVideo.id }
                        forceScrollTarget = newVideo.id
                    },
                    frameProvider: { cardFrames[$0.id] },
                    onClose: { finalVideo in
                        expanded = nil
                        currentVideoID = finalVideo.id
                        forceScrollTarget = finalVideo.id
                        TabBarFader.reset()
                    }
                )
                .zIndex(20)
                .transition(.identity)
            }
        }
        .toolbar(tabBarHidden ? .hidden : .visible, for: .tabBar)
        .onAppear { syncCurrentVideo() }
        .onChange(of: videos.map(\.id)) { _ in syncCurrentVideo() }
        .onPreferenceChange(CardFramePreferenceKey.self) { cardFrames = $0 }
        .sheet(isPresented: $showImport) {
            FileImportView().environmentObject(videoManager)
        }
        .confirmationDialog(
            "删除这个视频？",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("从列表移除", role: .destructive) {
                if let video = pendingDelete {
                    Task { await videoManager.deleteVideo(video) }
                }
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            if let video = pendingDelete {
                Text(video.photoAsset != nil
                     ? "相册中的原视频不会被删除，只是从本 App 的列表里移除。"
                     : "已导入的文件会被永久删除。")
            }
        }
    }

    /// TabBar 0.45s 淡入淡出：优先直接动画系统 UITabBar 的 alpha，
    /// 找不到时回退到 `.toolbar` 切换（此时才动 tabBarHidden）。
    private func setTabBarVisible(_ visible: Bool) {
        if TabBarFader.fade(to: visible ? 1 : 0, duration: 0.45) {
            // 兜底：alpha 动画被打断、或 TabBar 被系统重建时再强制一次
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                if visible { TabBarFader.reset() } else { TabBarFader.forceHidden() }
            }
            return
        }
        withAnimation(.easeInOut(duration: 0.45)) { tabBarHidden = !visible }
    }

    private func syncCurrentVideo() {
        if currentVideoID == nil || !videos.contains(where: { $0.id == currentVideoID }) {
            currentVideoID = videos.first?.id
            if let id = currentVideoID { forceScrollTarget = id }
        }
    }

    private var emptyState: some View {
        Button {
            showImport = true
        } label: {
            Text("导入")
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(DesignTokens.textPrimary)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var feed: some View {
        GeometryReader { geo in
            let cardWidth = max(geo.size.width - 32, 1)
            // 卡片高度不能超过一屏：比屏幕还高的卡片会让 viewAligned 分页卡死
            let maxCardHeight = max(geo.size.height - 24, 200)

            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 16) {
                        ForEach(videos) { video in
                            card(for: video, width: cardWidth, maxHeight: maxCardHeight)
                                .id(video.id)
                        }
                    }
                    .modifier(FeedStackLayoutModifier())
                    .padding(.horizontal, 16)
                    .padding(.bottom, 140)
                }
                .scrollIndicators(.hidden)
                .modifier(FeedTopInsetModifier(inset: 8))
                .modifier(FeedPagingModifier(currentID: $currentVideoID))
                .background(Color(.systemBackground))
                .onChange(of: forceScrollTarget) { target in
                    guard let target else { return }
                    var t = Transaction()
                    t.disablesAnimations = true
                    withTransaction(t) { proxy.scrollTo(target, anchor: .top) }
                    forceScrollTarget = nil
                }
            }
        }
    }

    @ViewBuilder
    private func card(for video: VideoItem, width: CGFloat, maxHeight: CGFloat) -> some View {
        InlineVideoCard(
            video: video,
            cardWidth: width,
            maxHeight: maxHeight,
            isActive: expanded == nil && video.id == currentVideoID,
            isFavorite: favorites.contains(video.storageKey),
            isExpanded: expanded?.video.id == video.id,
            onExpand: { av, vlc in
                guard let frame = cardFrames[video.id], expanded == nil else { return }
                setTabBarVisible(false)
                expanded = ExpandedContext(
                    video: video,
                    avService: av,
                    vlcService: vlc,
                    startRect: frame
                )
            },
            onToggleFavorite: { toggleFavorite(video) },
            onSwipeDelete: { pendingDelete = video }
        )
        .id(video.id)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: CardFramePreferenceKey.self,
                    value: [video.id: proxy.frame(in: .global)]
                )
            }
        )
    }

    private func toggleFavorite(_ video: VideoItem) {
        if favorites.contains(video.storageKey) {
            favorites.remove(video.storageKey)
        } else {
            favorites.insert(video.storageKey)
        }
        FavoriteStore.save(favorites)
    }
}

// MARK: - Frame preference

struct CardFramePreferenceKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

// MARK: - Context

struct ExpandedContext: Identifiable {
    let video: VideoItem
    let avService: AVPlayerService
    let vlcService: VLCPlayerService
    let startRect: CGRect
    var id: UUID { video.id }
}

// MARK: - Paging

private struct FeedTopInsetModifier: ViewModifier {
    let inset: CGFloat

    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            // contentMargins 会把这段也算进吸附边界，卡片停稳时不会被顶部栏压住
            content.contentMargins(.top, inset, for: .scrollContent)
        } else {
            content.padding(.top, inset)
        }
    }
}

private struct FeedStackLayoutModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.scrollTargetLayout()
        } else {
            content
        }
    }
}

private struct FeedPagingModifier: ViewModifier {
    @Binding var currentID: UUID?

    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content
                .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
                .scrollPosition(id: $currentID)
        } else {
            content
        }
    }
}

/// 按下不变暗
private struct NoHighlightButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

// MARK: - Inline card

private struct InlineVideoCard: View {
    let video: VideoItem
    let cardWidth: CGFloat
    let maxHeight: CGFloat
    let isActive: Bool
    let isFavorite: Bool
    let isExpanded: Bool
    let onExpand: (AVPlayerService, VLCPlayerService) -> Void
    let onToggleFavorite: () -> Void
    let onSwipeDelete: () -> Void

    @StateObject private var avService = AVPlayerService()
    @StateObject private var vlcService = VLCPlayerService()
    @State private var prepared = false
    @State private var swipeOffset: CGFloat = 0
    @State private var activationToken = UUID()
    @State private var coverVisible = false
    @State private var coverImage: UIImage?
    @State private var ownsAudioSession = false

    private var useNative: Bool { video.playbackEngine == .native }
    private var isPlaying: Bool { useNative ? avService.isPlaying : vlcService.isPlaying }
    private var isReady: Bool { useNative ? avService.isReady : vlcService.isReady }
    private var isMuted: Bool { useNative ? avService.isMuted : vlcService.isMuted }

    private var cardHeight: CGFloat {
        let raw: CGFloat
        if let w = video.width, let h = video.height, w > 0, h > 0 {
            let ratio = min(max(CGFloat(h) / CGFloat(w), 0.3), 3.0)
            raw = cardWidth * ratio
        } else {
            raw = cardWidth * 0.835
        }
        // 保持视频原始比例，不再压缩高度（压缩会让 resizeAspect 补出左右黑边）
        return raw
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            // 左滑后露出的删除动作（参考系统 Mail 的左滑删除）
            Button(action: onSwipeDelete) {
                ZStack {
                    Color.red
                    Text("删除")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 88)
            }
            .buttonStyle(.plain)
            .opacity(swipeOffset < -1 ? 1 : 0)

            cardContent
                .offset(x: swipeOffset)
                .gesture(swipeGesture)
        }
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous))
    }

    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { value in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                swipeOffset = max(-88, min(0, value.translation.width))
            }
            .onEnded { value in
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                    swipeOffset = value.translation.width < -40 ? -88 : 0
                }
            }
    }

    private var cardContent: some View {
        ZStack {
            // 展开手势放在最底层：控件层在它上面，按钮的按压状态不会被父级 tap 抢走
            Color.clear
                .contentShape(RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous))
                .onTapGesture { onExpand(avService, vlcService) }

            surface
                .frame(width: cardWidth, height: cardHeight)
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous))
                .allowsHitTesting(false)

            // 全屏收起后接管的那一帧会有一次 re-attach，用「当前播放帧」盖一下
            if coverVisible, let image = coverImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: cardWidth, height: cardHeight)
                    .clipShape(RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous))
                    .allowsHitTesting(false)
            }
        }
        .frame(width: cardWidth, height: cardHeight)
            .overlay(alignment: .bottom) {
                HStack(spacing: 12) {
                    controlPill
                    Spacer(minLength: 0)
                    favoriteButton
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
                .liquidGlassContainer(spacing: 12)
                .opacity(isActive && !isExpanded ? 1 : 0)
                .allowsHitTesting(isActive && !isExpanded)
                .animation(.easeInOut(duration: 0.25), value: isActive)
            }
            .onAppear {
                prepareIfNeeded()
                configureLoop(isActive: isActive)
                if isActive { play() }
            }
            .onDisappear { if !isExpanded { teardown() } }
            .onChange(of: isExpanded) { expandedNow in
                guard !expandedNow else { return }
                let time = avService.player?.currentTime() ?? .zero
                let asset = avService.player?.currentItem?.asset
                Task {
                    let image = await FrameGrabber.frame(asset: asset, at: time)
                    await MainActor.run {
                        guard let image else { return }
                        coverImage = image
                        coverVisible = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            withAnimation(.easeOut(duration: 0.2)) { coverVisible = false }
                        }
                    }
                }
            }
            .onChange(of: isReady) { ready in
                if ready, isActive, !isPlaying { play() }
            }
            .onChange(of: isActive) { active in
                // 进入/停留在全屏时不处理：此时播放由全屏层接管，
                // 卡片不能再 pause/切换静音，否则会把共享的播放器停掉
                guard !isExpanded else { return }
                let token = UUID()
                activationToken = token
                if active {
                    // 吸附动画还没结束就在主线程建 AVPlayer / AVPlayerViewController
                    // 会明显卡一下；等落位后再准备
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                        guard activationToken == token else { return }
                        prepareIfNeeded()
                        play()
                    }
                } else {
                    pause()
                    setMuted(true)
                    releaseAudioSessionIfNeeded()
                }
                configureLoop(isActive: active)
            }
    }

    @ViewBuilder
    private var surface: some View {
        ZStack {
            playerSurface
            if !isReady { thumbnailPlaceholder }
        }
    }

    @ViewBuilder
    private var playerSurface: some View {
        if useNative {
            if let player = avService.player {
                SharedVideoSurface(player: player, videoGravity: .resizeAspect)
            } else {
                Color.black
            }
        } else if let url = video.fileURL {
            VLCPlayerView(service: vlcService, url: url)
        } else {
            Color.black
        }
    }

    private var thumbnailPlaceholder: some View {
        Group {
            if let image = video.thumbnail {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                DesignTokens.placeholderGray
                    .overlay {
                        Image(systemName: "film")
                            .font(.system(size: 28))
                            .foregroundStyle(Color.black.opacity(0.18))
                    }
            }
        }
        .clipped()
    }

    /// HIG：clear 玻璃压在亮画面上要加暗层；强度按缩略图底部亮度算 0…0.35
    private var iconDim: Double {
        ButtonDimResolver.dim(for: video)
    }

    private var controlPill: some View {
        // 用官方 UIKit 玻璃（UIGlassEffect），整体缩放时玻璃和图标一起动
        GlassControl(
            symbols: [
                isPlaying ? "pause.fill" : "play.fill",
                isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
            ],
            circle: false,
            dim: 0.35,
            tint: .white
        ) { index in
            if index == 0 { togglePlayPause() } else { toggleMute() }
        }
        .frame(width: 110, height: 48)
    }

    private var favoriteButton: some View {
        GlassControl(
            symbols: [isFavorite ? "heart.fill" : "heart"],
            circle: true,
            dim: 0.35,
            tint: .white
        ) { _ in
            onToggleFavorite()
        }
        .frame(width: 48, height: 48)
    }

    // MARK: Playback

    private func prepareIfNeeded() {
        guard !prepared else { return }
        prepared = true

        if useNative {
            switch video.source {
            case .photoLibrary(let asset):
                Task {
                    if let asset = await PhotoAssetLoader.avAsset(for: asset) {
                        avService.createPlayer(with: asset)
                        avService.setMuted(true)
                        if isActive { avService.play() }
                    }
                }
            case .fileSystem(let url):
                guard FileManager.default.fileExists(atPath: url.path) else { return }
                avService.createPlayer(for: url)
                avService.setMuted(true)
            }
        } else {
            vlcService.setMuted(true)
        }
    }

    private func play() {
        if useNative { avService.play() } else { vlcService.play() }
        if isMuted { AudioSessionManager.enterMutedMode() } else { activateAudioSessionIfNeeded() }
    }

    private func pause() { if useNative { avService.pause() } else { vlcService.pause() } }

    private func togglePlayPause() {
        if isPlaying {
            pause()
            releaseAudioSessionIfNeeded()
        } else {
            play()
        }
    }

    private func setMuted(_ muted: Bool) {
        avService.setMuted(muted)
        vlcService.setMuted(muted)
    }

    private func toggleMute() {
        let newValue = !isMuted
        setMuted(newValue)
        if newValue {
            AudioSessionManager.enterMutedMode()
            ownsAudioSession = false
        } else if isPlaying {
            activateAudioSessionIfNeeded()
        }
    }

    private func activateAudioSessionIfNeeded() {
        guard !ownsAudioSession else { return }
        ownsAudioSession = true
        AudioSessionManager.activate()
    }

    private func releaseAudioSessionIfNeeded() {
        guard ownsAudioSession else { return }
        ownsAudioSession = false
        AudioSessionManager.deactivate()
    }

    /// 播完自动从头循环；只有当前卡片激活时才挂回调，滑走后不抢播
    private func configureLoop(isActive: Bool) {
        guard isActive else {
            avService.onPlaybackEnded = nil
            vlcService.onPlaybackEnded = nil
            return
        }
        avService.onPlaybackEnded = { [weak avService] in
            avService?.seek(to: .zero)
            avService?.play()
        }
        vlcService.onPlaybackEnded = { [weak vlcService] in
            vlcService?.seek(toProgress: 0)
            vlcService?.play()
        }
    }

    private func teardown() {
        pause()
        releaseAudioSessionIfNeeded()
        avService.destroyPlayer()
        vlcService.destroyPlayer()
        prepared = false
    }
}

// MARK: - Fullscreen overlay（同页）

/// 全屏里滑到别的视频后，用新的播放服务实例，避免动到首页卡片的播放器
private struct SwitchedPlayer {
    let video: VideoItem
    let av: AVPlayerService
    let vlc: VLCPlayerService
}

@MainActor
private struct ExpandedFeedOverlay: View {
    let context: ExpandedContext
    let videos: [VideoItem]
    let isFavorite: (VideoItem) -> Bool
    let onToggleFavorite: (VideoItem) -> Void
    let onWillCollapse: () -> Void
    let onCurrentVideoChanged: (VideoItem) -> Void
    let frameProvider: (VideoItem) -> CGRect?
    let onClose: (VideoItem) -> Void

    @State private var expanded = false
    @State private var chromeVisible = false
    @State private var barsVisible = true
    @State private var dragOffset: CGFloat = 0
    @State private var switching = false
    @State private var serviceRevision = 0
    @State private var switched: SwitchedPlayer?
    @State private var collapseTargetRect: CGRect?
    @State private var moveProgress: CGFloat = 0
    @State private var widthProgress: CGFloat = 0
    @State private var isDraggingProgress = false
    @State private var dragProgress: Double = 0
    @State private var closing = false
    @State private var pendingRotationCollapse = false
    @State private var collapseStarted = false

    private var video: VideoItem { switched?.video ?? context.video }
    private var avService: AVPlayerService { switched?.av ?? context.avService }
    private var vlcService: VLCPlayerService { switched?.vlc ?? context.vlcService }
    private var isCurrentFavorite: Bool { isFavorite(video) }
    private var useNative: Bool { video.playbackEngine == .native }
    private var isPlaying: Bool { useNative ? avService.isPlaying : vlcService.isPlaying }
    private var isMuted: Bool { useNative ? avService.isMuted : vlcService.isMuted }
    private var progress: Double {
        let value = useNative ? avService.playbackProgress : vlcService.playbackProgress
        return value.isFinite ? min(max(value, 0), 1) : 0
    }

    private var safeInsets: UIEdgeInsets {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.windows.first(where: \.isKeyWindow)?.safeAreaInsets
            ?? UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
    }

    var body: some View {
        GeometryReader { geo in
            // 读取一次，让服务状态变化能触发重绘（overlay 里拿到的是普通类引用，
            // 不是 @StateObject，SwiftUI 默认不会观察它）
            let _ = serviceRevision
            let size = geo.size
            let insets = safeInsets
            let landscape = size.width > size.height
            let videoRect = expanded
                ? fittedVideoRect(in: size)
                : (collapseTargetRect ?? context.startRect)
            let startBar = startPillRect
            let endBar = endBarRect(size: size, insets: insets, landscape: landscape)
            let barWidth = startBar.width + (endBar.width - startBar.width) * widthProgress
            let barCenter = CGPoint(
                x: startBar.midX + (endBar.midX - startBar.midX) * moveProgress,
                y: startBar.midY + (endBar.midY - startBar.midY) * moveProgress
            )
            let heartPosition: CGPoint = landscape
                ? CGPoint(x: size.width - insets.right - 144 + 25, y: endBar.midY)
                : CGPoint(x: 24 + 25, y: endBar.maxY + 36 + 25)
            let rotatePosition: CGPoint = landscape
                ? CGPoint(x: size.width - insets.right - 68 + 25, y: endBar.midY)
                : CGPoint(x: size.width - 24 - 25, y: endBar.maxY + 36 + 25)

            ZStack(alignment: .topLeading) {
                // 纯色背景（浅色白 / 深色黑），不用模糊
                Color(.systemBackground)
                    .ignoresSafeArea()
                    .opacity(expanded ? 1 : 0)

                // 上一条 / 下一条：和当前画面首尾相连，拖动时能同时看到
                if let prev = neighborVideo(-1) {
                    neighborPreview(prev, in: size)
                        .offset(y: -size.height + dragOffset)
                }
                if let next = neighborVideo(1) {
                    neighborPreview(next, in: size)
                        .offset(y: size.height + dragOffset)
                }

                overlaySurface
                    .frame(width: videoRect.width, height: videoRect.height)
                    .clipShape(RoundedRectangle(cornerRadius: expanded ? 0 : DesignTokens.cardRadius, style: .continuous))
                    .animation(.easeOut(duration: expanded ? 0.35 : 0.2), value: expanded)
                    .position(x: videoRect.midX, y: videoRect.midY + dragOffset)

                // 换源的瞬间旧画面还在渲染（尤其相册资源要异步取 asset），
                // 立刻用新视频的缩略图盖住，避免闪一下上一个视频
                if (switching || !(useNative ? avService.isReady : vlcService.isReady)),
                   let image = video.thumbnail {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: videoRect.width, height: videoRect.height)
                        .position(x: videoRect.midX, y: videoRect.midY + dragOffset)
                }

                // 轻点切换沉浸式：这里的命中在控件层之下，不会抢按钮的点击
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { toggleBars() }
                    .gesture(
                        DragGesture(minimumDistance: 12)
                            .onChanged { value in
                                guard !closing else { return }
                                let dy = value.translation.height
                                guard abs(dy) > abs(value.translation.width) else { return }
                                dragOffset = dy
                            }
                            .onEnded { value in
                                guard !closing else { return }
                                let dy = value.translation.height
                                guard abs(dy) > abs(value.translation.width), abs(dy) > 60 else {
                                    withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { dragOffset = 0 }
                                    return
                                }
                                slide(direction: dy < 0 ? -1 : 1, height: size.height)
                            }
                    )
            }
            // 控件层：官方 GlassEffectContainer 统一管理 Liquid Glass
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    // 进度胶囊（由卡片胶囊形变而来）
                    if barsVisible {
                        controlBar(progress: widthProgress)
                            .frame(width: barWidth, height: startBar.height)
                            .position(x: barCenter.x, y: barCenter.y)
                            .transition(.opacity)
                            .liquidGlassMaterialize()
                    }

                    // 其余控件靠「增删视图」显隐：opacity 对玻璃合成层不可靠
                    if chromeVisible {
                        ZStack(alignment: .topLeading) {
                            // 返回
                            circleButton(systemName: "chevron.left") { close() }
                                .position(x: insets.left + 24 + 24, y: insets.top + 24 + 24)

                            if landscape {
                                titlePill
                                    .position(x: size.width / 2, y: insets.top + 24 + 25)
                                moreMenu
                                    .position(x: size.width - insets.right - 72 + 24, y: insets.top + 24 + 24)
                            }

                            // 收藏 + 旋转：位置固定在最终位置
                            heartButton
                                .position(x: heartPosition.x, y: heartPosition.y)
                            circleButton(systemName: landscape ? "rectangle.landscape.rotate" : "rectangle.portrait.rotate") { toggleOrientation() }
                                .position(x: rotatePosition.x, y: rotatePosition.y)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .allowsHitTesting(!closing)
                        .transition(.opacity)
                        .liquidGlassMaterialize()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .liquidGlassContainer(spacing: 16)
            }
        }
        .ignoresSafeArea()
        .background {
            RotationObserver { coordinator in
                guard pendingRotationCollapse else { return }
                pendingRotationCollapse = false
                collapse(with: coordinator)
            }
            .frame(width: 0, height: 0)
        }
        .onChange(of: avService.isReady) { ready in
            // 换源后 item 可能晚于 play() 才 ready，就绪后补一次播放
            if ready, switched != nil, !avService.isPlaying {
                avService.play()
            }
        }
        .onReceive(avService.objectWillChange) { _ in serviceRevision &+= 1 }
        .onReceive(vlcService.objectWillChange) { _ in serviceRevision &+= 1 }
        .onAppear {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.95)) { expanded = true }
            // 3B：位置立即移动（无回弹），宽度延迟 0.08s 再向两侧展开
            withAnimation(.spring(response: 0.40, dampingFraction: 1.0)) { moveProgress = 1 }
            withAnimation(.spring(response: 0.36, dampingFraction: 0.95).delay(0.08)) { widthProgress = 1 }
            // 全屏接管后把播放器拉起来：AVKit 挂上新的 controller 时会把
            // 原来在播的 player 暂停
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { resumePlaybackIfNeeded() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { resumePlaybackIfNeeded() }
            // 控件统一延迟渐入，不跟卡片 spring 混在一起
            // 延迟 0.15s 再挂载并渐入 0.2s：视频 0.35s 展开完毕时刚好到位，
            // 前半段视图不存在，避免「还没全屏按钮就出现了」。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                withAnimation(.easeInOut(duration: 0.2)) { chromeVisible = true }
            }
        }
    }

    @ViewBuilder
    private var overlaySurface: some View {
        if useNative, let player = avService.player {
            SharedVideoSurface(player: player, videoGravity: .resizeAspect, isOverlay: true)
        } else if let url = video.fileURL {
            VLCPlayerView(service: vlcService, url: url)
        } else {
            Color.black
        }
    }

    /// 全屏时按视频原始宽高比在屏幕内「等比完整」放下，避免 AVPlayerViewController
    /// 的 resizeAspect 黑边；拿不到宽高时退回整屏。
    private func fittedVideoRect(in size: CGSize) -> CGRect {
        fittedRect(for: video, in: size)
    }

    private func fittedRect(for target: VideoItem, in size: CGSize) -> CGRect {
        let w = target.width
        let h = target.height
        guard let w, let h, w > 0, h > 0 else {
            return CGRect(origin: .zero, size: size)
        }
        let videoAspect = CGFloat(w) / CGFloat(h)
        let screenAspect = size.width / max(size.height, 1)
        let fitted: CGSize
        if videoAspect > screenAspect {
            fitted = CGSize(width: size.width, height: size.width / videoAspect)
        } else {
            fitted = CGSize(width: size.height * videoAspect, height: size.height)
        }
        return CGRect(
            x: (size.width - fitted.width) / 2,
            y: (size.height - fitted.height) / 2,
            width: fitted.width,
            height: fitted.height
        )
    }

    private var startPillRect: CGRect {
        CGRect(
            x: context.startRect.minX + 24,
            y: context.startRect.maxY - 24 - 48,
            width: 110,
            height: 48
        )
    }

    private func endBarRect(size: CGSize, insets: UIEdgeInsets, landscape: Bool) -> CGRect {
        let bottomRow: CGFloat = 50
        let gap: CGFloat = 36
        let barHeight: CGFloat = 48
        let y = size.height - insets.bottom - 12 - bottomRow - gap - barHeight

        if landscape {
            // Figma 377:1574：进度条 x=24，y=H-84，宽=W-194；右侧依次心形、旋转
            return CGRect(
                x: insets.left + 24,
                y: size.height - insets.bottom - 84,
                width: size.width - insets.left - insets.right - 194,
                height: barHeight
            )
        }
        return CGRect(x: 24, y: y, width: size.width - 48, height: barHeight)
    }

    private var iconDim: Double {
        ButtonDimResolver.dim(for: video)
    }

    private var titlePill: some View {
        Text(video.title.isEmpty ? "视频名称" : video.title)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Color.primary)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(width: 150, height: 50)
            .liquidGlassButton(.regular, in: Capsule())
    }

    private var moreMenu: some View {
        Menu {
            ForEach([0.5, 1.0, 1.25, 1.5, 2.0] as [Float], id: \.self) { rate in
                Button {
                    if useNative { avService.setRate(rate) } else { vlcService.setRate(rate) }
                } label: {
                    Text(rate == 1 ? "1.0x" : String(format: "%.2gx", rate))
                }
            }
            Divider()
            Button(role: .destructive) { close() } label: {
                Label("关闭", systemImage: "xmark")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 19, weight: .regular))
                .foregroundStyle(Color.primary)
                .frame(width: 48, height: 48)
                .liquidGlassButton(.regular, in: Circle())
        }
    }

    // MARK: Control bar

    private func controlBar(progress p: CGFloat) -> some View {
        let buttonWidth = 55 - 31 * p
        // 全屏内所有控件统一 regular + primary，保证同屏一致
        let iconColor: Color = .primary

        return HStack(spacing: 10 * p) {
            Button { togglePlayPause() } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(iconColor)
                    .frame(width: buttonWidth, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())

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
                }
            )
            .tint(iconColor.opacity(0.5))
            .frame(maxWidth: .infinity)
            .layoutPriority(1)
            .opacity(p)
            .allowsHitTesting(p > 0.5)

            Button { toggleMute() } label: {
                Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(iconColor)
                    .frame(width: buttonWidth, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
        }
        .padding(.horizontal, 12 * p)
        .liquidGlassButton(.regular, in: Capsule())
    }

    private var heartButton: some View {
        Button { onToggleFavorite(video) } label: {
            Image(systemName: isCurrentFavorite ? "heart.fill" : "heart")
                .font(.system(size: 19))
                .foregroundStyle(Color.primary)
                .frame(width: 50, height: 50)
                .liquidGlassButton(.regular, in: Circle())
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func circleButton(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.primary)
                .frame(width: 48, height: 48)
                .liquidGlassButton(.regular, in: Circle())
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: Actions

    private func togglePlayPause() {
        if isPlaying {
            if useNative { avService.pause() } else { vlcService.pause() }
        } else {
            if useNative { avService.play() } else { vlcService.play() }
        }
    }

    private func toggleMute() {
        let newValue = !isMuted
        avService.setMuted(newValue)
        vlcService.setMuted(newValue)
        if newValue {
            AudioSessionManager.enterMutedMode()
        } else {
            // 开声音：无论此刻 isPlaying 状态如何都要切到 playback 并激活，
            // 否则仍是 ambient，静音拨片一开就完全没声
            AudioSessionManager.activate()
            if !isPlaying {
                if useNative { avService.play() } else { vlcService.play() }
            }
        }
    }

    private func seek(toProgress value: Double) {
        if useNative {
            avService.seek(toProgress: value)
        } else {
            vlcService.seek(toProgress: value)
        }
    }

    /// 视频整块滑出 → 换视频 → 从另一侧滑入
    /// 一屏一屏地滑：整组画面平移到相邻那一屏，到位后原地换视频并归零偏移
    /// （此时相邻预览正好在屏幕中央，换源后位置完全一致，看不出切换）
    private func slide(direction: CGFloat, height: CGFloat) {
        guard neighborVideo(direction < 0 ? 1 : -1) != nil else {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { dragOffset = 0 }
            return
        }
        withAnimation(.easeOut(duration: 0.18)) {
            dragOffset = direction * height
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            step(direction < 0 ? 1 : -1)
            dragOffset = 0
        }
    }

    private func neighborVideo(_ delta: Int) -> VideoItem? {
        guard let current = videos.firstIndex(where: { $0.id == video.id }) else { return nil }
        let index = current + delta
        guard videos.indices.contains(index) else { return nil }
        return videos[index]
    }

    @ViewBuilder
    private func neighborPreview(_ target: VideoItem, in size: CGSize) -> some View {
        let rect = fittedRect(for: target, in: size)
        Group {
            if let image = target.thumbnail {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                DesignTokens.placeholderGray
            }
        }
        .frame(width: rect.width, height: rect.height)
        .clipShape(RoundedRectangle(cornerRadius: expanded ? 0 : DesignTokens.cardRadius, style: .continuous))
        .position(x: rect.midX, y: rect.midY)
    }

    /// 上下滑切换到相邻视频；首页在后台同步定位，返回时收缩到它的卡片
    @discardableResult
    private func step(_ delta: Int) -> Bool {
        guard !closing,
              let current = videos.firstIndex(where: { $0.id == video.id }) else { return false }
        let next = current + delta
        guard videos.indices.contains(next) else { return false }

        let wasMuted = isMuted
        avService.pause()
        vlcService.pause()

        switching = true
        let target = videos[next]
        // 原生必须复用同一个 AVPlayerService：新建 service 会新建 player 和
        // AVPlayerViewController，既会黑屏，也会让 UI 绑定的状态和实际播放脱节
        let av = context.avService
        let vlc = target.playbackEngine == .native ? context.vlcService : VLCPlayerService()
        switched = SwitchedPlayer(video: target, av: av, vlc: vlc)
        onCurrentVideoChanged(target)
        prepare(target, av: av, vlc: vlc, muted: wasMuted)

        // 换源后兜底：分三次确认真的在播（AVPlayer 换 item / AVKit 挂载都会
        // 把 rate 归零，单次 play() 不保险）
        for delay in [0.25, 0.6, 1.1] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard !closing else { return }
                let playing = useNative ? avService.isPlaying : vlcService.isPlaying
                if !playing {
                    if useNative { avService.play() } else { vlcService.play() }
                }
            }
        }
        return true
    }

    private func prepare(_ target: VideoItem, av: AVPlayerService, vlc: VLCPlayerService, muted: Bool) {
        av.onPlaybackEnded = { [weak av] in
            av?.seek(to: .zero)
            av?.play()
        }
        vlc.onPlaybackEnded = { [weak vlc] in
            vlc?.seek(toProgress: 0)
            vlc?.play()
        }
        av.setMuted(muted)
        vlc.setMuted(muted)

        if target.playbackEngine == .native {
            switch target.source {
            case .photoLibrary(let asset):
                Task {
                    if let asset = await PhotoAssetLoader.avAsset(for: asset) {
                        av.replaceCurrentItem(with: asset)
                        av.setMuted(muted)
                        av.play()
                    }
                    switching = false
                }
            case .fileSystem(let url):
                guard FileManager.default.fileExists(atPath: url.path) else {
                    switching = false
                    return
                }
                av.replaceCurrentItem(with: AVURLAsset(url: url))
                av.setMuted(muted)
                av.play()
                switching = false
            }
        } else {
            vlc.play()
            switching = false
        }

        if muted { AudioSessionManager.enterMutedMode() } else { AudioSessionManager.activate() }

        // 缩略图最多盖 1.2s，防止异步取 asset 失败时一直盖着
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { switching = false }
    }

    /// 全屏里确保在播（AVKit 换/挂 controller 会把 player 置为暂停）
    private func resumePlaybackIfNeeded() {
        guard !closing else { return }
        let playing = useNative ? avService.isPlaying : vlcService.isPlaying
        guard !playing else { return }
        if useNative { avService.play() } else { vlcService.play() }
        if isMuted { AudioSessionManager.enterMutedMode() } else { AudioSessionManager.activate() }
    }

    /// 轻点开/关所有元素：控件与进度胶囊一起淡入淡出
    private func toggleBars() {
        // 返回过程中不响应
        guard !closing else { return }
        let visible = !(barsVisible && chromeVisible)
        withAnimation(.easeInOut(duration: 0.2)) {
            barsVisible = visible
            chromeVisible = visible
        }
    }

    private func close() {
        guard !closing else { return }
        closing = true

        // 收缩终点跟着「当前视频」的卡片走
        collapseTargetRect = frameProvider(video) ?? context.startRect

        // 控件带 0.18s 渐出（官方 GlassEffectTransition.materialize 溶解），
        // 横屏也不等旋转回调；收缩会等渐出结束再启动。
        withAnimation(.easeOut(duration: 0.18)) { chromeVisible = false }

        if isLandscapeNow {
            // 把收缩挂到系统旋转的 transition coordinator 上，与旋转同一条时间轴
            pendingRotationCollapse = true
            forcePortrait()

            // 兜底：万一没有收到旋转回调
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                if !collapseStarted { collapse(with: nil) }
            }
        } else {
            collapse(with: nil)
        }
    }

    private func collapse(with coordinator: UIViewControllerTransitionCoordinator?) {
        guard !collapseStarted else { return }
        collapseStarted = true

        // TabBar 等卡片缩到一半再淡入，避免压在还没缩完的全屏画面上
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { onWillCollapse() }

        // 返回：胶囊回收 0.26s easeOut（起步快、收尾稳），和视频 0.2s 收缩基本对齐
        let animate = {
            withAnimation(.easeOut(duration: coordinator?.transitionDuration ?? 0.26)) {
                expanded = false
                moveProgress = 0
                widthProgress = 0
            }
        }

        if let coordinator {
            coordinator.animate(alongsideTransition: { _ in
                animate()
            }, completion: { _ in
                if isLandscapeNow { forcePortrait() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { onClose(video) }
            })
        } else {
            // 控件渐出 0.08s 后胶囊就开始回收
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { animate() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) {
                if isLandscapeNow { forcePortrait() }
                onClose(video)
            }
        }
    }

    private var isLandscapeNow: Bool {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { return false }
        return scene.interfaceOrientation.isLandscape
    }

    private func forcePortrait() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        scene.windows.first(where: \.isKeyWindow)?
            .rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }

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
}

// MARK: - Rotation observer

/// 不可见 VC，用来拿系统旋转的 transition coordinator。
private struct RotationObserver: UIViewControllerRepresentable {
    let onWillTransition: (UIViewControllerTransitionCoordinator) -> Void

    func makeUIViewController(context: Context) -> ObserverViewController {
        ObserverViewController(onWillTransition: onWillTransition)
    }

    func updateUIViewController(_ uiViewController: ObserverViewController, context: Context) {
        uiViewController.onWillTransition = onWillTransition
    }

    final class ObserverViewController: UIViewController {
        var onWillTransition: (UIViewControllerTransitionCoordinator) -> Void

        init(onWillTransition: @escaping (UIViewControllerTransitionCoordinator) -> Void) {
            self.onWillTransition = onWillTransition
            super.init(nibName: nil, bundle: nil)
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
            super.viewWillTransition(to: size, with: coordinator)
            onWillTransition(coordinator)
        }
    }
}

// MARK: - Favorites

enum FavoriteStore {
    private static let key = "favoriteVideoKeys"

    static func load() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    private static let queue = DispatchQueue(label: "cinema.favorite.store", qos: .utility)

    static func save(_ keys: Set<String>) {
        let values = Array(keys)
        // 写 UserDefaults 会落盘，放后台避免打断按压动画
        queue.async {
            UserDefaults.standard.set(values, forKey: key)
        }
    }
}

#Preview {
    VideoListView()
        .environmentObject(VideoManager())
}


// MARK: - 首页筛选



// MARK: - Liquid Glass 文件夹筛选（iOS 26 官方材质）





/// 把 Metal 的 liquidLens 挂到文字图层上（iOS 17+）
