//
//  PlaybackGestureOverlay.swift
//  CinemaPlayer
//
//  播放器手势层：左侧滑亮度、右侧滑音量、横向滑进度
//

import SwiftUI
import UIKit

/// 规格文档里要求的三种边缘手势。
///
/// 这是「官方没有现成实现」的少数情况之一：iOS 没有提供
/// 「滑动手势调亮度/音量」的系统组件，只能自己算手势增量。
/// 亮度用官方的 `UIScreen.brightness`，音量走官方的 MPVolumeView。
@MainActor
struct PlaybackGestureOverlay: View {
    /// 当前播放进度 (0...1)，双向绑定：外部更新它，手势也改写它
    @Binding var progress: Double
    /// 播放时长（秒），用于显示跳转目标时间
    var duration: Double
    /// 手势结束，把进度提交给播放器
    var onCommit: (Double) -> Void
    /// 单击回调（显隐控制层）
    var onTap: () -> Void

    @State private var mode: Mode = .none
    @State private var startValue: CGFloat = 0

    private enum Mode {
        case none, brightness, volume, seek
    }

    /// 当前界面所在的屏幕。`UIScreen.main` 在 iOS 16 起被标记弃用，
    /// 官方推荐的取法是从 window scene 上拿。
    private static var screen: UIScreen? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .screen ?? UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?
            .screen
    }

    var body: some View {
        GeometryReader { geometry in
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { onTap() }
                .gesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { handleChanged($0, in: geometry) }
                        .onEnded { handleEnded($0, in: geometry) }
                )
                .overlay(alignment: .center) { indicator }
        }
    }

    // MARK: - Gesture

    private func handleChanged(_ value: DragGesture.Value, in geometry: GeometryProxy) {
        if mode == .none {
            let horizontal = abs(value.translation.width)
            let vertical = abs(value.translation.height)

            if horizontal > vertical {
                mode = .seek
                startValue = CGFloat(progress)
            } else if value.startLocation.x < geometry.size.width / 2 {
                mode = .brightness
                startValue = CGFloat(Self.screen?.brightness ?? 0.5)
            } else {
                mode = .volume
                startValue = CGFloat(SystemVolume.shared.current)
            }
        }

        // 满量程：纵向滑满整屏 = 0→1；横向滑满整屏宽度 = 0→100%
        let verticalDelta = -value.translation.height / max(geometry.size.height, 1)
        let horizontalDelta = value.translation.width / max(geometry.size.width, 1)

        switch mode {
        case .brightness:
            Self.screen?.brightness = min(max(startValue + verticalDelta, 0), 1)
        case .volume:
            SystemVolume.shared.set(Float(min(max(startValue + verticalDelta, 0), 1)))
        case .seek:
            progress = min(max(startValue + Double(horizontalDelta), 0), 1)
        case .none:
            break
        }
    }

    private func handleEnded(_ value: DragGesture.Value, in geometry: GeometryProxy) {
        if mode == .seek {
            onCommit(progress)
        }
        mode = .none
    }

    // MARK: - Indicator

    @ViewBuilder
    private var indicator: some View {
        switch mode {
        case .brightness:
            gestureIndicator(icon: "sun.max.fill", label: "亮度")
        case .volume:
            gestureIndicator(icon: "speaker.wave.2.fill", label: "音量")
        case .seek:
            seekIndicator
        case .none:
            EmptyView()
        }
    }

    private var seekIndicator: some View {
        Text(formatTime(progress * duration))
            .font(.system(size: 26, weight: .semibold).monospacedDigit())
            .foregroundColor(.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func gestureIndicator(icon: String, label: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
            Text(label)
                .font(.caption)
        }
        .foregroundColor(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .clipShape(Capsule())
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = total % 3600 / 60
        let s = total % 60
        return h > 0
            ? String(format: "%02d:%02d:%02d", h, m, s)
            : String(format: "%02d:%02d", m, s)
    }
}