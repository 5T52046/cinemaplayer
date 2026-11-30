//
//  VideoPlayerRepresentable.swift
//  CinemaPlayer
//
//  原生播放器的 SwiftUI 容器
//

import SwiftUI
import UIKit
import AVKit

/// 用官方的 AVPlayerViewController 承载播放，关掉系统控件后只输出画面。
///
/// 之所以不用 AVKit 的 `VideoPlayer`：它没有「隐藏播放控件」的开关，
/// 自带控件会和 App 自己的控制层重叠。而 `AVPlayerViewController`
/// 是 Apple 官方的播放容器，`showsPlaybackControls = false` 正好是
/// 「只要画面」的官方做法，比手写 AVPlayerLayer 更省心（全屏、
/// 尺寸适配、方向变化都交给系统处理）。
@MainActor
struct VideoSurfaceView: UIViewControllerRepresentable {
    let player: AVPlayer
    var videoGravity: AVLayerVideoGravity = .resizeAspect
    var backgroundColor: UIColor = .black

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.showsPlaybackControls = false
        controller.videoGravity = videoGravity
        controller.view.backgroundColor = backgroundColor
        controller.allowsPictureInPicturePlayback = false
        // 由 App 自己的进度记忆控制，不让系统写 Now Playing
        controller.updatesNowPlayingInfoCenter = false
        controller.view.isUserInteractionEnabled = false
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player {
            controller.player = player
        }
        if controller.videoGravity != videoGravity {
            controller.videoGravity = videoGravity
        }
        if controller.view.backgroundColor != backgroundColor {
            controller.view.backgroundColor = backgroundColor
        }
    }
}

// MARK: - Shared surface（同一个 UIView 在卡片/全屏之间搬移）

/// 同一个 AVPlayer 只创建一个 AVPlayerViewController。
/// 卡片和全屏共用它的 view：切换时把 view 从旧容器搬到新容器，
/// 不新建视图、不重新挂载 AVPlayerLayer，因此不会黑屏/错位。
@MainActor
final class SharedSurfaceStore {
    static let shared = SharedSurfaceStore()

    private var controllers: [ObjectIdentifier: AVPlayerViewController] = [:]
    private var lastContainers: [ObjectIdentifier: WeakView] = [:]
    private var previousContainers: [ObjectIdentifier: WeakView] = [:]
    private var overlayActive: Set<ObjectIdentifier> = []

    func controller(for player: AVPlayer) -> AVPlayerViewController {
        let key = ObjectIdentifier(player)
        if let controller = controllers[key] { return controller }

        let controller = AVPlayerViewController()
        controller.player = player
        controller.showsPlaybackControls = false
        controller.allowsPictureInPicturePlayback = false
        controller.updatesNowPlayingInfoCenter = false
        controller.view.isUserInteractionEnabled = false
        controller.view.backgroundColor = .systemBackground
        controller.view.isOpaque = true
        controllers[key] = controller
        return controller
    }

    func remember(container: UIView, for player: AVPlayer) {
        lastContainers[ObjectIdentifier(player)] = WeakView(container)
    }

    /// 搬运前记住旧容器，全屏退出时把 view 放回去
    func rememberPrevious(container: UIView, for player: AVPlayer) {
        previousContainers[ObjectIdentifier(player)] = WeakView(container)
    }

    func setOverlayActive(_ active: Bool, for player: AVPlayer) {
        let key = ObjectIdentifier(player)
        if active { overlayActive.insert(key) } else { overlayActive.remove(key) }
    }

    func isOverlayActive(_ player: AVPlayer) -> Bool {
        overlayActive.contains(ObjectIdentifier(player))
    }

    func restoreToPreviousContainer(for player: AVPlayer) {
        guard let container = previousContainers[ObjectIdentifier(player)]?.view else { return }
        let controller = controller(for: player)
        // 卡片始终是 aspectFit，全屏可能是 aspectFill，退出时恢复
        controller.videoGravity = .resizeAspect
        let view = controller.view!
        guard view.superview !== container else { return }
        view.removeFromSuperview()
        view.frame = container.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(view)
        container.setNeedsLayout()
    }

    func lastContainer(for player: AVPlayer) -> UIView? {
        lastContainers[ObjectIdentifier(player)]?.view
    }

    private final class WeakView {
        weak var view: UIView?
        init(_ view: UIView) { self.view = view }
    }
}

/// 强制子视图始终铺满自身 bounds；搬运/旋转后不会残留旧尺寸。
/// AVPlayerViewController 的 view 如果是在 bounds 为 0 时挂进来的，
/// 视频层会一直按 0 尺寸渲染、画面停住，所以 bounds 第一次有效时补一次布局。
final class PlayerContainerView: UIView {
    private var lastBounds: CGRect = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        subviews.forEach { $0.frame = bounds }

        if bounds != lastBounds, !bounds.isEmpty {
            lastBounds = bounds
            subviews.forEach { $0.setNeedsLayout() }
            layoutIfNeeded()
        }
    }
}

/// 只包裹 view，不额外创建播放器；同一个 player 的 view 全局唯一。
struct SharedVideoSurface: UIViewRepresentable {
    let player: AVPlayer
    var videoGravity: AVLayerVideoGravity = .resizeAspect
    var isOverlay: Bool = false

    func makeCoordinator() -> Coordinator { Coordinator(player: player, isOverlay: isOverlay) }

    func makeUIView(context: Context) -> UIView {
        let container = PlayerContainerView()
        container.backgroundColor = .systemBackground
        container.isOpaque = true
        container.clipsToBounds = true
        if isOverlay { SharedSurfaceStore.shared.setOverlayActive(true, for: player) }
        attach(controllerView: nil, to: container)
        container.setNeedsLayout()
        container.layoutIfNeeded()
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        // 全屏层存在时，卡片不要把自己的视图抢回去
        if !isOverlay, SharedSurfaceStore.shared.isOverlayActive(player) { return }
        attach(controllerView: nil, to: container)
        container.setNeedsLayout()
        container.layoutIfNeeded()
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        if coordinator.isOverlay {
            SharedSurfaceStore.shared.setOverlayActive(false, for: coordinator.player)
        }
        SharedSurfaceStore.shared.restoreToPreviousContainer(for: coordinator.player)
    }

    final class Coordinator {
        let player: AVPlayer
        let isOverlay: Bool
        init(player: AVPlayer, isOverlay: Bool) {
            self.player = player
            self.isOverlay = isOverlay
        }
    }

    private func attach(controllerView: UIView?, to container: UIView) {
        let controller = SharedSurfaceStore.shared.controller(for: player)
        controller.videoGravity = videoGravity

        let view = controller.view!
        if view.superview !== container {
            if let old = view.superview {
                SharedSurfaceStore.shared.rememberPrevious(container: old, for: player)
            }
            view.removeFromSuperview()
            view.frame = container.bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(view)
            container.setNeedsLayout()
        }
        SharedSurfaceStore.shared.remember(container: container, for: player)
    }
}


// MARK: - 官方 UIKit 玻璃按钮（可整体缩放）

/// SwiftUI 的 scaleEffect 不会缩放 glassEffect 那一层（系统单独渲染），
/// 所以「玻璃 + 图标一起缩」只能用 UIKit：UIVisualEffectView + UIGlassEffect
/// （iOS 26 官方 API），缩放作用在整个 view 上。
final class GlassControlView: UIView {
    var onTap: ((Int) -> Void)?

    private let dimView = UIView()
    private let titleLabel = UILabel()
    private let effectView: UIVisualEffectView
    private var iconViews: [UIImageView] = []
    private var symbols: [String] = []
    private var isCircle = false
    private var dim: CGFloat = 0.35

    override init(frame: CGRect) {
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect(style: .clear)
            effect.isInteractive = false
            effectView = UIVisualEffectView(effect: effect)
        } else {
            effectView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
        }
        super.init(frame: frame)

        dimView.isUserInteractionEnabled = false
        effectView.isUserInteractionEnabled = false
        titleLabel.textAlignment = .center
        titleLabel.isUserInteractionEnabled = false
        addSubview(dimView)
        addSubview(effectView)
        addSubview(titleLabel)
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(symbols newSymbols: [String], title: String?, circle: Bool, dim newDim: CGFloat, tint: UIColor, enabled: Bool = true) {
        isUserInteractionEnabled = enabled
        titleLabel.text = title
        titleLabel.textColor = tint
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.isHidden = title == nil
        alpha = enabled ? 1 : 0.5

        if let title {
            symbols = []
            iconViews.forEach { $0.removeFromSuperview() }
            iconViews = []
            setNeedsLayout()
            return
        }
        isCircle = circle
        dim = newDim
        dimView.backgroundColor = UIColor.black.withAlphaComponent(newDim)

        if symbols != newSymbols {
            symbols = newSymbols
            iconViews.forEach { $0.removeFromSuperview() }
            iconViews = newSymbols.map { name in
                let view = UIImageView(image: UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)))
                view.tintColor = tint
                view.contentMode = .center
                addSubview(view)
                return view
            }
        } else {
            iconViews.forEach { $0.tintColor = tint }
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let radius = bounds.height / 2
        for view in [dimView, effectView] as [UIView] {
            view.frame = bounds
            view.layer.cornerRadius = isCircle ? radius : radius
            view.layer.cornerCurve = .continuous
            view.clipsToBounds = true
        }

        titleLabel.frame = bounds

        let count = max(symbols.count, 1)
        let cellWidth = bounds.width / CGFloat(count)
        for (index, view) in iconViews.enumerated() {
            view.frame = CGRect(x: CGFloat(index) * cellWidth, y: 0, width: cellWidth, height: bounds.height)
        }
    }

    // MARK: 触摸

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        UIView.animate(withDuration: 0.10, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
            self.transform = CGAffineTransform(scaleX: 0.82, y: 0.82)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        springBack()
        guard let point = touches.first?.location(in: self), bounds.contains(point) else { return }
        let count = max(symbols.count, 1)
        let index = min(Int(point.x / (bounds.width / CGFloat(count))), count - 1)
        onTap?(index)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        springBack()
    }

    private func springBack() {
        UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 0.42, initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.transform = .identity
        }
    }
}

struct GlassControl: UIViewRepresentable {
    var symbols: [String] = []
    var title: String? = nil
    let circle: Bool
    let dim: CGFloat
    let tint: UIColor
    var enabled: Bool = true
    let onTap: (Int) -> Void

    func makeUIView(context: Context) -> GlassControlView {
        GlassControlView(frame: .zero)
    }

    func updateUIView(_ view: GlassControlView, context: Context) {
        view.configure(symbols: symbols, title: title, circle: circle, dim: dim, tint: tint, enabled: enabled)
        view.onTap = onTap
    }
}
