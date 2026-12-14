import Foundation

/// 对既有文件（特别是可执行文件）的整体覆写：原子替换 + 权限保留。
///
/// 两个翻车模式，各对应一个参数：
/// - **撕裂写**：非原子 `Data.write(to:)` 是原位 truncate+write——中途
///   崩溃/断电留下半文件。对 wechat 主可执行这就是「微信无法启动」，备份
///   虽在但需要用户手工恢复。`.atomic` 走 temp+rename，rename 原子。
/// - **权限丢失**：`.atomic` 的替换文件是默认权限（0644）——原文件的
///   可执行位不随 rename 存活。覆写前快照 posixPermissions、覆写后回写，
///   否则「修好了撕裂写、引入了无执行位」——同一个症状（启动不了）换了个来源。
///
/// 局部偏移写（Patcher 的 FileHandle 定点补丁）不适用此路：定点写不搬
/// 全文件，撕裂面天然只有补丁字节自身，由备份 + verify-after-write 承担。
enum SafeWrite {
    /// Atomic overwrite of `url`, restoring the original file's posix
    /// permissions afterward. Missing file → created with default perms.
    /// 权限回写失败如实抛出（110 轮修）：`try?` 吞掉 = 「修好了撕裂写、
    /// 引入了无执行位」——正是本类型头注释自称要防的症状；调用方
    /// （journal/备份链）都承接 throws。
    ///
    /// `sync`（135 轮体检 P3-6）：写后 fsync 一次（文件数据级）。WAL 的
    /// 「意图先于写入持久」前提要求 journal 落盘真正持久——无 fsync 时
    /// journal 收口（删除）与补丁字节的落盘顺序在断电下不受控。journal
    /// 是小文件，代价趋零；340MB 级二进制不走此参（V6 §6 已登记边界）。
    /// fsync 失败如实抛（调用方都承接 throws）。
    static func overwrite(_ data: Data, to url: URL, sync: Bool = false,
                          permissions: Int? = nil) throws {
        let fm = FileManager.default
        let perms = permissions ?? ((try? fm.attributesOfItem(atPath: url.path)[.posixPermissions]) as? NSNumber)?
            .intValue
        // 150 轮 P2（142 P2 的默认分支收口——可执行面）：只要拿到权限
        //（显式或快照）一律走「权限先于 rename」。旧默认分支 rename→chmod
        // 两步之间的 kill/抛错把主可执行留 0644（无执行位=无法启动），且
        // 此后所有恢复路径（journal 处方 remove 的快照回写）保样复制坏
        // 权限、全链无一处修复；抛错形态还被 install 的 R-3 臂按「原子
        // 替换失败=零目标字节」收口 journal，而 main 实已被替换（证据
        // 自毁）。权限在 tmp 上就位后再 rename：rename 成功即终态，崩溃
        // 窗与抛错窗同时关死（R-3 臂的前提自此为真）。
        if let perms {
            let tmp = url.deletingLastPathComponent()
                .appendingPathComponent(".wxkeep-ov-\(UUID().uuidString)")
            try data.write(to: tmp, options: .atomic)
            do {
                try fm.setAttributes([.posixPermissions: perms], ofItemAtPath: tmp.path)
                if sync { try fsyncDeep(tmp) }
            } catch {
                try? fm.removeItem(at: tmp)
                throw error
            }
            guard rename(tmp.path, url.path) == 0 else {
                try? fm.removeItem(at: tmp)
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                              userInfo: [NSLocalizedDescriptionKey:
                                "rename → \(url.path) 失败: \(String(cString: strerror(errno)))"])
            }
            return
        }
        // 原文件缺失（权限无从快照）：保持 .atomic 直写（新建默认权限 =
        // 既有合同「Missing file → created with default perms」）。
        try data.write(to: url, options: .atomic)
        if sync { try fsyncDeep(url) }
    }

    /// 142 P3：F_FULLFSYNC（macOS fsync 不刷盘缓存）+ 父目录 entry 刷盘
    /// ——journal「意图先于写入持久」前提的 Durability 收口。F_FULLFSYNC
    /// 不可用（异常内核）回落 fsync；父目录刷盘 best-effort。
    private static func fsyncDeep(_ url: URL) throws {
        let fh = try FileHandle(forWritingTo: url)
        defer { try? fh.close() }
        if fcntl(fh.fileDescriptor, F_FULLFSYNC) != 0 {
            try fh.synchronize()
        }
        let dirfd = open(url.deletingLastPathComponent().path, O_RDONLY)
        if dirfd >= 0 {
            _ = fcntl(dirfd, F_FULLFSYNC)
            close(dirfd)
        }
    }

    /// 「存在即拒绝」语义的新建写出（148 轮 P3）：O_CREAT|O_EXCL。overwrite
    /// 的 rename 尾段会**静默替换** check-then-write 窗内出现的同名件——
    /// recover 的唯一复原记录（不可再生）正是这一保护要护的对象，并发
    /// recover/脚本/编辑器在窗内建同名文件即被无声销毁。EEXIST 如实上抛
    ///（调用方翻成用户语言）。
    static func createExclusive(_ data: Data, to url: URL, permissions: Int) throws {
        let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY, mode_t(permissions))
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                          userInfo: [NSLocalizedDescriptionKey:
                            "create → \(url.path) 失败: \(String(cString: strerror(errno)))"])
        }
        do {
            defer { close(fd) }
            let fh = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            try fh.write(contentsOf: data)
        } catch {
            // 149 轮（lane2 P3）：写中途失败（ENOSPC/IO）留撕件——重跑同
            // 路径被 EEXIST 门拒绝并告知「输出已存在」，用户以为存在的是
            // 完整报告，实为不可读撕件（唯一复原结果可能就此被误弃）。
            // 对照 Backup.make:91 同款失败即清。删除失败保守保留（撕件
            // 在场总比误删可能完整的文件差——此处文件必是本轮新建的半截）。
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
