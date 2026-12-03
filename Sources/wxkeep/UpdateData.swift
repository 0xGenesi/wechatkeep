import Foundation

/// `wxkeep update-data` — OTA 拉取最新补丁数据（学 fzlzjerry，校验升级为 Ed25519 清单）。
///
/// 数据链：仓库 master 的 config/signatures + CI 签署的 manifest → 本命令
/// 下载到临时目录 → Manifest.verify 必须 .verified（签名+哈希双重）→ 原子安装到
/// 用户级数据目录（Config 搜索路径优先于随包数据）。新构建适配 day-0 生效，
/// 用户无需 brew upgrade 工具本体。
enum UpdateData {
    static let remoteBase = "https://raw.githubusercontent.com/0xGenesi/wechatkeep/master/"
    static let payload = ["config.json", "signatures.json", "manifest.json", "manifest.sig"]

    /// URLSession 回调并发到达的结果聚合：锁封装在对象内（读写都持锁），
    /// 主线程超时后取快照不再与在飞回调竞争共享集合（Set rehash 中被读
    /// = 未定义行为）；同时消除「captured var 并发突变」的编译告警。
    final class FetchState {
        private let lock = NSLock()
        private var failures: [String] = []
        private var completed: Set<String> = []
        func addFailure(_ rel: String) {
            lock.lock(); failures.append(rel); lock.unlock()
        }
        func addCompleted(_ rel: String) {
            lock.lock(); completed.insert(rel); lock.unlock()
        }
        var snapshot: (failures: [String], completed: Set<String>) {
            lock.lock(); defer { lock.unlock() }
            return (failures, completed)
        }
    }

    enum UpdateError: Error, CustomStringConvertible {
        case network(String)
        case notVerified(String)
        case install(String)

        var description: String {
            switch self {
            case .network(let d): return "下载失败：\(d)（检查网络后重试）"
            case .notVerified(let d): return "远端数据未通过签名校验，拒绝安装：\(d)"
            case .install(let d): return "安装失败：\(d)"
            }
        }
    }

    /// 同步拉取+校验+安装。返回 (新目录, 安装前后 catalog 构建数对比)。
    @discardableResult
    static func run(print: (String) -> Void = { Swift.print($0) }) throws -> URL {
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        // 1. 下载四件套
        // 结果聚合封装进锁对象（闭包只捕获 let——「captured var 并发突变」
        // 告警的根因是裸 var + 锁分居两处；读写都持锁，超时路径的并发读
        // 也不再竞争）。
        let state = FetchState()
        let group = DispatchGroup()
        var tasks: [URLSessionDataTask] = []
        for rel in payload {
            group.enter()
            let task = URLSession.shared.dataTask(with: URL(string: remoteBase + rel)!) { data, resp, _ in
                defer { group.leave() }
                guard let http = resp as? HTTPURLResponse, http.statusCode == 200, let data, !data.isEmpty else {
                    state.addFailure(rel)
                    return
                }
                do {
                    try data.write(to: workDir.appendingPathComponent(rel))
                } catch {
                    // 暂存写失败（磁盘满等）如实入 failures——此前 try? 吞掉
                    // 后继续 completed.insert，残缺/空文件会被下面的签名门
                    // 误报成「签名校验失败」，把用户引向错误的排障方向。
                    state.addFailure("\(rel)（暂存写入失败：\(error.localizedDescription)）")
                    return
                }
                state.addCompleted(rel)
            }
            tasks.append(task)
            task.resume()
        }
        // 30s 上限：超时先取消在飞任务（回调侧状态变更全部持锁，读侧不再
        // 与迟到的回调竞争共享集合），再把未完成文件如实报「下载超时」，
        // 不会误报成签名校验失败（残缺文件）。
        if group.wait(timeout: .now() + 30) == .timedOut {
            tasks.forEach { $0.cancel() }
        }
        let snap = state.snapshot
        if !snap.failures.isEmpty {
            throw UpdateError.network(snap.failures.joined(separator: ", "))
        }
        let missing = payload.filter { !snap.completed.contains($0) }
        if !missing.isEmpty {
            throw UpdateError.network("下载超时（30s）：" + missing.joined(separator: ", "))
        }
        return try installVerified(collectedSource: workDir, source: "远端", print: print)
    }

    /// 本地数据包安装（145 轮 调研 #5 落地：慢网/无网出路——从有网机器
    /// 拿到四件套目录后本地安装）。签名门与远端路径完全同套（Ed25519
    /// 清单门天然覆盖本地包，零新信任面）；缺件/坏签/坏 JSON 同拒绝语义，
    /// 「远端 config 不可解析拒装」预检同样生效——本地包不降低任何门槛。
    @discardableResult
    static func runFromFile(_ path: String, print: (String) -> Void = { Swift.print($0) }) throws -> URL {
        let dir = URL(fileURLWithPath: (path as NSString).expandingTildeInPath,
                      relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
            .standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            throw UpdateError.install("本地数据包目录不存在：\(dir.path)")
        }
        let missing = payload.filter {
            !FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path)
        }
        if !missing.isEmpty {
            throw UpdateError.install("数据包缺文件：\(missing.joined(separator: ", "))（四件套必须同装——清单门也过不了，但缺件先给更近的病因）")
        }
        return try installVerified(collectedSource: dir, source: "本地数据包", print: print)
    }

    /// 校验+安装公共尾段（远端下载与本地包两条入口收敛到同一硬门）：
    /// Ed25519 清单门 → 远端/包内 config 可解析预检 → staging 换位安装。
    /// 141 轮 P1-2 免竞窗语义保持：verifyCollecting 单次读入的内存字节
    /// 喂给解析与安装（collected 全程只用这一份）。
    @discardableResult
    static func installVerified(collectedSource dir: URL,
                                source: String, print: (String) -> Void) throws -> URL {
        // 2. 签名+哈希双重校验（硬门：不是 .verified 一律拒装）。
        let collected: [String: Data]
        switch Manifest.verifyCollecting(directory: dir) {
        case .verified(let files): collected = files
        case .legacy: throw UpdateError.notVerified("\(source)缺 manifest（发布流水线异常/不完整包）")
        case .invalid(let r): throw UpdateError.notVerified(r)
        }

        // 3. 信息对比（新旧 catalog 规模——只数本次会被替换/安装的**签名目录**
        //    本体，不含 config.local.json 合并条目；否则旧值虚高、增量失真）
        let oldCount = installedCatalogBuildCount()
        // 远端 config 解析失败即拒装（135 轮体检 P3）：Ed25519 有效但 JSON
        // 损坏（发布流水线事故）装进去后，所有隐式载入 config 的命令全数
        // 拒载——工具瘫痪到下一次成功 update-data。此处 try? 只取计数、
        // 失败照装的旧行为恰是这个面的洞。（141 轮：解析自校验内存字节）
        let remoteConfig: Config
        do {
            remoteConfig = try Config(data: collected["config.json"]
                                        ?? Data(contentsOf: dir.appendingPathComponent("config.json")),
                                      origin: "remote")
        } catch {
            throw UpdateError.notVerified("\(source) config.json 不可解析（发布流水线异常）：\(error.localizedDescription)")
        }
        let newCount = remoteConfig.versions.count

        // 4. 安装（staging + 逐文件原子 rename + 失败全量回滚）：四件套逐
        // 个 copy 原来有半个安装窗——中途崩会留下「新 config + 旧 manifest」
        // 混合目录，Manifest.verify 判 .invalid 双向硬拒（工具不可用直到
        // 下次 update-data 成功，无网机器就此瘫痪）。改为先全部暂存到目标
        // 目录（同卷 rename 原子），再逐文件换位；中途失败把已换位的旧文
        // 件放回去——旧校验过的完整集存活到新集完全就位。
        //（141 轮：内存字节写暂存件——不再从工作目录二次盘读。）
        let dest = Config.userDataURL
        do {
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
            try installStaged(from: dir, to: dest, payload: payload, bytes: collected)
            // sudo 装数据时目录交还真实用户——普通用户的后续 update-data
            // 暂存/换位写不被 root 属主目录卡死。
            RealUser.chownToRealUser(dest)
        } catch {
            throw UpdateError.install(error.localizedDescription)
        }

        print("✓ 已安装最新补丁数据（\(source)）→ \(dest.path)")
        if let o = oldCount {
            let n = newCount
            print("  catalog 构建：\(o) → \(n)\(n > o ? "（+\(n - o)）" : "")")
            // 148 轮（D-10）：降级（新集比旧集少构建）此前静默——签名门只保
            // 证「发布者签的」，不保证「不是旧包」：上游回滚/镜像陈旧时用户
            // 无感知丢支持面。如实告警（不阻断——发布者降版也可能是有意的）。
            if n < o {
                print("  ⚠️ 新目录构建数少于当前（\(o) → \(n)）——疑似降级包/陈旧镜像；"
                    + "如非有意，请检查数据源后重试")
            }
        }
        print("  下一步：wxkeep versions / wxkeep doctor 查看新构建支持")
        return dest
    }

    /// update-data 安装目标位上现存目录的构建数（仅签名 config.json 本体，
    /// 不合并 config.local.json——与远端 newCount 同口径）。无目录 = nil。
    static func installedCatalogBuildCount(candidates: [URL]? = nil) -> Int? {
        let urls = candidates ?? [
            Config.userDataURL.appendingPathComponent("config.json"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/config.json"),
        ]
        for url in urls where FileManager.default.fileExists(atPath: url.path) {
            if let data = try? Data(contentsOf: url),
               let config = try? Config(data: data, origin: url.path) {
                return config.versions.count
            }
            return nil   // 存在但不可解析：如实报「读不出」而非跳到下一个
        }
        return nil
    }

    // MARK: - staging 换位安装

    struct StagedItem {
        let stage: URL
        let final: URL
        let backup: URL      // 旧文件换位暂存（final 原不存在时 backup 也不存在）
    }

    /// 四件套两阶段换位：阶段一把全部 payload 拷进 dest 同卷暂存名（此时
    /// 既有安装集一字未动）；阶段二 applySwaps 逐文件 rename 换位。
    /// 141 轮 P1-2：`bytes` 提供校验时刻的内存字节时暂存件从内存写（无二次
    /// 盘读=无竞窗）；键缺席的文件回落工作目录 copyItem（测试缝/旧调用）。
    static func installStaged(from workDir: URL, to dest: URL,
                              payload: [String] = UpdateData.payload,
                              bytes: [String: Data] = [:]) throws {
        sweepCrashResidue(dest: dest, payload: payload)
        var staged: [StagedItem] = []
        do {
            for rel in payload {
                let final = dest.appendingPathComponent(rel)
                let stage = dest.appendingPathComponent(".staging-" + rel)
                if FileManager.default.fileExists(atPath: stage.path) {
                    try FileManager.default.removeItem(at: stage)
                }
                if let data = bytes[rel] {
                    try data.write(to: stage, options: .atomic)
                } else {
                    try FileManager.default.copyItem(at: workDir.appendingPathComponent(rel), to: stage)
                }
                staged.append(StagedItem(
                    stage: stage, final: final,
                    backup: dest.appendingPathComponent(".bak-" + rel)))
            }
        } catch {
            for item in staged { try? FileManager.default.removeItem(at: item.stage) }
            throw error
        }
        try applySwaps(staged)
    }

    /// 崩溃残留启动清扫（124-② 强化，134 轮落地）：applySwaps 的单 rename
    /// 崩溃窗（final 已移入 .bak、stage 未及移入 final——进程死在两 rename
    /// 之间）会留下「.bak-<rel> 在场 + final 缺席」的半套态，直到下次成功
    /// 重跑才自愈。本清扫在 installStaged **入口**先修复该态：孤儿 .bak 放
    /// 回 final（恢复完整旧集——旧集永远是安全基线）；正常的 .bak+final
    /// 并存（上次成功换位的清理失败，窄路径）不动——applySwaps 自身的
    /// 预清逻辑按需处理。清扫失败如实抛（半套态下继续安装可能放大混乱）。
    /// 146 轮 D-5：补**多文件撕裂窗**——换位中途被杀可留「部分文件已换新
    ///（final=新 + .bak=旧）+ 其余仍是旧件（无 .bak）」=「新 config + 旧
    /// manifest」撕裂态（清单门 invalid 拒载，fail-closed 不泄，但安装面
    /// 瘫痪到重跑且报错不指向根因）。判别：0 < 带 .bak 数 < payload 数 =
    /// 撕裂在场 → 回滚全部带 .bak 的文件（旧集=安全基线，与单文件窗同
    /// 哲学）；全带 .bak = 成功换位后的清理残窄路径，不触碰。
    static func sweepCrashResidue(dest: URL, payload: [String]) {
        let fm = FileManager.default
        for rel in payload {
            let final = dest.appendingPathComponent(rel)
            let backup = dest.appendingPathComponent(".bak-" + rel)
            if !fm.fileExists(atPath: final.path),
               fm.fileExists(atPath: backup.path) {
                try? fm.moveItem(at: backup, to: final)
                // move 失败（如 final 突然出现）不视为致命——applySwaps 预清
                // 会再处理；此处只保证「尽力恢复完整旧集」。
            }
        }
        // 撕裂窗判别与回滚（见头注）。
        // 148 轮复核（P3）：回滚前先验当前集。「全部换位完成、正在清理 .bak
        // 时被杀」（applySwaps 尾段 removeItem 循环）在盘上与撕裂态同形
        //（0<withBak<payload），但全部 final 是**已验证新集**——回滚会把新集
        // 打回「新 config + 旧 manifest」撕裂（自愈自己制造撕裂）。换代混装
        // 必然 .invalid（清单只可能覆盖单一世代），已验证 = 换位完成的事实
        // ——跳过回滚、只清陈旧 .bak；真撕裂走原回滚。
        let withBak = payload.filter {
            fm.fileExists(atPath: dest.appendingPathComponent(".bak-" + $0).path)
        }
        if withBak.count > 0, withBak.count < payload.count {
            if case .verified = Manifest.verify(directory: dest) {
                for rel in withBak {
                    try? fm.removeItem(at: dest.appendingPathComponent(".bak-" + rel))
                }
                return
            }
            for rel in withBak {
                let final = dest.appendingPathComponent(rel)
                let backup = dest.appendingPathComponent(".bak-" + rel)
                if fm.fileExists(atPath: final.path) {
                    try? fm.removeItem(at: final)   // 撕裂的新件让位给旧集
                }
                try? fm.moveItem(at: backup, to: final)
            }
        }
    }

    /// 换位阶段：逐文件 rename（同卷原子，换位窗=单文件 rename 微秒级）。
    /// 任何一步失败：已换位的回滚到旧文件、当前文件若已移入 backup 也放
    /// 回——目录停在「完整旧集」。internal 供测试直接驱动回滚路径。
    static func applySwaps(_ staged: [StagedItem]) throws {
        var swapped: [(StagedItem, hadOld: Bool)] = []
        do {
            for item in staged {
                var hadOld = false
                if FileManager.default.fileExists(atPath: item.final.path) {
                    if FileManager.default.fileExists(atPath: item.backup.path) {
                        try FileManager.default.removeItem(at: item.backup)
                    }
                    try FileManager.default.moveItem(at: item.final, to: item.backup)
                    hadOld = true
                }
                do {
                    try FileManager.default.moveItem(at: item.stage, to: item.final)
                    swapped.append((item, hadOld))
                } catch {
                    // 换位失败：旧文件还在 backup 位，先放回去再抛
                    if hadOld {
                        try? FileManager.default.moveItem(at: item.backup, to: item.final)
                    }
                    throw error
                }
            }
        } catch {
            // 回滚全部已换位文件；换位失败的当前文件已在上面处理。回滚
            // 再失败如实指认残留路径（连续两次 FS 失败的窄路径）——静默
            // 留下 .bak-*/缺失 final 的半套态无告警。
            for (item, hadOld) in swapped.reversed() {
                do {
                    if hadOld {
                        if FileManager.default.fileExists(atPath: item.final.path) {
                            try FileManager.default.removeItem(at: item.final)
                        }
                        try FileManager.default.moveItem(at: item.backup, to: item.final)
                    } else {
                        try FileManager.default.removeItem(at: item.final)
                    }
                } catch {
                    // 148 轮复核（P3）：警告走 stderr（机读 stdout 契约面）。
                    Config.noteToStderr("⚠️ 回滚失败：\(hadOld ? "\(item.backup.lastPathComponent) → \(item.final.lastPathComponent)" : item.final.lastPathComponent)"
                          + "——目录可能处于半套态，请手工检查 .bak-*/.staging-* 残留后重跑 update-data")
                }
            }
            throw error
        }
        // 成功：清暂存备份
        for (item, _) in swapped {
            try? FileManager.default.removeItem(at: item.backup)
        }
    }
}
