//
//  SystemVolume.swift
//  CinemaPlayer
//
//  系统音量读写
//

import UIKit
import AVFAudio
import MediaPlayer

/// 系统音量读写。
///
/// 按「优先官方实现」的约定，音量必须走 MPVolumeView —— iOS 没有提供
/// 直接设置媒体音量的公开 API，官方给出的办法是把 MPVolumeView 的
/// 内部 UISlider 挪到屏幕外再改它的值。这里把它藏在一个 1×1 的
/// 不可见区域里，只用来读写音量。
@MainActor
final class SystemVolume {
    static let shared = SystemVolume()

    private let volumeView = MPVolumeView(frame: CGRect(x: -1000, y: -1000, width: 1, height: 1))
    private weak var hostWindow: UIWindow?

    private init() {
        volumeView.showsRouteButton = false
        volumeView.showsVolumeSlider = false
        attachIfNeeded()
    }

    /// 必须在有窗口之后调用。视图没挂进窗口层级时，内部的 slider 不会被创建。
    func attachIfNeeded() {
        guard volumeView.superview == nil else { return }
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first else {
            return
        }
        window.addSubview(volumeView)
        hostWindow = window
    }

    private var slider: UISlider? {
        volumeView.subviews.compactMap { $0 as? UISlider }.first
    }

    var current: Float {
        attachIfNeeded()
        return slider?.value ?? AVAudioSession.sharedInstance().outputVolume
    }

    /// 设置音量 (0...1)。系统会在 slider 上异步生效，所以不能用它做实时读数。
    func set(_ value: Float) {
        attachIfNeeded()
        let clamped = min(max(value, 0), 1)
        // 直接给 slider 赋值，MPVolumeView 会把改动同步到系统音量
        slider?.value = clamped
    }
}