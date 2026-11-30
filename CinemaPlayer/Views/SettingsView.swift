//
//  SettingsView.swift
//  CinemaPlayer
//
//  设置页：按新版设计稿（378-2582）三张白卡还原。
//  隐藏入口（长按/点击）承载原有功能：清除缓存、去系统设置、导入。
//

import SwiftUI
import UIKit

@MainActor
struct SettingsView: View {
    @EnvironmentObject private var videoManager: VideoManager

    @AppStorage("appearanceMode") private var appearanceMode: AppearanceMode = .system
    @AppStorage("appLockEnabled") private var appLockEnabled = false
    @AppStorage("appLockGraceMinutes") private var appLockGraceMinutes = 15
    @AppStorage("autoPlay") private var autoPlay = true
    @AppStorage("rememberProgress") private var rememberProgress = true
    @AppStorage("defaultPlaybackRate") private var defaultPlaybackRate = 1.0

    @State private var cacheSizeText = "计算中…"
    @State private var showClearConfirm = false
    @State private var showImportedFiles = false
    @State private var showImport = false
    @State private var showEngineInfo = false

    private var version: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    private var importedCount: Int {
        videoManager.videos.filter { $0.fileURL != nil }.count
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            DesignTokens.canvas.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("设置")
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(DesignTokens.textPrimary)
                        .padding(.top, 20)
                        .padding(.bottom, 26)

                    playbackCard
                    storageCard
                    appearanceCard
                    lockCard
                    aboutCard
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 140)
            }
            .scrollIndicators(.hidden)
        }
        .task { await refreshCacheSize() }
        .sheet(isPresented: $showImportedFiles) {
            ImportedFilesSheet()
                .environmentObject(videoManager)
        }
        .sheet(isPresented: $showImport) {
            FileImportView()
                .environmentObject(videoManager)
        }
        .alert("解码引擎", isPresented: $showEngineInfo) {
            Button("好", role: .cancel) {}
        } message: {
            Text("MP4 / MOV 等系统支持的格式用 AVFoundation；MKV / AVI / FLV 等容器自动切换到 MobileVLCKit。")
        }
        .confirmationDialog("清除缩略图缓存？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清除", role: .destructive) {
                videoManager.clearThumbnailCache()
                Task { await refreshCacheSize() }
            }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: - Cards

    /// 启动锁定开关（默认关闭）
    private var lockCard: some View {
        SettingsCard {
            SettingsRow(icon: "faceid") {
                Text("打开时需要解锁")
            } trailing: {
                Toggle("", isOn: $appLockEnabled)
                    .labelsHidden()
                    .tint(DesignTokens.brandGreen)
            }

            SettingsRow(icon: "clock") {
                Text("免解锁时长")
            } trailing: {
                Menu {
                    ForEach([15, 30, 45, 60], id: \.self) { minutes in
                        Button {
                            appLockGraceMinutes = minutes
                        } label: {
                            if appLockGraceMinutes == minutes {
                                Label("\(minutes) 分钟", systemImage: "checkmark")
                            } else {
                                Text("\(minutes) 分钟")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text("\(appLockGraceMinutes) 分钟")
                            .font(.system(size: 15))
                            .foregroundStyle(DesignTokens.textSecondary)
                        Chevron()
                    }
                }
                .disabled(!appLockEnabled)
                .opacity(appLockEnabled ? 1 : 0.4)
            }
        }
    }

    /// 设计稿三张卡之外新增的一张，单独承载外观模式，保持原三卡尺寸不变。
    private var appearanceCard: some View {
        SettingsCard {
            SettingsRow(icon: "sun.max") {
                Text("外观模式")
            } trailing: {
                Menu {
                    ForEach(AppearanceMode.allCases) { mode in
                        Button {
                            appearanceMode = mode
                        } label: {
                            if mode == appearanceMode {
                                Label(mode.label, systemImage: "checkmark")
                            } else {
                                Text(mode.label)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(appearanceMode.label)
                            .font(.system(size: 15))
                            .foregroundStyle(DesignTokens.textSecondary)
                        Chevron()
                    }
                }
            }
        }
    }

    private var playbackCard: some View {
        SettingsCard {
            SettingsRow(icon: "clock.arrow.circlepath") {
                Text("记住播放进度")
            } trailing: {
                Toggle("", isOn: $rememberProgress)
                    .labelsHidden()
            }

            SettingsRow(icon: "play.circle") {
                Text("自动播放下一条")
            } trailing: {
                Toggle("", isOn: $autoPlay)
                    .labelsHidden()
            }

            SettingsRow(icon: "speedometer") {
                Text("默认播放速度")
            } trailing: {
                Menu {
                    ForEach([0.5, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                        Button {
                            defaultPlaybackRate = rate
                        } label: {
                            if rate == defaultPlaybackRate {
                                Label(rateLabel(rate), systemImage: "checkmark")
                            } else {
                                Text(rateLabel(rate))
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(rateLabel(defaultPlaybackRate))
                            .font(.system(size: 15))
                            .foregroundStyle(DesignTokens.textSecondary)
                        Chevron()
                    }
                }
            }
        }
    }

    private var storageCard: some View {
        SettingsCard {
            SettingsRow(icon: "photo.stack") {
                Text("缩略图缓存")
            } trailing: {
                Text(cacheSizeText)
                    .font(.system(size: 15))
                    .foregroundStyle(DesignTokens.textSecondary)
                    .monospacedDigit()
            }
            .contentShape(Rectangle())
            .contextMenu {
                Button(role: .destructive) {
                    showClearConfirm = true
                } label: {
                    Label("清除缓存", systemImage: "trash")
                }
            }

            SettingsRow(icon: "photo.on.rectangle") {
                Text("相册访问")
            } trailing: {
                Text(videoManager.photoLibraryAuthorized ? "已授权" : "未授权")
                    .font(.system(size: 15))
                    .foregroundStyle(videoManager.photoLibraryAuthorized
                                     ? DesignTokens.textSecondary
                                     : DesignTokens.brandGreen)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard !videoManager.photoLibraryAuthorized,
                      let url = URL(string: UIApplication.openSettingsURLString) else { return }
                UIApplication.shared.open(url)
            }

            SettingsRow(icon: "square.and.arrow.down") {
                Text("导入视频")
            } trailing: {
                Chevron()
            }
            .contentShape(Rectangle())
            .onTapGesture { showImport = true }

            SettingsRow(icon: "folder") {
                Text("已导入项目")
            } trailing: {
                HStack(spacing: 6) {
                    Text("\(importedCount)")
                        .font(.system(size: 15))
                        .foregroundStyle(DesignTokens.textSecondary)
                        .monospacedDigit()
                    Chevron()
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { showImportedFiles = true }
        }
    }

    private var aboutCard: some View {
        SettingsCard {
            SettingsRow(icon: "info.circle") {
                Text("版本")
            } trailing: {
                Text(version)
                    .font(.system(size: 15))
                    .foregroundStyle(DesignTokens.textSecondary)
                    .monospacedDigit()
            }

            SettingsRow(icon: "cpu") {
                Text("解码引擎")
            } trailing: {
                HStack(spacing: 6) {
                    Text("AVFoundation + MobileVLCKit")
                        .font(.system(size: 13))
                        .foregroundStyle(DesignTokens.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Chevron()
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { showEngineInfo = true }
        }
    }

    // MARK: - Helpers

    private func rateLabel(_ rate: Double) -> String {
        rate == 1.0 ? "正常(1.0x)" : String(format: "%.2gx", rate)
    }

    private func refreshCacheSize() async {
        let bytes = videoManager.cacheSize()

        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        cacheSizeText = bytes > 0 ? formatter.string(fromByteCount: bytes) : "0 KB"
    }
}

// MARK: - Building Blocks

private struct SettingsCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .padding(.horizontal, 21)
        .padding(.vertical, 17)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.surface, in: RoundedRectangle(cornerRadius: DesignTokens.settingsCardRadius, style: .continuous))
        .shadow(color: .black.opacity(0.05), radius: 14, y: 6)
    }
}

private struct SettingsRow<Label: View, Trailing: View>: View {
    let icon: String
    @ViewBuilder var label: Label
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .regular))
                .foregroundStyle(DesignTokens.textPrimary)
                .frame(width: 28, height: 28)

            label
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(DesignTokens.textPrimary)

            Spacer(minLength: 8)

            trailing
        }
        .frame(height: 60)
    }
}

private struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(DesignTokens.textTertiary)
    }
}

#Preview {
    SettingsView()
        .environmentObject(VideoManager())
}
