import Foundation

/// Timestamped safety copies of any binary before its bytes are modified.
/// The engine's restore path inverts patches via `expected[0]`; these backups
/// are the belt-and-suspenders layer for foreign-byte / disk-error situations.
enum Backup {
    enum BackupError: Error, CustomStringConvertible {
        case copyFailed(String)

        var description: String {
            switch self {
            case .copyFailed(let detail):
                "backup failed: \(detail). Refusing to patch without a safety copy."
            }
        }
    }

    /// 同目录下最多保留的 wxkeep-bak 数量（保留最新 N 个；二进制备份
    /// 340MB/个，无上限会吃满磁盘）。
    static let keepCount = 3

    /// binary 是否为某 .app bundle 的主可执行（Contents/MacOS/<CFBundleExecutable>）。
    /// 主可执行的备份**不能留在 bundle 内**（2026-09-23 实测双杀，d28_live
    /// 实弹轮当场炸出）：
    /// - 在场：root 浅签会把 MacOS/ 下的文件封进 CodeResources，且
    ///   `codesign --verify --deep --strict` 把可执行副本当子代码对象校验——
    ///   ad-hoc + restricted entitlements 态的副本脱离主位即验败
    ///   （invalid Info.plist）→ Resigner 硬验证失败 → runtime install/remove 必炸；
    /// - 被删（prune 轮换后）：root 封印缺文件 → sealed resource missing。
    /// dylib 备份（Resources/ 下的副本）实证无害（多轮 restore 后 verify OK），
    /// 维持原位——就近恢复的工作流不变。
    static func isBundleMainExecutable(_ binary: URL) -> Bool {
        let dir = binary.deletingLastPathComponent()   // …/<X>.app/Contents/MacOS
        guard dir.lastPathComponent == "MacOS",
              dir.deletingLastPathComponent().lastPathComponent == "Contents" else { return false }
        let plistURL = dir.deletingLastPathComponent().appendingPathComponent("Info.plist")
        guard let dict = NSDictionary(contentsOf: plistURL) as? [String: Any],
              let exe = dict["CFBundleExecutable"] as? String, !exe.isEmpty else { return false }
        return exe == binary.lastPathComponent
    }

    /// 备份落点目录：主可执行 → 用户数据目录 backups/<bundle 名>/（bundle
    /// 外，目录随备份创建）；其余（dylib 等）→ 二进制同目录（既有行为）。
    /// `userData` 仅测试注入（避免与 _userDataURLOverride 的跨套件并发竞态）。
    static func backupDirectory(for binary: URL, userData: URL? = nil) -> URL {
        guard isBundleMainExecutable(binary) else { return binary.deletingLastPathComponent() }
        let comps = binary.pathComponents
        let appName = comps.count >= 4 ? comps[comps.count - 4] : "unknown.app"
        return (userData ?? Config.userDataURL)
            .appendingPathComponent("backups/\(appName)", isDirectory: true)
    }

    /// Copies `binary` to its backup location as `<name>.wxkeep-bak-<yyyyMMdd-HHmmss>`.
    /// Returns the backup URL.
    @discardableResult
    static func make(binary: URL, userData: URL? = nil) throws -> URL {
        // 150 轮 P2：bundle 内符号链接门——copyItem 跟随链接会把链接目标
        // 整份复制进用户可读 backups/（信息外泄原语；Signatures.swift 同
        // 警示的 FS 级漏网）。裸文件（测试夹具）无 .app 祖先，门自跳过。
        try WeChatApp.guardBinaryInsideBundle(binary)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSSSSS"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let stamp = formatter.string(from: Date())
        let directory = backupDirectory(for: binary, userData: userData)
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // 143 轮 A-4：sudo 首命令造目录 = root 属主——userData 路由的
            // backups/ 不 chown 则此后所有非 sudo 用户态写入 EACCES
            //（RuntimeConfig 142 P1 同病同修；Resources 同目录路由无此面）。
            // 145 轮 P2 补全：createDirectory(intermediates) 一次建
            // backups/<app> 整链，chown 只还叶子则父层 backups/ 仍 root
            // 属主——非 sudo 用户态在 backups/ 下建目录照样 EACCES，要等
            // 下一次 sudo 命令的 ensureUserDataDir 才自愈。父层一并归还。
            if directory.path.hasPrefix((userData ?? Config.userDataURL).path) {
                RealUser.chownToRealUser(directory.deletingLastPathComponent())
                RealUser.chownToRealUser(directory)
            }
        }
        var destination = URL(fileURLWithPath:
            directory.appendingPathComponent(binary.lastPathComponent).path + ".wxkeep-bak-" + stamp)
        // 同秒/并发兜底：重名则追加序号
        var n = 0
        while FileManager.default.fileExists(atPath: destination.path) {
            n += 1
            destination = URL(fileURLWithPath:
                directory.appendingPathComponent(binary.lastPathComponent).path + ".wxkeep-bak-" + stamp + "-\(n)")
        }
        // 150 轮 P3：kill -9 落在 copyItem 中途留下无任何校验面的截断备份，
        // 且它以最新时间戳占据 keep=3 轮换头部（字典序=时间序；day-0 排障
        // 期反复失败重试会持续产出新备份，截断层长期占据轮换前排）——用户
        // 按指引手工取用时拿到半截 Mach-O。改两段：先拷到 `.wxkeep-cp-`
        // 私名 → 尺寸门过了再 rename 上正名；截断层只可能留在私名下（prune
        // 不认、下次 make 开头清扫），轮换里只进完整拷贝。
        sweepStaleCopyTemps(in: directory)
        let tmpDest = URL(fileURLWithPath:
            directory.appendingPathComponent(".wxkeep-cp-" + UUID().uuidString).path)
        do {
            try FileManager.default.copyItem(at: binary, to: tmpDest)
        } catch {
            // 143 轮 A-3：copyfile 中途失败（ENOSPC/IO）可能已落半截文件——
            // 未封存残件会卡死后续每笔事务的 Resigner --verify --deep
            // --strict 硬门。
            try? FileManager.default.removeItem(at: tmpDest)
            throw BackupError.copyFailed(error.localizedDescription)
        }
        // A truncated backup is worse than none — verify size.
        //（126 轮：判定抽 verifySizes 纯函数直测——ENOSPC 形截断不可在测试
        // 进程内注入，I/O 后校验若无直接单测面则 M10 永不可杀，与 M08 的
        // 注入缝判例同族；make 的调用语义不变。）
        do {
            try verifySizes(source: binary, backup: tmpDest)
        } catch {
            try? FileManager.default.removeItem(at: tmpDest)
            throw error
        }
        guard rename(tmpDest.path, destination.path) == 0 else {
            try? FileManager.default.removeItem(at: tmpDest)
            throw BackupError.copyFailed(
                "rename \(tmpDest.lastPathComponent) → \(destination.lastPathComponent) 失败: "
                + String(cString: strerror(errno)))
        }
        prune(keepingNewest: keepCount,
              matching: directory.appendingPathComponent(binary.lastPathComponent).path + ".wxkeep-bak-")
        return destination
    }

    /// 清扫陈留的 `.wxkeep-cp-*` 拷贝私名（kill -9/断电残件）。只动
    /// mtime 超 10 分钟的——并发 make 的在途拷贝（分钟级 340MB 慢盘）
    /// 不受影响。
    private static func sweepStaleCopyTemps(in directory: URL) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        let cutoff = Date().addingTimeInterval(-600)
        for name in entries where name.hasPrefix(".wxkeep-cp-") {
            let url = directory.appendingPathComponent(name)
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let mtime = attrs[.modificationDate] as? Date, mtime < cutoff
            else { continue }
            try? fm.removeItem(at: url)
        }
    }

    /// 备份完整性判定（126 轮 M10 抽出）：截断/丢失的备份比没有更糟——
    /// 大小必须与源严格相等且可读（源读不出=-1/备份读不出=-2 → 双拒）。
    /// internal：BackupTests 直接回归。
    static func verifySizes(source: URL, backup: URL) throws {
        let sourceSize = (try? FileManager.default.attributesOfItem(atPath: source.path)[.size] as? Int64) ?? -1
        let backupSize = (try? FileManager.default.attributesOfItem(atPath: backup.path)[.size] as? Int64) ?? -2
        guard sourceSize == backupSize, sourceSize >= 0 else {
            throw BackupError.copyFailed("size mismatch after copy (\(sourceSize) vs \(backupSize))")
        }
    }

    /// 删除匹配前缀的旧备份，保留最新 `keep` 个（按文件名排序 = 时间序，
    /// 时间戳格式保证字典序即时间序）。
    static func prune(keepingNewest keep: Int, matching prefix: String) {
        let dir = (prefix as NSString).deletingLastPathComponent
        let base = (prefix as NSString).lastPathComponent
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }
        let backups = entries.filter { $0.hasPrefix(base) }
            .sorted(by: >)   // 新的在前
        for stale in backups.dropFirst(keep) {
            try? FileManager.default.removeItem(atPath: dir + "/" + stale)
        }
    }
}

// 143 轮 D③：自定义 Error 补 LocalizedError——中途 catch 用
// `error.localizedDescription` 打印时 Foundation 对非 NSError/LocalizedError
// 返回泛化串（"The operation couldn't be completed."），noSlice/
// copyFailed/expectedMismatch 的全部线索被丢弃。顶层 ArgumentParser 出口
// 走 String(describing:) 本就不丢；本扩展把中途 catch 面拉平到同等质量。
extension Backup.BackupError: LocalizedError {
    var errorDescription: String? { description }   // internal 类型成员不加 public（CI 旧工具链从严）
}
