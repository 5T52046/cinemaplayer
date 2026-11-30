//
//  VideoManager.swift
//  CinemaPlayer
//
//  视频管理器 - 负责管理视频列表、权限、数据加载
//

import Foundation
import Photos
import UIKit
import Combine

@MainActor
final class VideoManager: ObservableObject {
    // MARK: - Published Properties

    @Published var videos: [VideoItem] = []
    @Published var isLoading = false
    @Published var errorMessage: String?

    // 权限状态
    @Published private(set) var photoLibraryAuthorized = false

    // 当前播放的视频
    @Published var currentPlayingVideo: VideoItem?

    // MARK: - Private Properties

    private let metadataExtractor = VideoMetadataExtractor()
    private var cancellables = Set<AnyCancellable>()

    /// 持有已经开启的 security scope，保证整个运行期都能读外部文件
    private var activeScopes: [URL] = []

    /// 缩略图磁盘缓存目录
    private lazy var thumbnailCacheDirectory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// 导入目录
    lazy var importDirectory: URL = {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("ImportedVideos", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    // MARK: - Initialization

    init() {
        checkPhotoLibraryPermission()
    }

    // MARK: - Permission

    /// 检查相册权限
    func checkPhotoLibraryPermission() {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized, .limited:
            photoLibraryAuthorized = true
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] status in
                Task { @MainActor in
                    self?.photoLibraryAuthorized = (status == .authorized || status == .limited)
                }
            }
        default:
            photoLibraryAuthorized = false
        }
    }

    // MARK: - Load Videos

    /// 加载所有视频（相册 + 文件）
    func loadAllVideos() async {
        isLoading = true
        errorMessage = nil

        var loaded: [VideoItem] = []

        // 相册视频：先拿到 asset 列表，再并发回填元数据
        // 用户可以在「已导入项目」里把相册整组隐藏
        if photoLibraryAuthorized && PhotoLibraryVisibility.isEnabled {
            loaded.append(contentsOf: await loadPhotoLibraryVideos())
        }

        // 旧版本复制进沙盒的文件（兼容）
        loaded.append(contentsOf: await loadLocalFiles())
        // 新：外部文件 / 文件夹引用（不复制）
        loaded.append(contentsOf: await loadReferencedVideos())

        videos = loaded
        isLoading = false

        // 缩略图后置加载：列表先出骨架，缩略图回来再补，
        // 这样相册里有几百个视频时不用等全部解码完才看到界面
        loadThumbnailsProgressively(for: loaded)
    }

    /// 从相册加载视频（元数据同步取，缩略图稍后补）
    private func loadPhotoLibraryVideos() async -> [VideoItem] {
        let fetchOptions = PHFetchOptions()
        fetchOptions.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
        fetchOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]

        let fetchResult = PHAsset.fetchAssets(with: fetchOptions)
        guard fetchResult.count > 0 else { return [] }

        var items: [VideoItem] = []
        items.reserveCapacity(fetchResult.count)

        fetchResult.enumerateObjects { asset, _, _ in
            items.append(Self.makePhotoItem(from: asset))
        }

        return items
    }

    /// 逐条补缩略图，回来一条刷一条。
    /// 分批解码（每批 4 个），相册里有几百个视频时不会一次把 PHImageManager 打满。
    private func loadThumbnailsProgressively(for items: [VideoItem]) {
        let directory = thumbnailCacheDirectory
        let extractor = metadataExtractor
        let batchSize = 4

        Task { [weak self] in
            var start = 0

            while start < items.count {
                let batch = Array(items[start..<min(start + batchSize, items.count)])
                start += batchSize

                await withTaskGroup(of: (UUID, UIImage?).self) { group in
                    for item in batch {
                        group.addTask {
                            let image: UIImage?
                            if let asset = item.photoAsset {
                                image = await ThumbnailLoader.image(
                                    for: asset,
                                    cacheDirectory: directory,
                                    storageKey: item.storageKey
                                )
                            } else if let url = item.fileURL {
                                if let cached = ThumbnailLoader.cachedImage(in: directory, for: item.storageKey) {
                                    image = cached
                                } else {
                                    image = await extractor.generateThumbnail(from: url)
                                    if let image {
                                        ThumbnailLoader.store(image, in: directory, for: item.storageKey)
                                    }
                                }
                            } else {
                                image = nil
                            }
                            return (item.id, image)
                        }
                    }

                    for await (id, image) in group {
                        guard let image else { continue }
                        // 列表可能已经被重新加载过，按 id 找回正确的位置
                        if let index = self?.videos.firstIndex(where: { $0.id == id }) {
                            self?.videos[index].thumbnail = image
                        }
                    }
                }
            }
        }
    }

    /// PHAsset 的基础元数据同步读取，避免为每条视频都开一个异步任务
    private static func makePhotoItem(from asset: PHAsset) -> VideoItem {
        let resources = PHAssetResource.assetResources(for: asset)
        let videoResource = resources.first(where: { $0.type == .video }) ?? resources.first

        var item = VideoItem(
            source: .photoLibrary(asset),
            // 官方 API 就能拿到原始文件名，不用对 PHAsset 做 KVC
            title: videoResource?.originalFilename ?? "视频 \(asset.localIdentifier.prefix(6))"
        )
        item.duration = asset.duration
        item.creationDate = asset.creationDate
        item.width = asset.pixelWidth
        item.height = asset.pixelHeight

        if let type = videoResource?.uniformTypeIdentifier {
            item.format = Self.format(fromUniformType: type)
        }
        return item
    }

    /// 相册资源的编码信息只能从 UTI 推断（如 com.apple.quicktime-movie + hevc）
    private static func format(fromUniformType identifier: String) -> VideoFormat {
        let uti = identifier.lowercased()
        if uti.contains("hevc") || uti.contains("h265") { return .hevc }
        if uti.contains("h264") || uti.contains("avc1") { return .h264 }
        if uti.contains("prores") { return .proRes }
        if uti.contains("av1") { return .av1 }
        if uti.contains("vp9") { return .vp9 }
        return .unknown
    }

    // MARK: - Referenced imports（不复制文件）

    /// 添加文件引用（多个文件逐个调用）
    func addFileReference(from url: URL) throws {
        let data = try makeBookmark(for: url)
        ImportedReferences.addFile(data)
    }

    /// 添加文件夹引用（递归扫描里面的视频）
    func addFolderReference(from url: URL) throws {
        let data = try makeBookmark(for: url)
        ImportedReferences.addFolder(data)
    }

    private func makeBookmark(for url: URL) throws -> Data {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        if let data = try? url.bookmarkData(
            options: .minimalBookmark,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            return data
        }

        // 部分 File Provider 不支持 minimalBookmark，退化为普通 bookmark
        do {
            return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            throw VideoError.referenceFailed(error.localizedDescription)
        }
    }

    /// 释放某个外部文件/文件夹的 security scope，避免移除后再导入拿不到访问权限
    private func releaseScope(for url: URL) {
        guard let index = activeScopes.firstIndex(where: { $0.path == url.path }) else { return }
        let scoped = activeScopes.remove(at: index)
        scoped.stopAccessingSecurityScopedResource()
    }

    /// 解析文件 / 文件夹引用，生成视频列表。引用失效的跳过。
    private func loadReferencedVideos() async -> [VideoItem] {
        var items: [VideoItem] = []

        for data in ImportedReferences.fileBookmarks() {
            guard let url = ImportedReferences.resolve(data) else { continue }
            if url.startAccessingSecurityScopedResource() { activeScopes.append(url) }
            guard Self.isVideoFile(url), FileManager.default.fileExists(atPath: url.path) else { continue }

            var item = await createVideoItem(from: url)
            item.referenceKey = ImportedReferences.id(for: data)
            items.append(item)
        }

        for data in ImportedReferences.folderBookmarks() {
            guard let root = ImportedReferences.resolve(data) else { continue }
            if root.startAccessingSecurityScopedResource() { activeScopes.append(root) }

            let folderID = ImportedReferences.id(for: data)
            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .creationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for case let fileURL as URL in enumerator where Self.isVideoFile(fileURL) {
                let relativePath = fileURL.path.replacingOccurrences(of: root.path + "/", with: "")
                let key = folderID + "|" + relativePath
                if ImportedReferences.isExcluded(key) { continue }

                var item = await createVideoItem(from: fileURL)
                item.referenceKey = key
                item.folderName = root.lastPathComponent
                items.append(item)
            }
        }

        return items
    }

    // MARK: - Files

    /// 加载本地文件
    private func loadLocalFiles() async -> [VideoItem] {
        guard FileManager.default.fileExists(atPath: importDirectory.path) else { return [] }

        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(
                at: importDirectory,
                includingPropertiesForKeys: [.fileSizeKey, .creationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
            )
        } catch {
            print("读取本地文件失败: \(error.localizedDescription)")
            return []
        }

        var items: [VideoItem] = []
        for fileURL in files where Self.isVideoFile(fileURL) {
            let item = await createVideoItem(from: fileURL)
            items.append(item)
        }

        // 文件按创建时间倒序，与相册保持一致
        return items.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
    }

    private static func isVideoFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        let known = ["mp4", "mov", "m4v", "mkv", "avi", "flv", "webm", "wmv", "ts", "m2ts", "mts"]
        return known.contains(ext)
    }

    /// 从文件 URL 创建 VideoItem
    private func createVideoItem(from url: URL) async -> VideoItem {
        var item = VideoItem(source: .fileSystem(url), title: url.lastPathComponent)

        let metadata = await metadataExtractor.extract(from: url)
        item.duration = metadata.duration
        item.width = metadata.width
        item.height = metadata.height
        item.frameRate = metadata.frameRate
        item.fileSize = metadata.fileSize
        item.format = metadata.format
        item.creationDate = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate)

        item.thumbnail = await thumbnail(for: url, storageKey: item.storageKey)
        return item
    }

    private func thumbnail(for url: URL, storageKey: String) async -> UIImage? {
        if let cached = ThumbnailLoader.cachedImage(in: thumbnailCacheDirectory, for: storageKey) {
            return cached
        }

        let image = await metadataExtractor.generateThumbnail(from: url)
        if let image {
            ThumbnailLoader.store(image, in: thumbnailCacheDirectory, for: storageKey)
        }
        return image
    }

    // MARK: - Import

    /// 导入文件到 App（从 Document Picker 选择后调用）
    func importFile(from url: URL) async throws {
        let destinationURL = uniqueDestination(for: url.lastPathComponent)

        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }

        do {
            try FileManager.default.copyItem(at: url, to: destinationURL)
        } catch {
            throw VideoError.importFailed
        }

        let item = await createVideoItem(from: destinationURL)
        videos.insert(item, at: 0)
    }

    /// 从相册导入（PHPicker 拿到的视频）
    func importPhotoAsset(with identifier: String) async throws {
        let result = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
        guard let asset = result.firstObject else {
            throw VideoError.fileNotFound
        }

        let destinationURL: URL

        // 优先复制原始文件，保留原始编码与画质
        let resources = PHAssetResource.assetResources(for: asset)
        guard let resource = resources.first(where: { $0.type == .video }) ?? resources.first else {
            throw VideoError.importFailed
        }

        // 用原始文件名和扩展名，否则导入的 HEVC .MOV 会被当成 .mp4，
        // 后面的容器判断会跟着错
        destinationURL = uniqueDestination(for: resource.originalFilename)

        do {
            try await PHAssetResourceManager.default().writeData(
                for: resource,
                toFile: destinationURL,
                options: nil
            )
        } catch {
            // 原始资源写不出来时，退回到导出 AVAsset
            guard let assetURL = await PhotoAssetLoader.exportURL(for: asset) else {
                throw VideoError.importFailed
            }
            try FileManager.default.copyItem(at: assetURL, to: destinationURL)
        }

        let item = await createVideoItem(from: destinationURL)
        videos.insert(item, at: 0)
    }

    /// 避免同名文件互相覆盖
    private func uniqueDestination(for filename: String) -> URL {
        let base = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        var candidate = importDirectory.appendingPathComponent(filename)
        var index = 2

        while FileManager.default.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            candidate = importDirectory.appendingPathComponent(name)
            index += 1
        }

        return candidate
    }

    // MARK: - Delete

    /// 删除视频
    /// 相册视频只从本 App 的列表里移除，不会动用户的相册。
    /// 外部引用的文件只移除引用，不删除原文件。
    func deleteVideo(_ video: VideoItem) async {
        await deleteVideos([video])
    }

    /// 批量移除，只重排/刷新一次列表，避免逐条删除时界面闪烁
    func deleteVideos(_ targets: [VideoItem]) async {
        guard !targets.isEmpty else { return }

        for video in targets {
            if let key = video.referenceKey {
                ImportedReferences.removeReference(key: key)
                if let url = video.fileURL { releaseScope(for: url) }
                ThumbnailLoader.remove(in: thumbnailCacheDirectory, for: video.storageKey)
            } else if case .fileSystem(let url) = video.source {
                // 旧版本复制进沙盒的文件才真正删除
                try? FileManager.default.removeItem(at: url)
                ThumbnailLoader.remove(in: thumbnailCacheDirectory, for: video.storageKey)
            }

            PlaybackProgressStore.shared.clear(forKey: video.storageKey)
        }

        let ids = Set(targets.map(\.id))
        videos.removeAll { ids.contains($0.id) }
    }

    /// 清空缩略图缓存
    func clearThumbnailCache() {
        try? FileManager.default.removeItem(at: thumbnailCacheDirectory)
        try? FileManager.default.createDirectory(at: thumbnailCacheDirectory, withIntermediateDirectories: true)
    }

    /// 缓存目录占用
    func cacheSize() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: thumbnailCacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey]
        ) else { return 0 }

        var total: Int64 = 0
        for case let url as URL in enumerator {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(size)
        }
        return total
    }
}

// MARK: - Imported references store

/// 外部文件/文件夹引用（security-scoped bookmark）的持久化。
/// 只存引用，不复制文件；移除引用不会动用户的原始文件。
enum ImportedReferences {
    private static let filesKey = "cinema.imported.fileBookmarks"
    private static let foldersKey = "cinema.imported.folderBookmarks"
    private static let excludesKey = "cinema.imported.excludedKeys"

    static func id(for data: Data) -> String {
        data.base64EncodedString()
    }

    static func addFile(_ data: Data) {
        var list = fileBookmarks()
        if let newURL = resolve(data) {
            list.removeAll { resolve($0)?.path == newURL.path }
        }
        list.append(data)
        UserDefaults.standard.set(list, forKey: filesKey)
    }

    /// 移除整个文件夹引用（只删引用，不动源文件）
    static func removeFolder(id folderID: String) {
        var list = folderBookmarks()
        list.removeAll { id(for: $0) == folderID }
        UserDefaults.standard.set(list, forKey: foldersKey)

        var excludes = excludedKeys()
        excludes = excludes.filter { !$0.hasPrefix(folderID + "|") }
        UserDefaults.standard.set(Array(excludes), forKey: excludesKey)
    }

    static func addFolder(_ data: Data) {
        var list = folderBookmarks()
        if let newURL = resolve(data) {
            list.removeAll { resolve($0)?.path == newURL.path }
        }
        list.append(data)
        UserDefaults.standard.set(list, forKey: foldersKey)

        // 重新导入同一个文件夹时，清掉该文件夹下"已移除"的排除记录，
        // 否则用户会觉得文件夹导不进来（里面的视频全被排除）。
        let folderID = id(for: data)
        var excludes = excludedKeys()
        excludes = excludes.filter { !$0.hasPrefix(folderID + "|") }
        UserDefaults.standard.set(Array(excludes), forKey: excludesKey)
    }

    static func fileBookmarks() -> [Data] {
        UserDefaults.standard.array(forKey: filesKey) as? [Data] ?? []
    }

    static func folderBookmarks() -> [Data] {
        UserDefaults.standard.array(forKey: foldersKey) as? [Data] ?? []
    }

    static func resolve(_ data: Data) -> URL? {
        var stale = false
        return try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        )
    }

    /// key 为文件 bookmark id，或 "文件夹id|相对路径"（文件夹内的单个视频）
    static func removeReference(key: String) {
        if key.contains("|") {
            addExclusion(key)
            return
        }

        var list = fileBookmarks()
        list.removeAll { id(for: $0) == key }
        UserDefaults.standard.set(list, forKey: filesKey)
    }

    static func isExcluded(_ key: String) -> Bool {
        excludedKeys().contains(key)
    }

    private static func excludedKeys() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: excludesKey) ?? [])
    }

    private static func addExclusion(_ key: String) {
        var set = excludedKeys()
        set.insert(key)
        UserDefaults.standard.set(Array(set), forKey: excludesKey)
    }
}

// MARK: - Errors

enum VideoError: LocalizedError {
    case accessDenied
    case fileNotFound
    case importFailed
    case referenceFailed(String)

    var errorDescription: String? {
        switch self {
        case .accessDenied:
            return "无法访问文件，请重新选择"
        case .fileNotFound:
            return "文件不存在"
        case .importFailed:
            return "导入失败，请确认文件是有效的视频"
        case .referenceFailed(let message):
            return "无法保存文件引用：\(message)"
        }
    }
}