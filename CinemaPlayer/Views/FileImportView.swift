//
//  FileImportView.swift
//  CinemaPlayer
//
//  导入页（引用式导入，不复制文件）：
//  - 文件：可多选，只保存 security-scoped bookmark
//  - 文件夹：递归扫描其中的视频，同样只保存引用
//  - 已导入项目：设置页进入的三页管理 sheet（文件夹 / 已标记删除 / 移除 N 项）
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers
import PhotosUI

@MainActor
struct FileImportView: View {
    @EnvironmentObject var videoManager: VideoManager
    @Environment(\.dismiss) private var dismiss

    @State private var showDocumentPicker = false
    @State private var showFolderPicker = false
    @State private var isImporting = false
    @State private var importStatus = ""
    @State private var importError: String?

    private var supportedTypes: [UTType] {
        var types: [UTType] = [.movie, .video, .mpeg4Movie, .quickTimeMovie]
        let extras = ["mkv", "avi", "flv", "webm", "wmv", "m4v", "ts", "m2ts"]
            .compactMap { UTType(filenameExtension: $0) }
        for type in extras where !types.contains(type) {
            types.append(type)
        }
        return types
    }

    private let formatBadges = ["MP4", "MOV", "M4V", "MKV", "AVI", "FLV", "WebM", "WMV", "TS"]

    private var importedCount: Int {
        videoManager.videos.filter { $0.fileURL != nil }.count
    }

    var body: some View {
        ZStack {
            DesignTokens.canvas.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header
                    optionCards
                    supportedFormats
                    storageRow
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
        }
        .sheet(isPresented: $showDocumentPicker) {
            DocumentPicker(types: supportedTypes) { urls in
                handleFileImport(urls: urls)
            }
        }
        .sheet(isPresented: $showFolderPicker) {
            FolderPicker { url in
                handleFolderImport(url: url)
            }
        }
        .overlay { importingOverlay }
        .alert("导入失败", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("确定", role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? "")
        }
    }

    // MARK: - Sections

    private var header: some View {
        HStack(alignment: .center) {
            Text("导入")
                .font(.system(size: 32, weight: .bold))
                .foregroundStyle(DesignTokens.textPrimary)

            Spacer()

            Button {
                dismiss()
            } label: {
                GlassControl(symbols: ["xmark"], circle: true, dim: 0, tint: UIColor.label) { _ in
                    dismiss()
                }
                .frame(width: 48, height: 48)
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 20)
    }

    private var optionCards: some View {
        VStack(spacing: 12) {
            ImportOptionCard(
                icon: "doc.badge.plus",
                title: "从文件导入",
                description: "可多选，只保存引用，不复制文件"
            ) {
                showDocumentPicker = true
            }

            ImportOptionCard(
                icon: "folder.badge.plus",
                title: "从文件夹导入",
                description: "递归导入文件夹内所有视频，只保存引用"
            ) {
                showFolderPicker = true
            }
        }
    }

    private var supportedFormats: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("支持的格式")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(DesignTokens.textPrimary)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 56), spacing: 8)], spacing: 8) {
                ForEach(formatBadges, id: \.self) { format in
                    Text(format)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DesignTokens.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(DesignTokens.divider, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            }

            Text("原生格式走 AVFoundation，其余格式由 VLC 解码。")
                .font(.system(size: 12))
                .foregroundStyle(DesignTokens.textTertiary)
        }
    }

    private var storageRow: some View {
        HStack {
            Label("已导入项目", systemImage: "folder")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(DesignTokens.textPrimary)

            Spacer()

            Text("\(importedCount) 个")
                .font(.system(size: 15))
                .foregroundStyle(DesignTokens.textSecondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 21)
        .frame(height: 60)
        .background(DesignTokens.surface, in: RoundedRectangle(cornerRadius: DesignTokens.settingsCardRadius, style: .continuous))
        .shadow(color: .black.opacity(0.05), radius: 14, y: 6)
    }

    @ViewBuilder
    private var importingOverlay: some View {
        if isImporting {
            ZStack {
                Color.black.opacity(0.2).ignoresSafeArea()

                VStack(spacing: 12) {
                    ProgressView()
                    Text(importStatus.isEmpty ? "正在导入…" : importStatus)
                        .font(.system(size: 14))
                        .foregroundStyle(DesignTokens.textPrimary)
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }

    // MARK: - Handlers

    private func handleFileImport(urls: [URL]) {
        guard !urls.isEmpty else { return }

        Task {
            isImporting = true
            var imported = 0
            var firstError: String?

            for (offset, url) in urls.enumerated() {
                importStatus = "正在导入 \(offset + 1)/\(urls.count)…"
                do {
                    try videoManager.addFileReference(from: url)
                    imported += 1
                } catch {
                    firstError = firstError ?? error.localizedDescription
                }
            }

            await videoManager.loadAllVideos()
            isImporting = false
            importStatus = ""

            if imported > 0 {
                dismiss()
            } else if let firstError {
                importError = firstError
            }
        }
    }

    private func handleFolderImport(url: URL) {
        Task {
            isImporting = true
            importStatus = "正在扫描文件夹…"
            let before = videoManager.videos.filter { $0.fileURL != nil }.count
            do {
                try videoManager.addFolderReference(from: url)
                await videoManager.loadAllVideos()
                let after = videoManager.videos.filter { $0.fileURL != nil }.count
                isImporting = false
                importStatus = ""

                if after > before {
                    dismiss()
                } else {
                    importError = "这个文件夹里没有找到可导入的视频"
                }
            } catch {
                isImporting = false
                importStatus = ""
                importError = error.localizedDescription
            }
        }
    }
}

// MARK: - Import Option Card

private struct ImportOptionCard: View {
    let icon: String
    let title: String
    let description: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(DesignTokens.textPrimary)
                    .frame(width: 44, height: 44)
                    .background(DesignTokens.divider, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(DesignTokens.textPrimary)
                    Text(description)
                        .font(.system(size: 13))
                        .foregroundStyle(DesignTokens.textSecondary)
                }

                Spacer(minLength: 8)

                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DesignTokens.textTertiary)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
            .background(DesignTokens.surface, in: RoundedRectangle(cornerRadius: DesignTokens.settingsCardRadius, style: .continuous))
            .shadow(color: .black.opacity(0.05), radius: 14, y: 6)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Document Picker（多选）

struct DocumentPicker: UIViewControllerRepresentable {
    let types: [UTType]
    let onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = true
        picker.shouldShowFileExtensions = true
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void

        init(onPick: @escaping ([URL]) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
    }
}

// MARK: - Folder Picker

struct FolderPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void

        init(onPick: @escaping (URL) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            onPick(url)
        }
    }
}

// MARK: - Imported files sheet（设计稿 382-2818 / 382-2893 / 382-2869）

@MainActor
struct ImportedFilesSheet: View {
    @EnvironmentObject var videoManager: VideoManager
    @Environment(\.dismiss) private var dismiss

    @State private var isSelecting = false
    @State private var selected: Set<String> = []
    @State private var playing: VideoItem?
    @State private var activeGroup: ImportGroup = .all
    @State private var pendingRemoveFolder: (id: String, name: String)?

    private var allItems: [VideoItem] {
        videoManager.videos
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// 当前分组下的视频
    private var items: [VideoItem] {
        switch activeGroup {
        case .all:
            return allItems
        case .photo:
            return allItems.filter { $0.photoAsset != nil }
        case .folder(let id, _):
            return allItems.filter { ($0.referenceKey ?? "").hasPrefix(id + "|") }
        case .uncategorized:
            return allItems.filter { item in
                guard item.photoAsset == nil else { return false }
                return !(item.referenceKey ?? "").contains("|")
            }
        }
    }

    /// 分组列表：全部 / 相册 / 各文件夹 / 未分类
    private var groups: [ImportGroup] {
        var result: [ImportGroup] = [.all, .photo]

        var seen = Set<String>()
        for item in allItems {
            guard let key = item.referenceKey, key.contains("|"), let name = item.folderName else { continue }
            let id = String(key.split(separator: "|")[0])
            if seen.insert(id).inserted { result.append(.folder(id: id, name: name)) }
        }

        result.append(.uncategorized)
        return result
    }

    private func count(for group: ImportGroup) -> Int {
        switch group {
        case .all:
            return allItems.count
        case .photo:
            return allItems.filter { $0.photoAsset != nil }.count
        case .folder(let id, _):
            return allItems.filter { ($0.referenceKey ?? "").hasPrefix(id + "|") }.count
        case .uncategorized:
            return allItems.filter { $0.photoAsset == nil && !($0.referenceKey ?? "").contains("|") }.count
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.top, 16)

            groupsRow
                .padding(.top, 16)

            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)],
                    spacing: 16
                ) {
                    ForEach(items) { item in
                        ImportedFileCard(
                            item: item,
                            isSelecting: isSelecting,
                            isSelected: selected.contains(item.storageKey)
                        ) {
                            if isSelecting {
                                toggle(item)
                            } else {
                                playing = item
                            }
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 140)
            }
            .scrollIndicators(.hidden)
            // 内容铺到屏幕最底部，底部安全区不再留白条
            .ignoresSafeArea(.container, edges: .bottom)
            // 网格顶部渐隐：内容滚到分组卡片下方时淡出，而不是被硬裁
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.0), location: 0.00),
                        .init(color: .black.opacity(0.25), location: 0.05),
                        .init(color: .black.opacity(0.65), location: 0.10),
                        .init(color: .black, location: 0.16),
                        .init(color: .black, location: 1.00)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(alignment: .bottom) {
                bottomButton
                    .padding(.bottom, 20)
            }

            if items.isEmpty {
                Spacer(minLength: 0)
                Text("还没有导入文件")
                    .font(.system(size: 15))
                    .foregroundStyle(DesignTokens.textSecondary)
                Spacer(minLength: 0)
            }
        }
        .background(DesignTokens.canvas.ignoresSafeArea())
        .ignoresSafeArea(.container, edges: .bottom)
        .presentationDragIndicator(.hidden)
        .fullScreenCover(item: $playing) { video in
            VideoPlayerView(video: video)
                .environmentObject(videoManager)
        }
        .confirmationDialog(
            pendingRemoveFolder.map { "移除文件夹「\($0.name)」？" } ?? "",
            isPresented: Binding(
                get: { pendingRemoveFolder != nil },
                set: { if !$0 { pendingRemoveFolder = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("移除（不影响原文件）", role: .destructive) {
                if let pending = pendingRemoveFolder {
                    ImportedReferences.removeFolder(id: pending.id)
                    pendingRemoveFolder = nil
                    if case .folder(let id, _) = activeGroup, id == pending.id { activeGroup = .all }
                    Task { await videoManager.loadAllVideos() }
                }
            }
            Button("取消", role: .cancel) { pendingRemoveFolder = nil }
        } message: {
            Text("只从 App 里移除这个文件夹的引用，原始文件不会被删除。")
        }
    }

    private var groupsRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(groups) { group in
                    groupCard(group)
                }
            }
            .padding(.horizontal, 24)
        }
        .scrollIndicators(.hidden)
        // 两端渐隐：内容滚出时淡出，而不是被硬裁
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .black, location: 0.06),
                    .init(color: .black, location: 0.94),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        )
    }

    private func groupCard(_ group: ImportGroup) -> some View {
        let selected = activeGroup == group
        return Text(group.title)
            .font(.system(size: 15, weight: .medium))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
        .background(selected ? Color.primary.opacity(0.08) : Color.secondary.opacity(0.06), in: Capsule())
        .contentShape(Capsule())
        .onTapGesture { activeGroup = group }
        .contextMenu {
            if case .folder(let id, let name) = group {
                Button(role: .destructive) {
                    pendingRemoveFolder = (id, name)
                } label: {
                    Label("移除文件夹", systemImage: "trash")
                }
            }
            if group == .photo {
                Button(role: PhotoLibraryVisibility.isEnabled ? .destructive : .none) {
                    PhotoLibraryVisibility.isEnabled.toggle()
                    Task { await videoManager.loadAllVideos() }
                } label: {
                    Label(PhotoLibraryVisibility.isEnabled ? "移除相册导入" : "恢复相册导入",
                          systemImage: PhotoLibraryVisibility.isEnabled ? "trash" : "arrow.uturn.backward")
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text("已导入")
                .font(.system(size: 32, weight: .bold))
                .foregroundStyle(DesignTokens.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 8)

            closeButton
        }
        .frame(width: 354, height: 50)
    }

    @ViewBuilder
    private var closeButton: some View {
        closeIcon
            .frame(width: 50, height: 50)
            .liquidGlassButton(in: Circle())
    }

    private var closeIcon: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 19, weight: .regular))
                .foregroundStyle(DesignTokens.textPrimary)
                .frame(width: 50, height: 50)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    private var bottomButton: some View {
        Button {
            if !isSelecting {
                isSelecting = true
            } else if !selected.isEmpty {
                removeSelected()
            }
        } label: {
            Text(buttonTitle)
                .font(.system(size: 16, weight: isRemoveReady ? .semibold : .medium))
                .foregroundStyle(isRemoveReady ? Color.red : DesignTokens.textPrimary)
                .frame(width: 164, height: 60)
                .liquidGlassButton(.regular, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isSelecting && selected.isEmpty)
        .opacity(isSelecting && selected.isEmpty ? 0.5 : 1)
    }

    private var isRemoveReady: Bool {
        isSelecting && !selected.isEmpty
    }

    @ViewBuilder
    private var buttonBackground: some View {
        if isRemoveReady {
            // 淡红色状态：白底 + 2% 红色渐变（设计稿 382:2890）
            LinearGradient(
                colors: [Color.red.opacity(0.02), Color.red.opacity(0.006)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .background(DesignTokens.surface)
        } else {
            DesignTokens.surface
        }
    }

    private var buttonTitle: String {
        guard isSelecting else { return "选择项目" }
        return selected.isEmpty ? "已选择 0 项" : "移除 \(selected.count) 项"
    }

    private func toggle(_ item: VideoItem) {
        if selected.contains(item.storageKey) {
            selected.remove(item.storageKey)
        } else {
            selected.insert(item.storageKey)
        }
    }

    private func removeSelected() {
        let targets = items.filter { selected.contains($0.storageKey) }
        selected.removeAll()
        // 保持在「已标记删除」模式，方便继续勾选移除

        Task {
            await videoManager.deleteVideos(targets)
        }
    }
}

// MARK: - 已标记图块（169×169 / 24 圆角）

/// 卡片按下时不改变透明度，避免勾选瞬间出现"闪一下"
private struct NoHighlightButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

private struct ImportedFileCard: View {
    let item: VideoItem
    let isSelecting: Bool
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { cardContent }
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if isSelecting {
                        selectionBadge
                            .padding(.top, 14)
                            .padding(.trailing, 14)
                            .zIndex(2)
                    }
                }
        }
        .buttonStyle(NoHighlightButtonStyle())
    }

    private var cardContent: some View {
        ZStack {
            thumbnail
        }
    }

    @ViewBuilder
    private var selectionBadge: some View {
        if isSelected {
            ZStack {
                Circle()
                    .fill(Color.white)
                    .frame(width: 26, height: 26)
                    .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(DesignTokens.brandGreen)
            }
        } else {
            Circle()
                .stroke(Color.white, lineWidth: 1.5)
                .frame(width: 24, height: 24)
                .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
        }
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let image = item.thumbnail {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            DesignTokens.placeholderGray
                .overlay {
                    Image(systemName: "film")
                        .font(.system(size: 24))
                        .foregroundStyle(Color.black.opacity(0.18))
                }
        }
    }
}

#Preview {
    FileImportView()
        .environmentObject(VideoManager())
}


/// 已导入项目的分组
enum ImportGroup: Hashable, Identifiable {
    case all
    case photo
    case folder(id: String, name: String)
    case uncategorized

    var id: String {
        switch self {
        case .all: return "all"
        case .photo: return "photo"
        case .folder(let id, _): return "folder:" + id
        case .uncategorized: return "uncat"
        }
    }

    var title: String {
        switch self {
        case .all: return "全部"
        case .photo: return "相册导入"
        case .folder(_, let name): return name
        case .uncategorized: return "未分类"
        }
    }
}
