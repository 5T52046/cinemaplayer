// CinemaPlayer.xcodeproj - project.pbxproj

// 此文件用于 Xcode 项目配置
// 实际项目中需要使用 Xcode 创建或生成

// 项目信息:
// - 项目名称: CinemaPlayer
// - 最低支持版本: iOS 15.0
// - 语言: Swift
// - 界面: SwiftUI

// 依赖:
// - MobileVLCKit (通过 CocoaPods 安装)

// 文件结构:
// CinemaPlayer/
// ├── App/
// │   └── CinemaPlayerApp.swift
// ├── Models/
// │   ├── VideoItem.swift
// │   └── VideoFormat.swift
// ├── Views/
// │   ├── ContentView.swift
// │   ├── VideoListView.swift
// │   ├── VideoPlayerView.swift
// │   ├── FileImportView.swift
// │   ├── SettingsView.swift
// │   └── Components/
// ├── Services/
// │   ├── VideoManager.swift
// │   ├── AVPlayerService.swift
// │   └── VLCPlayerService.swift
// ├── Utils/
// │   └── VideoMetadataExtractor.swift
// └── Resources/
//     └── Assets.xcassets

// 初始化步骤:
// 1. 在 Xcode 中创建新的 iOS App 项目
// 2. 将上述文件复制到项目中
// 3. 在项目目录运行: pod install
// 4. 打开 CinemaPlayer.xcworkspace 开始开发