# Cinema Player 🎬

一款影院风格的 iOS 视频播放器，支持苹果相机拍摄的所有格式以及常见第三方格式。

## ✨ 功能特性

- **相册视频播放** - 直接读取和播放相册中的视频
- **文件导入** - 支持从文件 App、隔空投送导入视频
- **全格式支持** - 原生 + VLC 双解码引擎
- **影院风格 UI** - 沉浸式深色主题设计
- **播放进度记忆** - 下次继续观看
- **多种播放速度** - 0.5x ~ 2.0x

## 🚀 快速开始

```bash
git clone https://github.com/5T52046/cinemaplayer.git
cd cinemaplayer
pod install          # 需要 CocoaPods（gem install cocoapods）
open CinemaPlayer.xcworkspace
```

- **必须打开 `CinemaPlayer.xcworkspace`**（不是 `.xcodeproj`），否则 Pods 依赖无法链接
- 在 Xcode 的 *Signing & Capabilities* 里选择你自己的 Team，Bundle Identifier 改成你自己的
- 最低支持 **iOS 16.0**，编译需要 **Xcode 16+**

## 🎥 支持的格式

### 原生支持 (AVKit)
| 格式 | 说明 |
|------|------|
| HEVC (H.265) | iPhone 默认拍摄格式 |
| H.264 | 兼容模式 |
| ProRes | 专业视频格式 |
| MP4/MOV/M4V | 常见容器 |

### VLC 解码支持
| 格式 | 说明 |
|------|------|
| MKV | 高清视频常见格式 |
| AVI | 传统视频格式 |
| FLV | Flash 视频 |
| WebM | 开源视频格式 |
| WMV | Windows 视频 |

## 📁 项目结构

```
CinemaPlayer/
├── App/
│   └── CinemaPlayerApp.swift          # 应用入口 + 音频会话
├── Models/
│   ├── VideoItem.swift                # 视频数据模型
│   └── VideoFormat.swift              # 格式 / 解码引擎判定
├── Views/
│   ├── ContentView.swift              # 主视图
│   ├── VideoListView.swift            # 视频列表
│   ├── VideoPlayerView.swift          # 传统播放器
│   ├── VideoPlayerRepresentable.swift # 官方 AVPlayerViewController 容器
│   ├── PlaybackGestureOverlay.swift   # 亮度/音量/进度手势
│   ├── VerticalVideoFeedView.swift    # 刷视频模式
│   ├── FileImportView.swift           # 文件 / 相册导入
│   └── SettingsView.swift             # 设置
├── Services/
│   ├── VideoManager.swift             # 视频管理
│   ├── MediaLoader.swift              # 相册资源解析 + 缩略图缓存
│   ├── AVPlayerService.swift          # 原生播放
│   ├── VLCPlayerService.swift         # VLC 播放
│   ├── PlaybackProgressStore.swift    # 播放进度持久化
│   └── SystemVolume.swift             # 系统音量读写
└── Utils/
    └── VideoMetadataExtractor.swift   # 元数据提取
```

## 📐 技术约定

**能用 Apple 官方 UIKit / SwiftUI / 系统框架实现的，一律用官方的。** 详细说明见 [AGENTS.md](AGENTS.md)。

## 🚀 快速开始

### 1. 安装 CocoaPods（如果未安装）
```bash
sudo gem install cocoapods
```

### 2. 安装依赖
```bash
cd CinemaPlayer
pod install
```

### 3. 在 Xcode 中打开项目
```bash
open CinemaPlayer.xcworkspace
```

### 4. 配置开发者账号
在 Xcode 中选择你的开发者团队

### 5. 运行项目
选择模拟器或真机运行

## 🔧 技术栈

- **UI Framework**: SwiftUI
- **最低版本**: iOS 16.0
- **原生播放**: AVKit / AVFoundation（`AVPlayerViewController`）
- **第三方解码**: MobileVLCKit 3.7.5
- **数据存储**: FileManager + UserDefaults

## 📱 权限需求

| 权限 | 用途 |
|------|------|
| 相册访问 | 读取相册中的视频 |
| 后台音频 | 支持后台播放 |

## 🎨 设计特点

- **影院风格** - 深色主题，沉浸式体验
- **流畅动画** - 丝滑的过渡效果
- **直觉操作** - 点击显示/隐藏控制
- **信息清晰** - 分辨率、格式、时长一目了然

## 🛠 开发计划

- [x] 相册视频播放（PHImageManager 导出 AVAsset）
- [x] MKV/AVI/WebM 等格式播放（VLC drawable 绑定）
- [x] 相册导入（PHPickerViewController）
- [x] 播放进度记忆
- [x] 手势控制（左侧亮度 / 右侧音量 / 横向进度）
- [x] 后台音频（AVAudioSession）
- [ ] 字幕支持 (SRT/ASS)
- [ ] 画中画模式
- [ ] 视频分类文件夹
- [ ] 网络流媒体 (WebDAV/SMB)

## 📄 许可证

MIT License

---

Made with ❤️ using SwiftUI

## 📄 License

[MIT](LICENSE) © 2026 5T52046
