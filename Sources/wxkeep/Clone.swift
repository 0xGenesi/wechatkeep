import Foundation

/// Clone-based multi-instance: copy WeChat.app with an independent bundle ID
/// so macOS treats each copy as a separate app with its own data container.
///
/// Design (borrowed from fzlzjerry/wechat-antirecall, adapted):
/// - NO binary patching — works on ANY WeChat build, survives updates
/// - Each clone gets a unique bundle ID (com.tencent.xinWeChat.wxkeep.N)
///   → separate sandbox container → independent login/data
/// - URL schemes are stripped from clones so they don't fight the original
///   over wechat:// links
/// - Clones are marked via a plist key for self-identification (list/remove)
/// - A patched clone stays patched; an unpatched clone stays stock — clones
///   inherit whatever state the source .app had at copy time
enum Clone {
    enum CloneError: Error, CustomStringConvertible {
        case sourceNotFound(String)
        case destinationExists(String)
        case copyFailed(String)
        case plistWriteFailed(String)
        case resignFailed(String)
        case launchFailed(String)
        case notAClone(String)
        case cloneRunning(String)   // 141 轮 P2：运行中克隆拒删（create --replace / remove 共用）

        var description: String {
            switch self {
            case .sourceNotFound(let p): return "源未找到: \(p)"
            case .destinationExists(let p): return "目标已存在: \(p)（用 --replace 覆盖）"
            case .cloneRunning(let n): return "\(n) 正在运行——退出该克隆（⌘Q）后重试；沙盒数据容器不受本命令影响（第二账号消息数据保留）"
            case .copyFailed(let d): return "复制失败: \(d)"
            case .plistWriteFailed(let d): return "Info.plist 写入失败: \(d)"
            case .resignFailed(let d): return "重签名失败: \(d)"
            case .launchFailed(let d): return "启动失败: \(d)"
            case .notAClone(let p):
                return "\(p) 不是 wxkeep 克隆（缺少标记）——拒绝删除以防误伤。\n"
                    + "若它是中断残留的半拷贝（.wxkeep-partial 换位前或无 marker 的旧残留），"
                    + "确认后可手工删除该目录；若想覆盖重建，`wxkeep clone create --replace` 只覆盖带标记的克隆，"
                    + "无标记目录需先手工处理"
            }
        }
    }

    static let markerKey = "io.github.wxkeep.clone"
    static let originalBundleID = "com.tencent.xinWeChat"

    /// 克隆判定（marker 键在场即克隆，list 同源判据）。146 轮 C-06：patch
    /// 的附带偏好块凭它跳过——偏好域是主微信的 com.tencent.xinWeChat，
    /// 对克隆体附带写 = 把防护强加给主安装。
    static func isClone(app: URL) -> Bool {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let dict = NSDictionary(contentsOf: plist) as? [String: Any] else { return false }
        return dict[markerKey] != nil
            || (dict["CFBundleIdentifier"] as? String)?.hasPrefix(originalBundleID + ".wxkeep.") == true
    }

    /// The macOS Applications dir is the conventional home; we accept any dir.
    static func defaultDirectory() -> URL {
        URL(fileURLWithPath: "/Applications")
    }

    /// Lists wxkeep clones in a directory (marker key present in Info.plist).
    static func list(in directory: URL? = nil) -> [(url: URL, index: Int, bundleID: String)] {
        let dir = directory ?? defaultDirectory()
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        return contents.compactMap { url in
            guard url.pathExtension == "app" else { return nil }
            let plist = url.appendingPathComponent("Contents/Info.plist")
            guard let dict = NSDictionary(contentsOf: plist) as? [String: Any],
                  let marker = dict[markerKey] as? Int else { return nil }
            let bid = dict["CFBundleIdentifier"] as? String ?? "?"
            return (url, marker, bid)
        }.sorted { $0.index < $1.index }
    }

    /// Creates clone #N (next free index if nil).
    /// Returns the clone's URL. The caller should NOT have WeChat running.
    @discardableResult
    static func create(
        source: URL, index: Int? = nil, directory: URL? = nil, replace: Bool = false
    ) throws -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.appendingPathComponent("Contents/Info.plist").path) else {
            throw CloneError.sourceNotFound(source.path)
        }
        let dir = directory ?? source.deletingLastPathComponent()
        let idx = index ?? nextFreeIndex(in: dir)
        let name = "WeChat wxkeep \(idx).app"
        let dest = dir.appendingPathComponent(name)
        if fm.fileExists(atPath: dest.path) {
            guard replace else { throw CloneError.destinationExists(dest.path) }
            // 与 remove 同规：只覆盖 wxkeep 克隆，拒绝删无标记的用户 app
            let destPlist = dest.appendingPathComponent("Contents/Info.plist")
            guard let d = NSDictionary(contentsOf: destPlist) as? [String: Any],
                  d[markerKey] is Int else {
                throw CloneError.notAClone(dest.lastPathComponent)
            }
            // 141 轮 P2：目标克隆正在运行时拒绝删除（源 app 的运行检查只护
            // 住本体——live 进程的 bundle 被从脚下抽走 = 半删崩溃态）
            if WeChatApp.isRunning(app: dest) {
                throw CloneError.cloneRunning(dest.lastPathComponent)
            }
            try fm.removeItem(at: dest)
        }

        // 1. Pre-write: destination directory must be writable (admin /Applications or custom dir)
        guard fm.isWritableFile(atPath: dir.path) else {
            // 152 轮 lane2 P2-2：处方次序反转——sudo 优先此前会把用户引入
            // root 属主克隆（后续 clone remove/launch 全要 sudo 且裸错无
            // 处方）；拷到可写目录 --app 指定是零副作用路线。
            throw CloneError.copyFailed("\(dir.path) 不可写——优先：把 WeChat.app 拷到可写目录"
                + "（如 ~/Applications）后 `wxkeep clone create --app <副本路径>`；"
                + "确实需要装回 /Applications 再用 sudo（克隆将属 root，"
                + "后续 remove/launch 也须 sudo）")
        }

        // 2. Copy 到暂存名再 rename（110 轮修）：copyItem 非原子——340MB 级拷贝
        // 被 SIGKILL/断电打断会留下「无 marker 的半拷贝 .app」，对 clone list/
        // remove 双重不可见（list 靠 Info.plist marker 识别）。暂存名不带 .app
        // 后缀，中断残留可被用户一眼识别并安全手删；rename 原子收口。
        let staging = dir.appendingPathComponent(name + ".wxkeep-partial")
        if fm.fileExists(atPath: staging.path) { try fm.removeItem(at: staging) }
        do { try fm.copyItem(at: source, to: staging) }
        catch { throw CloneError.copyFailed(error.localizedDescription) }
        func cleanup() {
            try? fm.removeItem(at: staging)
            // 142 P3：dest 只在本进程写过标记时才删——并发同 index create
            // 的他人克隆不被本进程的失败路径误删
            if let d = NSDictionary(contentsOf: dest.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
               (d[markerKey] as? Int) == idx {
                try? fm.removeItem(at: dest)
            }
        }

        // 2b. Rewrite Info.plist（在暂存位上）: unique bundle ID + marker + strip URL schemes
        let plist = staging.appendingPathComponent("Contents/Info.plist")
        guard let dict = NSMutableDictionary(contentsOf: plist) else {
            cleanup()
            throw CloneError.plistWriteFailed("unreadable")
        }
        let newBundleID = "\(originalBundleID).wxkeep.\(idx)"
        dict["CFBundleIdentifier"] = newBundleID
        dict["CFBundleDisplayName"] = "WeChat \(idx)"
        dict["CFBundleName"] = "WeChat \(idx)"
        dict[markerKey] = idx
        //剥离 URL scheme，防与原微信抢占 wechat:// 链接
        dict.removeObject(forKey: "CFBundleURLTypes")
        guard dict.write(to: plist, atomically: true) else {
            cleanup()
            throw CloneError.plistWriteFailed("write failed")
        }

        // 2c. 原子换位到最终名（同卷 rename）
        do { try fm.moveItem(at: staging, to: dest) }
        catch {
            cleanup()
            throw CloneError.copyFailed("换位失败：\(error.localizedDescription)")
        }

        // 3. Re-sign the clone (bundle ID changed → must re-sign to launch).
        // A REAL Mach-O main executable is mandatory; synthetic test stubs
        // (non-Mach-O bytes) skip signing. Missing/unreadable executable is fatal.
        let main = dest.appendingPathComponent("Contents/MacOS/WeChat")
        guard let handle = try? FileHandle(forReadingFrom: main),
              let head = try? handle.read(upToCount: 4), head.count == 4 else {
            cleanup()
            throw CloneError.resignFailed("主程序不存在或不可读（Contents/MacOS/WeChat）")
        }
        try? handle.close()
        let magics: Set<Data> = [
            Data([0xCF, 0xFA, 0xED, 0xFE]),  // MH_MAGIC_64 LE
            Data([0xFE, 0xED, 0xFA, 0xCF]),  // MH_MAGIC_64 BE
            Data([0xCA, 0xFE, 0xBA, 0xBE]),  // FAT BE
            Data([0xBE, 0xBA, 0xFE, 0xCA]),  // FAT LE
            Data([0xCE, 0xFA, 0xED, 0xFE]),  // MH_CIGAM_64
        ]
        if magics.contains(head) {
            let sign = Shell.run("/usr/bin/codesign",
                ["-f", "-s", "-", "--preserve-metadata=entitlements,requirements,flags",
                 dest.path])
            guard sign.status == 0 else {
                cleanup()
                throw CloneError.resignFailed((sign.stderr + sign.stdout).prefix(200).description)
            }
        }
        // 152 轮 lane2 P2-2：sudo 创建的克隆归还真实用户（Backup/RuntimeConfig/
        // UpdateData 的既有纪律；此前 clone 链路一处 chown 都没有——root 属主
        // 克隆让普通用户的 remove/launch 全部 EACCES 裸错）。非 root 直跑无操作。
        RealUser.chownToRealUser(dest)
        return dest
    }

    /// Removes a clone (refuses to touch anything without the marker).
    /// 141 轮 P2：运行中的克隆拒绝删（live 进程 bundle 抽走 = 半删崩溃态）。
    /// 数据面披露：App 沙盒数据容器（~/Library/Containers/<bid>）不在本命令
    /// 的删除面——第二账号的消息数据保留。
    static func remove(_ cloneURL: URL) throws {
        let plist = cloneURL.appendingPathComponent("Contents/Info.plist")
        guard let dict = NSDictionary(contentsOf: plist) as? [String: Any],
              dict[markerKey] is Int else {
            throw CloneError.notAClone(cloneURL.lastPathComponent)
        }
        if WeChatApp.isRunning(app: cloneURL) {
            throw CloneError.cloneRunning(cloneURL.lastPathComponent)
        }
        try FileManager.default.removeItem(at: cloneURL)
    }

    static func nextFreeIndex(in directory: URL) -> Int {
        let used = Set(list(in: directory).map(\.index))
        var i = 1
        while used.contains(i) { i += 1 }
        return i
    }

    /// Launches a clone via `open`.
    static func launch(_ cloneURL: URL) throws {
        let r = Shell.run("/usr/bin/open", [cloneURL.path])
        guard r.status == 0 else {
            throw CloneError.launchFailed(r.stderr)
        }
    }
}
