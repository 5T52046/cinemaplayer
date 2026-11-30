//
//  VerticalVideoFeedView.swift
//  CinemaPlayer
//
//  垂直视频流视图 - 类似抖音的上下滑动切换交互
//  竖屏：右滑显示视频列表 | 横屏：上滑显示视频列表
//

import SwiftUI
import UIKit
import AVKit
import Photos
import Combine

@MainActor
struct VerticalVideoFeedView: View {
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var videoManager: VideoManager

    let videos: [VideoItem]

    @State private var currentIndex: Int
    @State private var showControls = true
    @State private var controlsTask: Task<Void, Never>?

    // 垂直滑动手势状态
    @State private var verticalDragOffset: CGFloat = 0
    @State private var isVerticalDragging = false

    // 水平滑动手势状态（竖屏模式列表）
    @State private var horizontalDragOffset: CGFloat = 0
    @State private var isHorizontalDragging = false

    // 视频列表抽屉状态
    @State private var showVideoList = false

    // 设备方向
    @State private var isLandscape = false

    // 播放器池：在生命周期方法里创建，绝不在 body 里改状态
    @StateObject private var pool = FeedPlayerPool()

    private let preloadRange = 2

    init(videos: [VideoItem], initialIndex: Int = 0) {
        self.videos = videos
        self._currentIndex = State(initialValue: min(max(initialIndex, 0), max(videos.count - 1, 0)))
    }

    private var currentVideo: VideoItem? {
        guard currentIndex >= 0, currentIndex < videos.count else { return nil }
        return videos[currentIndex]
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.ignoresSafeArea()

                if let video = currentVideo {
                    cell(for: video)
                        // 必须绑 id：否则切换视频时 SwiftUI 会复用同一个
                        // VLCPlayerView 的 UIView，drawable 还是旧视频的
                        .id(video.id)
                        .offset(y: isVerticalDragging ? verticalDragOffset : 0)
                        .offset(x: isHorizontalDragging ? horizontalDragOffset : 0)
                        .animation(.interactiveSpring(), value: verticalDragOffset)
                        .animation(.interactiveSpring(), value: horizontalDragOffset)
                        .blur(radius: showVideoList && isLandscape ? 10 : 0)
                } else {
                    emptyState
                }

                if !isLandscape && isVerticalDragging {
                    swipeIndicator(geometry: geometry)
                }

                topOverlay

                if let video = currentVideo, !showVideoList && isLandscape {
                    rightInfoBar(for: video)
                }

                // 抽屉放在最上层，避免被视频层挡住
                if !isLandscape {
                    portraitVideoListDrawer(geometry: geometry)
                } else {
                    landscapeVideoListDrawer(geometry: geometry)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 20)
                    .onChanged { value in
                        handleDragChanged(value, in: geometry)
                    }
                    .onEnded { value in
                        handleDragEnded(value, in: geometry)
                    }
            )
            .onRotate { orientation in
                guard orientation.isValidInterfaceOrientation else { return }
                isLandscape = orientation.isLandscapeInterface
                showVideoList = false
                horizontalDragOffset = 0
                verticalDragOffset = 0
            }
        }
        .statusBar(hidden: true)
        .onAppear {
            AudioSessionManager.activate()
            // 旋转通知必须先显式开启，否则 orientationDidChangeNotification 不一定会来
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            isLandscape = UIDevice.current.orientation.isLandscapeInterface
            // 播完自动切下一条（设置里「自动播放下一个」关掉时停在原地）
            let autoPlay = UserDefaults.standard.object(forKey: "autoPlay") as? Bool ?? true
            pool.onPlaybackEnded = { [autoPlay] in
                guard autoPlay else { return }
                Task { @MainActor in advanceToNextVideo() }
            }
            startPlayback()
        }
        .onDisappear {
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
            pool.teardown()
            controlsTask?.cancel()
            AudioSessionManager.deactivate()
        }
        .onChange(of: currentIndex) { _ in
            startPlayback()
            scheduleControlsAutoHide()
        }
    }

    // MARK: - Cell

    @ViewBuilder
    private func cell(for video: VideoItem) -> some View {
        VerticalVideoCell(
            video: video,
            nativeService: pool.nativeService(for: video),
            vlcService: pool.vlcService(for: video),
            errorMessage: pool.error(for: video),
            showControls: showControls && !isVerticalDragging && !showVideoList,
            onToggleControls: toggleControls,
            onTogglePlayPause: { pool.togglePlayPause(for: video) }
        )
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "film")
                .font(.system(size: 44))
                .foregroundColor(.gray)
            Text("没有可播放的视频")
                .foregroundColor(.white)
        }
    }

    // MARK: - Playback

    private func startPlayback() {
        guard let video = currentVideo else { return }

        // 让相邻视频提前准备好，切换时才不会黑一下
        let range = max(0, currentIndex - preloadRange)...min(videos.count - 1, currentIndex + preloadRange)
        let window = Array(videos[range])
        let keepIDs = Set(window.map(\.id))

        pool.prepare(window: window)
        pool.play(video)
        pool.purge(keeping: keepIDs, current: video.id)
        scheduleControlsAutoHide()
    }

    /// 播完自动切下一条
    private func advanceToNextVideo() {
        guard currentIndex < videos.count - 1 else { return }
        withAnimation(.spring()) {
            currentIndex += 1
        }
    }

    // MARK: - Portrait Video List Drawer (竖屏 - 左侧滑出)

    @ViewBuilder
    private func portraitVideoListDrawer(geometry: GeometryProxy) -> some View {
        ZStack(alignment: .leading) {
            if showVideoList {
                // 规格要求：列表覆盖在当前视频上，视频保持清晰。
                // 所以这里只放一层透明的点击区用来关闭，不压黑。
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture { closeListDrawer() }
            }

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("视频列表")
                        .font(.headline)
                        .foregroundColor(.white)

                    Spacer()

                    Text("\(videos.count) 个视频")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.5))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)

                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(videos.enumerated()), id: \.element.id) { index, video in
                            PortraitVideoListRow(
                                video: video,
                                isSelected: index == currentIndex,
                                onTap: { selectVideo(at: index) }
                            )
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 40)
                }
            }
            .frame(width: geometry.size.width * 0.78, height: geometry.size.height, alignment: .top)
            .background(Color.black)
            .ignoresSafeArea(edges: .vertical)
            .offset(x: showVideoList ? 0 : -geometry.size.width * 0.78)
            .animation(.spring(response: 0.3, dampingFraction: 0.85), value: showVideoList)
        }
    }

    // MARK: - Landscape Video List Drawer (横屏 - 底部弹出)

    @ViewBuilder
    private func landscapeVideoListDrawer(geometry: GeometryProxy) -> some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 12) {
                VStack(spacing: 8) {
                    Capsule()
                        .fill(Color.white.opacity(0.3))
                        .frame(width: 40, height: 4)
                        .padding(.top, 12)

                    Text("下滑关闭")
                        .font(.caption2)
                        .foregroundColor(.white.opacity(0.5))
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture()
                        .onChanged { value in
                            if value.translation.height > 0 {
                                verticalDragOffset = value.translation.height
                            }
                        }
                        .onEnded { value in
                            if value.translation.height > 80 || value.velocity.height > 300 {
                                closeListDrawer()
                            }
                            verticalDragOffset = 0
                        }
                )

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(Array(videos.enumerated()), id: \.element.id) { index, video in
                            LandscapeVideoListRow(
                                video: video,
                                isSelected: index == currentIndex,
                                onTap: { selectVideo(at: index) }
                            )
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                LinearGradient(
                    colors: [.black.opacity(0.95), .black.opacity(0.85)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .offset(y: showVideoList ? 0 : 200)
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: showVideoList)
        }
    }

    // MARK: - Drag Handling

    private func handleDragChanged(_ value: DragGesture.Value, in geometry: GeometryProxy) {
        guard !showVideoList else { return }

        let horizontal = abs(value.translation.width)
        let vertical = abs(value.translation.height)

        if horizontal > vertical {
            // 竖屏：从左侧边缘右滑打开列表
            if !isLandscape, value.translation.width > 0 {
                isHorizontalDragging = true
                isVerticalDragging = false
                horizontalDragOffset = min(value.translation.width, geometry.size.width * 0.78)
            }
        } else {
            // 横屏：上滑直接弹出列表，不参与视频切换
            if isLandscape && value.translation.height < -50 {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    showVideoList = true
                }
                return
            }

            guard !isLandscape || !showVideoList else { return }

            isVerticalDragging = true
            isHorizontalDragging = false

            var offset = value.translation.height
            let maxOffset = geometry.size.height * 0.4

            // 首尾视频做阻尼，给用户"到头了"的反馈
            if currentIndex == 0 && offset > 0 {
                offset = min(offset, maxOffset) * 0.3
            } else if currentIndex == videos.count - 1 && offset < 0 {
                offset = max(offset, -maxOffset) * 0.3
            }
            verticalDragOffset = offset
        }
    }

    private func handleDragEnded(_ value: DragGesture.Value, in geometry: GeometryProxy) {
        // 竖屏：右滑打开列表
        if !isLandscape && isHorizontalDragging {
            if value.translation.width > 100 || value.velocity.width > 300 {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    showVideoList = true
                }
            }
            isHorizontalDragging = false
            horizontalDragOffset = 0
            return
        }

        // 横屏：上滑显示列表
        if isLandscape && value.translation.height < -100 && !isVerticalDragging {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                showVideoList = true
            }
            verticalDragOffset = 0
            return
        }

        guard isVerticalDragging else { return }

        let threshold = geometry.size.height * 0.15
        let velocity = value.velocity.height
        let shouldSwitchUp = value.translation.height < -threshold || velocity < -500
        let shouldSwitchDown = value.translation.height > threshold || velocity > 500

        isVerticalDragging = false
        withAnimation(.spring()) {
            verticalDragOffset = 0
        }

        if shouldSwitchUp && currentIndex < videos.count - 1 {
            currentIndex += 1
        } else if shouldSwitchDown && currentIndex > 0 {
            currentIndex -= 1
        }
    }

    // MARK: - List Controls

    private func closeListDrawer() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            showVideoList = false
            horizontalDragOffset = 0
            verticalDragOffset = 0
        }
    }

    private func selectVideo(at index: Int) {
        closeListDrawer()
        guard index != currentIndex, videos.indices.contains(index) else { return }
        currentIndex = index
    }

    // MARK: - Swipe Indicator

    @ViewBuilder
    private func swipeIndicator(geometry: GeometryProxy) -> some View {
        let progress = min(abs(verticalDragOffset) / (geometry.size.height * 0.3), 1.0)

        if verticalDragOffset < 0 && currentIndex < videos.count - 1 {
            VStack(spacing: 8) {
                Image(systemName: "chevron.up").font(.title)
                Text("下一个").font(.caption)
            }
            .foregroundColor(.white.opacity(0.5 + progress * 0.5))
            .scaleEffect(0.8 + progress * 0.2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, geometry.size.height * 0.1 + abs(verticalDragOffset) * 0.5)
            .allowsHitTesting(false)
        } else if verticalDragOffset > 0 && currentIndex > 0 {
            VStack(spacing: 8) {
                Text("上一个").font(.caption)
                Image(systemName: "chevron.down").font(.title)
            }
            .foregroundColor(.white.opacity(0.5 + progress * 0.5))
            .scaleEffect(0.8 + progress * 0.2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, geometry.size.height * 0.1 + abs(verticalDragOffset) * 0.5)
            .allowsHitTesting(false)
        }
    }

    // MARK: - Overlays

    private var topOverlay: some View {
        VStack {
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text("返回")
                    }
                    .font(.subheadline)
                    .foregroundColor(.white)
                    .padding(.vertical, 8)
                    .padding(.trailing, 8)
                }

                Spacer()

                Text(isLandscape ? "上滑显示列表" : "右滑显示列表")
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.5))

                Text("\(currentIndex + 1) / \(max(videos.count, 1))")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.white.opacity(0.8))
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            Spacer()
        }
        .background(
            LinearGradient(
                colors: [.black.opacity(0.6), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 120)
            .ignoresSafeArea()
            .allowsHitTesting(false),
            alignment: .top
        )
    }

    private func rightInfoBar(for video: VideoItem) -> some View {
        VStack(spacing: 8) {
            if !video.resolutionString.isEmpty {
                Text(video.resolutionString)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.cyan)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.5))
                    .cornerRadius(8)
            }

            if !video.isNativeFormat {
                Text(video.format.rawValue)
                    .font(.caption2)
                    .fontWeight(.medium)
                    .foregroundColor(.white.opacity(0.8))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.2))
                    .cornerRadius(6)
            }

            if !video.durationString.isEmpty {
                Text(video.durationString)
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.6))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.bottom, 120)
        .padding(.trailing, 16)
        .allowsHitTesting(false)
    }

    // MARK: - Controls

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.2)) {
            showControls.toggle()
        }
        if showControls {
            scheduleControlsAutoHide()
        } else {
            controlsTask?.cancel()
        }
    }

    private func scheduleControlsAutoHide() {
        controlsTask?.cancel()
        controlsTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation {
                showControls = false
            }
        }
    }
}

// MARK: - Player Pool

/// 统一管理竖向流里所有视频的播放器实例。
/// 关键点：服务只在 prepare/play 这类生命周期方法里创建，
/// 不在 View.body 里往 @State 字典里塞对象（那会导致运行时状态冲突）。
@MainActor
final class FeedPlayerPool: ObservableObject {
    @Published private(set) var nativeServices: [UUID: AVPlayerService] = [:]
    @Published private(set) var vlcServices: [UUID: VLCPlayerService] = [:]
    @Published private(set) var errors: [UUID: String] = [:]

    var onPlaybackEnded: (() -> Void)?

    /// 当前应该处在播放状态的视频。异步导出完成时用它决定要不要自动播，
    /// 否则预加载的（autoplay = false）视频导出完会一直停在第一帧。
    private var desiredPlayingID: UUID?

    func nativeService(for video: VideoItem) -> AVPlayerService? {
        nativeServices[video.id]
    }

    func vlcService(for video: VideoItem) -> VLCPlayerService? {
        vlcServices[video.id]
    }

    func error(for video: VideoItem) -> String? {
        errors[video.id]
    }

    // MARK: Preparation

    func prepare(window: [VideoItem]) {
        for video in window {
            guard !hasService(for: video) else { continue }
            makeService(for: video, autoplay: false)
        }
    }

    private func hasService(for video: VideoItem) -> Bool {
        nativeServices[video.id] != nil || vlcServices[video.id] != nil
    }

    /// 导出是异步的，回来时这条视频可能已经被回收掉了
    private func isStale(_ video: VideoItem) -> Bool {
        !hasService(for: video)
    }

    private func makeService(for video: VideoItem, autoplay: Bool) {
        switch video.playbackEngine {
        case .native:
            let service = AVPlayerService()
            service.onPlaybackEnded = { [weak self] in
                Task { @MainActor in self?.onPlaybackEnded?() }
            }
            nativeServices[video.id] = service

            switch video.source {
            case .photoLibrary(let asset):
                Task { [weak self] in
                    guard let avAsset = await PhotoAssetLoader.avAsset(for: asset) else {
                        self?.errors[video.id] = "无法读取这个相册视频"
                        return
                    }
                    guard let self, !self.isStale(video) else { return }
                    service.createPlayer(with: avAsset)
                    // 导出期间用户可能已经滑到别的视频了，
                    // 只有这条仍是"应该播放"的那条时才自动播
                    if self.desiredPlayingID == video.id {
                        service.play()
                    }
                }
            case .fileSystem(let url):
                service.createPlayer(for: url)
                if autoplay { service.play() }
            }

        case .vlc:
            // VLC 必须在有 UIView 之后才能创建，交给 cell 自己做；
            // 这里只建服务对象，让 cell 有东西可绑定
            let service = VLCPlayerService()
            service.onPlaybackEnded = { [weak self] in
                Task { @MainActor in self?.onPlaybackEnded?() }
            }
            vlcServices[video.id] = service
        }
    }

    // MARK: Transport

    func play(_ video: VideoItem) {
        desiredPlayingID = video.id

        for (id, service) in nativeServices where id != video.id {
            service.pause()
        }
        for (id, service) in vlcServices where id != video.id {
            service.pause()
        }

        if !hasService(for: video) {
            makeService(for: video, autoplay: true)
            return
        }

        if let service = nativeServices[video.id] {
            if service.player == nil {
                // 相册资源还在导出，导出完成的回调里会按 desiredPlayingID 补播
            } else {
                service.play()
            }
        } else if let service = vlcServices[video.id] {
            service.play()
        }
    }

    func togglePlayPause(for video: VideoItem) {
        if let service = nativeServices[video.id] {
            service.togglePlayPause()
        } else if let service = vlcServices[video.id] {
            service.togglePlayPause()
        }
    }

    func stopAll() {
        nativeServices.values.forEach { $0.pause() }
        vlcServices.values.forEach { $0.pause() }
    }

    // MARK: Cleanup

    func purge(keeping ids: Set<UUID>, current: UUID) {
        for (id, service) in nativeServices where !ids.contains(id) && id != current {
            service.destroyPlayer()
            nativeServices.removeValue(forKey: id)
        }
        for (id, service) in vlcServices where !ids.contains(id) && id != current {
            service.destroyPlayer()
            vlcServices.removeValue(forKey: id)
        }
        errors = errors.filter { ids.contains($0.key) || $0.key == current }
    }

    func teardown() {
        nativeServices.values.forEach { $0.destroyPlayer() }
        vlcServices.values.forEach { $0.destroyPlayer() }
        nativeServices.removeAll()
        vlcServices.removeAll()
        errors.removeAll()
    }
}

// MARK: - Portrait Video List Row

struct PortraitVideoListRow: View {
    let video: VideoItem
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "play.fill" : "film")
                    .font(.caption)
                    .foregroundColor(isSelected ? .cyan : .white.opacity(0.4))
                    .frame(width: 20)

                Text(video.title)
                    .font(.subheadline)
                    .foregroundColor(isSelected ? .cyan : .white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer()
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isSelected ? Color.cyan.opacity(0.15) : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Landscape Video List Row

struct LandscapeVideoListRow: View {
    let video: VideoItem
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                if isSelected {
                    Image(systemName: "play.fill")
                        .font(.caption)
                        .foregroundColor(.cyan)
                }

                Text(video.title)
                    .font(.subheadline)
                    .foregroundColor(isSelected ? .cyan : .white)
                    .lineLimit(1)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(
                Capsule()
                    .fill(isSelected ? Color.cyan.opacity(0.2) : Color.white.opacity(0.1))
            )
            .overlay(
                Capsule()
                    .stroke(isSelected ? Color.cyan : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Rotation Observer

extension View {
    func onRotate(perform action: @escaping (UIDeviceOrientation) -> Void) -> some View {
        onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            action(UIDevice.current.orientation)
        }
    }
}

extension UIDeviceOrientation {
    /// UIDeviceOrientation 自带 isValidInterfaceOrientation，这里只补一个
    /// 「是不是横屏」的便捷判断，避免各处重复比较。
    var isLandscapeInterface: Bool {
        self == .landscapeLeft || self == .landscapeRight
    }
}

// MARK: - Vertical Video Cell

struct VerticalVideoCell: View {
    let video: VideoItem
    let nativeService: AVPlayerService?
    let vlcService: VLCPlayerService?
    let errorMessage: String?
    let showControls: Bool
    let onToggleControls: () -> Void
    let onTogglePlayPause: () -> Void

    var body: some View {
        ZStack {
            Color.black

            if let nativeService {
                NativeFeedPlayer(service: nativeService)
            } else if let vlcService {
                VLCPlayerView(service: vlcService, url: video.fileURL)
            }

            // 单击显隐控制层，双击播放/暂停。
            // 用 exclusively(before:) 让双击优先，避免单击把双击吃掉。
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    TapGesture(count: 2)
                        .onEnded { onTogglePlayPause() }
                        .exclusively(
                            before: TapGesture(count: 1)
                                .onEnded { onToggleControls() }
                        )
                )

            if let errorMessage {
                Text(errorMessage)
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.9))
                    .padding(.horizontal, 24)
                    .multilineTextAlignment(.center)
            }

            if showControls {
                controlOverlay
            }

            // 暂停时显示播放徽标。徽标单独抽成子视图是为了让它
            // 自己订阅播放器状态，父视图重绘时状态不会丢。
            if let nativeService {
                NativePlayBadge(service: nativeService, onTap: onTogglePlayPause)
            } else if let vlcService {
                VLCPlayBadge(service: vlcService, onTap: onTogglePlayPause)
            }
        }
    }

    private var controlOverlay: some View {
        VStack {
            Spacer()

            VStack(alignment: .leading, spacing: 8) {
                Text(video.title)
                    .font(.headline)
                    .foregroundColor(.white)
                    .lineLimit(2)
                    .shadow(color: .black.opacity(0.5), radius: 2)

                HStack(spacing: 12) {
                    if !video.resolutionString.isEmpty {
                        Label(video.resolutionString, systemImage: "rectangle")
                    }
                    if video.format != .unknown {
                        Label(video.format.rawValue, systemImage: "film")
                    }
                    if !video.durationString.isEmpty {
                        Text(video.durationString)
                    }
                }
                .font(.caption)
                .foregroundColor(.white.opacity(0.7))

                if !video.fileSizeString.isEmpty {
                    Text(video.fileSizeString)
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.5))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .padding(.bottom, 24)
            .background(
                LinearGradient(
                    colors: [.clear, .black.opacity(0.85)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .allowsHitTesting(false)
            )
        }
        .allowsHitTesting(false)
    }
}

/// 播放/暂停徽标：自己订阅对应的播放器，避免父视图重绘时读不到状态
private struct NativePlayBadge: View {
    @ObservedObject var service: AVPlayerService
    let onTap: () -> Void

    var body: some View {
        if !service.isPlaying {
            PlayBadgeButton(action: onTap)
        }
    }
}

private struct VLCPlayBadge: View {
    @ObservedObject var service: VLCPlayerService
    let onTap: () -> Void

    var body: some View {
        if !service.isPlaying {
            PlayBadgeButton(action: onTap)
        }
    }
}

private struct PlayBadgeButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: 64, height: 64)

                Image(systemName: "play.fill")
                    .font(.title2)
                    .foregroundColor(.white)
                    .offset(x: 2)
            }
        }
        .buttonStyle(.plain)
    }
}

/// 竖向流里的原生播放器：用官方的 AVPlayerViewController 关掉自带控件，只输出画面
private struct NativeFeedPlayer: View {
    @ObservedObject var service: AVPlayerService

    var body: some View {
        Group {
            if let player = service.player {
                VideoSurfaceView(player: player)
                    .ignoresSafeArea()
                    .disabled(true)
            } else {
                Color.black.overlay(ProgressView().tint(.cyan))
            }
        }
    }
}

#Preview {
    let sampleVideos = (1...3).map { index in
        VideoItem(
            source: .fileSystem(URL(fileURLWithPath: "/tmp/test\(index).mp4")),
            title: "测试视频 \(index)"
        )
    }

    return VerticalVideoFeedView(videos: sampleVideos)
        .environmentObject(VideoManager())
        .preferredColorScheme(.dark)
}