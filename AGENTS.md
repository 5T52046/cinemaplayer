# AGENTS.md — CinemaPlayer 工作约定

## 技术选型：优先官方实现

**能用 Apple 官方 UIKit / SwiftUI / 系统框架实现的，一律用官方的，不要自造。**

选型顺序（从左到右，能用左边就不用右边）：

1. SwiftUI 原生修饰符与容器（`NavigationStack`、`TabView`、`fullScreenCover`、`searchable`…）
2. UIKit 官方控件（`PHPickerViewController`、`UIDocumentPickerViewController`、`UIContextMenuInteraction`…）
3. 系统框架（AVKit 的 `VideoPlayer`、PhotosUI、QuickLook、`AVAssetImageGenerator`…）
4. 自己写的 `UIViewRepresentable` / 自造手势 / 自造控件
5. 第三方库

判断标准很简单：如果系统已经提供了做这件事的组件，就直接用，不要因为「想控制得更细」而重写一遍。自造层会带来复用错误、手势冲突、状态丢失这类难查的 bug，代价远高于它带来的可控性。

### 什么样的算例外

只有在官方 API 明确做不到时才自造，并且要在代码注释里写清理由。已存在的合理例外：

- `MobileVLCKit` — AVFoundation 不支持 MKV/AVI/FLV/WebM/WMV 这些容器，属于官方能力缺失。
- `VLCPlayerView`（`UIViewRepresentable`）— VLC 要求传一个 `UIView` 作为 `drawable`，没有 SwiftUI 原生接口。
- `PlaybackGestureOverlay` — iOS 没有「屏幕上滑动调亮度/音量」的系统组件，只能自己算手势增量；底层的亮度和音量仍是官方的 `UIScreen.brightness` 和 `MPVolumeView`。

其余「只要画面不要控件」的场景已经统一用官方 `AVPlayerViewController`（`showsPlaybackControls = false`）实现，见 `VideoPlayerRepresentable.swift`，不要再新增 `AVPlayerLayer` 包装。

新增这类例外时，同样在文件顶部注释说明「官方为什么不行」。

## 其他约定

- 部署目标 iOS 16.0。用到 iOS 17+ 的 API 必须加 `#available`。
- 所有 `@Published` 的状态变更必须在主线程；后台回调统一 `Task { @MainActor in ... }`。
- 相册视频没有稳定文件路径，一律走 `PHImageManager.requestAVAsset`；不要拼临时目录路径。
- `VideoItem.id` 每次加载都会变，做持久化/缓存 key 必须用 `storageKey`。
- 工程用 CocoaPods：改动依赖后跑 `pod install`，打开 `CinemaPlayer.xcworkspace`。**不要**直接跑 `xcodegen`，它会覆盖 pbxproj 里的 Pods 引用。