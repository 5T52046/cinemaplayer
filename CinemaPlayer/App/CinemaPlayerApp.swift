//
//  CinemaPlayerApp.swift
//  CinemaPlayer
//
//  Created by Edy on 2024.
//

import SwiftUI
import AVFAudio

@main
struct CinemaPlayerApp: App {
    @StateObject private var videoManager = VideoManager()

    init() {
        configureAudioSession()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(videoManager)
        }
    }

    /// 默认使用可混音的 ambient，静音播放不会打断其他 App 的音乐。
    /// 只有用户主动打开声音时才切到 playback 抢占音频，见 AudioSessionManager。
    private func configureAudioSession() {
        AudioSessionManager.enterMutedMode()
    }
}

/// 音频会话生命周期：播放时激活，退出播放器时归还给其他 App。
/// setCategory / setActive 在真机上会阻塞几十毫秒，放到串行后台队列，
/// 避免点静音/进全屏时卡住主线程（会打断按压动画）。
enum AudioSessionManager {
    private static let queue = DispatchQueue(label: "cinema.audio.session", qos: .userInitiated)

    /// 静音播放：ambient + 混音，不打断其他 App 的音频
    static func enterMutedMode() {
        queue.async {
            do {
                try AVAudioSession.sharedInstance().setCategory(
                    .ambient,
                    mode: .moviePlayback,
                    options: [.mixWithOthers]
                )
            } catch {
                print("音频会话(静音)配置失败: \(error.localizedDescription)")
            }
        }
    }

    static func activate() {
        queue.async {
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .moviePlayback, options: [])
                try session.setActive(true)
            } catch {
                print("音频会话激活失败: \(error.localizedDescription)")
            }
        }
    }

    static func deactivate() {
        queue.async {
            do {
                try AVAudioSession.sharedInstance()
                    .setActive(false, options: .notifyOthersOnDeactivation)
            } catch {
                print("音频会话释放失败: \(error.localizedDescription)")
            }
        }
    }
}
