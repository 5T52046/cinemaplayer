//
//  ContentView.swift
//  CinemaPlayer
//
//  主视图：两个平级 Tab（视频 / 设置），系统 TabView。
//  悬浮玻璃 TabBar 由 iOS 26 系统提供，低版本回退标准底栏；关闭滚动缩小。
//

import SwiftUI
import UIKit
import LocalAuthentication

/// 设计变量（Figma：AAuwAJZ4KVqeM7jBZl61bR / 378-2525）
enum DesignTokens {
    // 语义色：浅色模式与设计稿一致，深色模式自动跟随系统
    static let textPrimary = Color(.label)                       // 浅 #090B0F / 深 白
    static let textSecondary = Color(.secondaryLabel)            // 浅 #6B717B / 深 次级白
    static let textTertiary = Color(.tertiaryLabel)              // 浅 #999FA8 / 深 三级白
    static let surface = Color(.secondarySystemGroupedBackground) // 卡片底：浅 白 / 深 #1C1C1E
    static let canvas = Color(.systemBackground)                 // 页面底：浅 白 / 深 黑
    static let divider = Color(.separator)                       // 分隔线
    static let accentBlue = Color(red: 0, green: 136 / 255, blue: 1)                    // #0088FF
    static let brandGreen = Color(red: 8 / 255, green: 197 / 255, blue: 98 / 255)       // #08C562
    static let placeholderGray = Color(.secondarySystemBackground) // 占位：自适应

    static let cardRadius: CGFloat = 28
    static let settingsCardRadius: CGFloat = 20
}

/// 外观模式，设置页与 ContentView 共用同一个 AppStorage key。
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

@MainActor
struct ContentView: View {
    @EnvironmentObject var videoManager: VideoManager
    @AppStorage("appearanceMode") private var appearanceMode: AppearanceMode = .system
    @AppStorage("appLockEnabled") private var appLockEnabled = false
    @AppStorage("appLockGraceMinutes") private var appLockGraceMinutes = 15

    @Environment(\.scenePhase) private var scenePhase
    @State private var wasBackground = false

    @State private var selectedTab = 0
    @StateObject private var lock = AppLockManager()

    var body: some View {
        TabView(selection: $selectedTab) {
            VideoListView()
                .tag(0)
                .tabItem {
                    Label("视频", systemImage: "diamond.fill")
                }

            SettingsView()
                .tag(1)
                .tabItem {
                    Label("设置", systemImage: "triangle.fill")
                }
        }
        .statusBarHidden(true)
        .tint(DesignTokens.accentBlue)
        .preferredColorScheme(appearanceMode.colorScheme)
        .overlay {
            if appLockEnabled && lock.isLocked {
                LockOverlay(message: lock.message) { lock.authenticate() }
            }
        }
        .task {
            lock.evaluate(enabled: appLockEnabled, graceMinutes: appLockGraceMinutes)
            await videoManager.loadAllVideos()
        }
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .active:
                if wasBackground {
                    wasBackground = false
                    lock.evaluate(enabled: appLockEnabled, graceMinutes: appLockGraceMinutes)
                }
            case .background:
                wasBackground = true
            default:
                break
            }
        }
    }
}

// MARK: - iOS 26 Liquid Glass（Apple 官方 API）

// 官方文档：
//   View.glassEffect(_:in:)           —— SwiftUI 26 "Applying Liquid Glass to custom views"
//   Glass.regular / .interactive()    —— 官方玻璃材质与触摸反馈
//   GlassEffectContainer(spacing:)    —— 让邻近玻璃元素共享采样区域、互相融合
// 原则：能用系统材质就不自绘背景；iOS 16–25 没有玻璃材质，回退官方 .ultraThinMaterial。

/// 官方两档材料：`.clear`（当前全站默认，更通透）、`.regular`（更浑，备用）。
/// `Glass` 本身是 iOS 26 才有的类型，这里用本地枚举包一层，部署目标仍是 16.0。
enum LiquidGlassStyle {
    case regular
    case clear
}

struct LiquidGlassButtonModifier<S: Shape>: ViewModifier {
    let style: LiquidGlassStyle
    let dim: Double
    let interactive: Bool
    let shape: S

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            // HIG：黑色暗层要垫在玻璃「背后」，不要 tint 进玻璃（会吃掉高光/折射）
            let base: Glass = style == .clear ? .clear : .regular
            content
                .background { shape.fill(Color.black.opacity(dim)) }
                .glassEffect(interactive ? base.interactive() : base, in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background(Color.black.opacity(dim), in: shape)
                .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
        }
    }
}

struct LiquidGlassContainerModifier: ViewModifier {
    let spacing: CGFloat

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

extension View {
    /// 官方 Liquid Glass 按钮材质（iOS 26+）；默认 `.clear`（更通透），
    /// 低版本回退超薄材质 + 阴影。
    func liquidGlassButton<S: Shape>(
        _ style: LiquidGlassStyle = .clear,
        dim: Double = 0,
        interactive: Bool = true,
        in shape: S
    ) -> some View {
        modifier(LiquidGlassButtonModifier(style: style, dim: dim, interactive: interactive, shape: shape))
    }

    /// 官方 GlassEffectContainer：统一玻璃采样，支持相邻元素形变融合。
    func liquidGlassContainer(spacing: CGFloat) -> some View {
        modifier(LiquidGlassContainerModifier(spacing: spacing))
    }

    /// 玻璃层的出现/消失用官方 GlassEffectTransition。
    /// 注意：opacity 对玻璃合成层不可靠，显隐请用「增删视图 + 本过渡」。
    @ViewBuilder
    func liquidGlassMaterialize() -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffectTransition(.materialize)
        } else {
            self
        }
    }
}

// MARK: - TabBar 透明度过渡

/// 系统 TabBar 只提供 `.toolbar(.hidden)` 硬切，拿不到淡入淡出。
/// 这里在视图层级里找到系统的 UITabBar，用公开的 UIView.alpha 做过渡；
/// 找不到时返回 false，调用方回退到 `.toolbar` 切换。
enum TabBarFader {
    @MainActor
    @discardableResult
    static func fade(to alpha: CGFloat, duration: TimeInterval) -> Bool {
        guard let bar = tabBar() else { return false }
        bar.isUserInteractionEnabled = alpha > 0.01
        UIView.animate(
            withDuration: duration,
            delay: 0,
            options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]
        ) {
            bar.alpha = alpha
        }
        return true
    }

    /// 直接置为隐藏（动画被打断或视图重建后的兜底）
    @MainActor
    static func forceHidden() {
        guard let bar = tabBar() else { return }
        bar.layer.removeAllAnimations()
        bar.alpha = 0
        bar.isUserInteractionEnabled = false
    }

    @MainActor
    static func reset() {
        guard let bar = tabBar() else { return }
        bar.layer.removeAllAnimations()
        bar.alpha = 1
        bar.isUserInteractionEnabled = true
    }

    @MainActor
    private static func tabBar() -> UITabBar? {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?
            .keyWindow
        guard let root = window?.rootViewController?.view else { return nil }
        return find(in: root)
    }

    private static func find(in view: UIView) -> UITabBar? {
        if let bar = view as? UITabBar { return bar }
        for sub in view.subviews {
            if let found = find(in: sub) { return found }
        }
        return nil
    }
}

#Preview {
    ContentView()
        .environmentObject(VideoManager())
}


// MARK: - 启动锁定

/// 冷启动的人脸/触控 ID 解锁。默认关闭，开关在设置页。
@MainActor
final class AppLockManager: ObservableObject {
    @Published var isLocked = false
    @Published var message: String?

    private let lastUnlockKey = "appLockLastUnlock"

    /// 冷启动与后台回前台都走这里：时间窗内直接放行
    func evaluate(enabled: Bool, graceMinutes: Int) {
        guard enabled else {
            isLocked = false
            return
        }
        guard !isLocked else { return }

        let last = UserDefaults.standard.double(forKey: lastUnlockKey)
        let grace = TimeInterval(max(graceMinutes, 0) * 60)
        if last > 0, Date().timeIntervalSince1970 - last < grace {
            isLocked = false
            return
        }
        isLocked = true
        authenticate()
    }

    func authenticate() {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            message = "此设备未设置面容 ID 或触控 ID"
            return
        }
        context.evaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            localizedReason: "解锁 CinemaPlayer"
        ) { [weak self] success, _ in
            Task { @MainActor in
                guard let self else { return }
                if success {
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: self.lastUnlockKey)
                    self.isLocked = false
                    self.message = nil
                } else {
                    self.message = "解锁失败，请重试"
                }
            }
        }
    }
}

private struct LockOverlay: View {
    let message: String?
    let onUnlock: () -> Void

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.regularMaterial)
                .ignoresSafeArea()

            VStack(spacing: 14) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("CinemaPlayer 已锁定")
                    .font(.system(size: 17, weight: .semibold))
                if let message {
                    Text(message)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                Button("用面容 ID 解锁", action: onUnlock)
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
            }
            .padding(28)
        }
    }
}


// MARK: - 按压回弹

/// 按下缩、松手 spring 回弹；尊重「减弱动态效果」。
struct PressableButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.92
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.62), value: configuration.isPressed)
    }
}


/// 滚动容器里按下状态（isPressed / DragGesture.onChanged）并不总是可靠，
/// 会出现「有时点不出回弹」。这里改成点击瞬间做一次缩放脉冲：
/// 命中就缩到 scale，再 spring 弹回，纯点击、必触发，也不影响滚动。
struct PressableGlass<Content: View>: View {
    var scale: CGFloat = 0.9
    let action: () -> Void
    @ViewBuilder var content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        content
            .scaleEffect(pulse && !reduceMotion ? scale : 1)
            .contentShape(Rectangle())
            .onTapGesture {
                guard !pulse else { return }
                action()

                withAnimation(.easeOut(duration: 0.08)) { pulse = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.52)) { pulse = false }
                }
            }
    }
}


/// iOS 26 官方：下滑时自动把底部 TabBar 缩小成胶囊，上滑/停止恢复
struct TabBarMinimizeModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
    }
}
