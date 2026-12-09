// SPDX-License-Identifier: MIT

import Foundation
import OSLog

/// VitalBar 日志双通道：
///
/// 1. **OSLog（主通道，始终可用）**——失败/降级/状态切换等"关键事件"，用 `Log.xxx` 记录。
///    走系统统一日志，Console.app / `log show` 可查，由 macOS 自动压缩与轮转，不影响性能。
///    这是长期诊断的唯一通道；**不记 1 Hz 采样 tick、不记成功路径**（否则刷屏）。
///    注意：OSLog 的写入完全不依赖本机 `log` 命令行工具——即使 CLI 在受限环境不可用，
///    事件仍会进入统一日志，只是查询时需要用 Console.app 或 `log show`（均需非沙箱环境）。
///
/// 2. **落盘文件（可选，临时调试通道）**——只有设了 `vitalbar.debugLog` 才写，用于开发者
///    当下排障的逐 tick 细节。默认关闭。保留 7 天 / 50 MB（先到即滚），避免长跑把盘写满。
enum Dbg {
    /// 落盘日志目录：从旧版 `/tmp` 移到 `~/Library/Logs/VitalBar/`。
    /// `/tmp` 重启即清，不具诊断价值；`~/Library/Logs` 才是 macOS 约定且能被用户找到。
    static var dir: URL {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Logs/VitalBar", isDirectory: true)
    }

    /// 保留 7 天：覆盖一个「发现 → 复现 → 排查」周期，跨周末也够回看。
    /// 30 天会导致 Dbg 开启时（1 Hz 高频写入）体积失控、检索变慢，故不采用；
    /// 真正需要长期追溯的关键事件走 OSLog，由系统管理保留。
    static let retentionDays = 7
    /// 总大小上限 50 MB（先到即滚），防止异常刷日志在 7 天内把盘写爆。
    static let maxTotalBytes: UInt64 = 50 * 1024 * 1024

    static var enabled: Bool { UserDefaults.standard.bool(forKey: "vitalbar.debugLog") }

    static let sampleLog = Logger(subsystem: "com.mockitesting.VitalBar", category: "sampler")
    static let smcLog = Logger(subsystem: "com.mockitesting.VitalBar", category: "smc")

    /// 落盘：按天分文件，追加写；同时做 7 天 / 50 MB 轮转。
    /// 只在 `vitalbar.debugLog` 打开时真正写盘；关闭时是 O(1) 空转。
    static func log(_ s: String) {
        guard enabled else { return }
        rotateIfNeeded()
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let line = "\(df.string(from: Date())) \(s)\n"
        guard let data = line.data(using: .utf8) else { return }
        let url = currentFileURL()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let h = FileHandle(forWritingAtPath: url.path) {
            h.seekToEndOfFile()
            h.write(data)
            h.closeFile()
        } else {
            try? data.write(to: url)
        }
    }

    private static func currentFileURL() -> URL {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return dir.appendingPathComponent("vitalbar-\(df.string(from: Date())).log")
    }

    /// 双重上限轮转，先到即滚：删除超过 7 天的旧文件 + 总量超过 50 MB 时从最旧删起。
    private static func rotateIfNeeded() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { return }
        let now = Date()
        var total: UInt64 = 0
        var dated: [(url: URL, date: Date?, size: UInt64)] = []
        for f in files {
            let size = (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { UInt64($0) } ?? 0
            let date = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            total += size
            dated.append((f, date, size))
        }
        // 1) 时间上限：删除超过 retentionDays 的
        for item in dated {
            if let d = item.date, now.timeIntervalSince(d) > Double(retentionDays) * 86400 {
                try? fm.removeItem(at: item.url)
                total -= item.size
            }
        }
        // 2) 大小上限：总量超限时从最旧删起
        if total > maxTotalBytes {
            let remaining = dated
                .filter { ($0.date.map { now.timeIntervalSince($0) <= Double(retentionDays) * 86400 } ?? true) }
                .sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
            for item in remaining {
                guard total > maxTotalBytes else { break }
                try? fm.removeItem(at: item.url)
                total -= item.size
            }
        }
    }
}
