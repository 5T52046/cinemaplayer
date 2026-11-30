//
//  PlaybackProgressStore.swift
//  CinemaPlayer
//
//  播放进度持久化
//

import Foundation

/// 记住每个视频看到哪儿了。
///
/// 用 UserDefaults 存一张简表而不是每个视频一个 key，避免列表无限膨胀；
/// 同时限制条数，超了就丢最早的。
final class PlaybackProgressStore {
    static let shared = PlaybackProgressStore()

    private struct Entry: Codable {
        var seconds: Double
        var duration: Double
        var updatedAt: Date
    }

    private let defaults: UserDefaults
    private let storageKey = "com.cinema.player.playbackProgress"
    private let maxEntries = 200

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func loadAll() -> [String: Entry] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func saveAll(_ entries: [String: Entry]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: storageKey)
    }

    /// 读取上次看到的位置（秒），没有记录返回 0
    func position(forKey key: String) -> Double {
        loadAll()[key]?.seconds ?? 0
    }

    /// 已经看完的进度是否值得恢复：开头 5 秒内、或结尾 10 秒以内的不恢复
    func resumablePosition(forKey key: String) -> Double {
        guard let entry = loadAll()[key], entry.duration > 0 else { return 0 }
        if entry.seconds < 5 { return 0 }
        if entry.duration - entry.seconds < 10 { return 0 }
        return entry.seconds
    }

    /// 保存进度
    func save(seconds: Double, duration: Double, forKey key: String) {
        guard duration > 0, seconds.isFinite else { return }

        var entries = loadAll()
        entries[key] = Entry(seconds: seconds, duration: duration, updatedAt: Date())

        if entries.count > maxEntries {
            let trimmed = entries
                .sorted { $0.value.updatedAt > $1.value.updatedAt }
                .prefix(maxEntries)
            entries = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }

        saveAll(entries)
    }

    func clear(forKey key: String) {
        var entries = loadAll()
        entries.removeValue(forKey: key)
        saveAll(entries)
    }

    func clearAll() {
        defaults.removeObject(forKey: storageKey)
    }
}