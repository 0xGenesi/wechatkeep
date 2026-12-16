import ArgumentParser
import Foundation

// MARK: - 撤回原文复原纯逻辑（ROADMAP 80 轮：原地覆写不触发 FTS 同步，原文残留 content 表）

/// FTS content 表文档判定与查询批切分（独立成纯函数供回归测试钉死）
enum RevokeRecovery {
    struct RecoveredRecord: Codable, Equatable {
        var chat: String
        var name: String?      // 会话显示名（contact.db 解析；缺省=chat）
        var time: Int          // 原消息 create_time（灰条行原地保留）
        var form: String       // self / other
        var localId: Int
        var db: String
        var length: Int        // 复原文本 UTF-8 字节数
        var text: String
    }

    /// FTS 文档是否为灰条文本（被同步覆盖）——实测 synced=0，此分支仅为防御
    static func isTipDocument(_ text: String) -> Bool {
        text.contains("撤回了一条消息") || text.contains("<sysmsg")
    }

    /// 会话显示名解析（contact.db 字段 fallback：备注 > 昵称 > 微信号 > 原始 ID）
    static func displayName(remark: String, nickName: String, alias: String, username: String) -> String {
        for c in [remark, nickName, alias] where !c.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return c
        }
        return username
    }

    /// Markdown 报告渲染：会话分组（最近活跃在前），会话内时间升序，原文 blockquote
    static func renderMarkdown(records: [RecoveredRecord], generatedAt: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.timeZone = .current
        // 149 轮（lane2 P3）：非格里高利历环境（佛历等）不锚 POSIX = 年代
        // 错位（实测 2569…）+ 按名排序乱序。与 148 轮 DbKeys/Audit/Backup
        // 同课同修（本文件此前两处漏网）。
        f.locale = Locale(identifier: "en_US_POSIX")
        var out = "# 撤回原文复原报告\n\n"
        out += "- 生成：\(f.string(from: generatedAt))\n"
        out += "- 记录：\(records.count) 条 / 会话：\(Set(records.map(\.chat)).count) 个\n\n"
        let byChat = Dictionary(grouping: records) { $0.chat }
        for (chat, group) in byChat.sorted(by: { ($0.value.map(\.time).max() ?? 0) > ($1.value.map(\.time).max() ?? 0) }) {
            let name = group.compactMap(\.name).first ?? chat
            out += "## \(name)\n\n`\(chat)` · \(group.count) 条\n\n"
            for r in group.sorted(by: { $0.time < $1.time }) {
                let who = r.form == "self" ? "我撤回" : "对方撤回"
                out += "### \(r.time > 0 ? f.string(from: Date(timeIntervalSince1970: TimeInterval(r.time))) : "时间未知") · \(who)\n\n"
                for line in r.text.split(separator: "\n", omittingEmptySubsequences: false) {
                    out += "> \(line)\n"
                }
                out += "\n"
            }
        }
        return out
    }

    /// FTS 文档解码（content 表 c0 为明文 UTF-8，非 zstd）
    static func decodeDocument(_ hex: String) -> String? {
        guard !hex.isEmpty, let data = [UInt8](hexString: hex) else { return nil }
        return String(bytes: data, encoding: .utf8)
    }

    /// 灰条候选（account 维度随 102 轮多账号隔离引入：各账号的
    /// name2id/localId 编号互相独立，跨账号合并会让 A 的会话错配
    /// B 的 FTS 原文——81 轮单账号语境的隐含假设随切号场景失效）。
    struct RecoverTip {
        var account: String
        var username: String
        var sid: Int?
        var localId: Int
        var ts: Int
        var form: RevokeTipClassifier.Form
        var db: String
    }

    /// 汇总判定（纯函数，供回归测试钉死多账号隔离）：tips × FTS 文档 ×
    /// 显示名全部按账号隔离匹配。
    static func assembleRecords(
        tips: [RecoverTip],
        docs: [String: [Int: [Int: String]]],        // account → sid → localId → hex(c0)
        displayNames: [String: [String: String]]     // account → username → 显示名
    ) -> (records: [RecoveredRecord], absent: Int, synced: Int, undecodable: Int) {
        var records: [RecoveredRecord] = []
        var absent = 0, synced = 0, undecodable = 0
        for t in tips {
            guard let sid = t.sid, let hex = docs[t.account]?[sid]?[t.localId] else {
                absent += 1; continue
            }
            guard let text = decodeDocument(hex) else { undecodable += 1; continue }
            if isTipDocument(text) { synced += 1; continue }
            let resolved = displayNames[t.account]?[t.username]
            records.append(RecoveredRecord(
                chat: t.username, name: (resolved != nil && resolved != t.username) ? resolved : nil,
                time: t.ts, form: t.form.rawValue,
                localId: t.localId, db: t.db, length: text.utf8.count, text: text))
        }
        return (records, absent, synced, undecodable)
    }

    /// 会话×local_id 反查项 → WHERE 条件批（OR 连接），每批总 IN 项数 ≤ cap。
    /// 批化动机：content 表无 (c4,c1) 索引，逐会话查询=全表扫描 ×4 分片 ×会话数；
    /// 批化把扫描次数从 4×会话数压到 4×批数。
    static func ftsQueryBatches(
        _ sessions: [(sid: Int, lids: [Int])], cap: Int = 500
    ) -> [String] {
        var out: [String] = []
        var groups: [String] = []
        var terms = 0
        for s in sessions where !s.lids.isEmpty {
            var offset = 0
            while offset < s.lids.count {
                let take = min(cap - terms, s.lids.count - offset)
                if take <= 0 {
                    out.append(groups.joined(separator: " OR "))
                    groups = []; terms = 0
                    continue
                }
                let slice = s.lids[offset..<offset + take]
                groups.append("c4=\(s.sid) AND c1 IN (\(slice.map(String.init).joined(separator: ",")))")
                terms += take
                offset += take
            }
        }
        if !groups.isEmpty { out.append(groups.joined(separator: " OR ")) }
        return out
    }
}

// MARK: - recover 命令

extension Wxkeep.DbKeysCommand {
    struct Recover: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "撤回原文复原：灰条行反查 FTS 全文索引导出被撤回的原始文本（历史全量可用）")

        @Option(name: .long, help: "只复原此时刻之后的灰条（ISO8601 / yyyy-MM-dd HH:mm / epoch 秒）")
        var since: String?
        @Option(name: .long, help: "只复原会话名含此子串的灰条（wxid / 群 ID）")
        var chat: String?
        @Option(name: .long, help: "输出格式：jsonl（默认，机器可读）或 markdown（按会话分组的阅读报告）")
        var format: OutputFormat = .jsonl
        @Option(name: .long, help: "输出路径（默认用户数据目录 recovered/recovered-<时间戳>.jsonl 或 .md，0600）")
        var output: String?
        @Option(name: .long, help: "sqlcipher 可执行路径（默认 brew/PATH 探测）")
        var sqlcipher: String?
        @Option(name: .long, help: "密钥库路径（默认 $WXKEEP_DBKEYS → 用户数据目录 dbkeys.json → ./var/dbkeys/keys.json 仅当前者不存在时，一次性迁入后不再使用）")
        var keys: String?
        @Option(name: .long, help: "终端预览最近 N 条（只出会话/时间/长度，不出内容）")
        var latest: Int = 0
        @Flag(name: .long, help: "把复原原文直接打印到终端（默认只写文件）")
        var stdout = false

        enum OutputFormat: String, CaseIterable, ExpressibleByArgument {
            case jsonl, markdown
        }

        mutating func run() throws {
            guard let exe = Audit.resolveSQLCipher(explicit: sqlcipher) else {
                throw ValidationError("未找到 sqlcipher（brew install sqlcipher 或 --sqlcipher 指定）")
            }
            // 146 轮：密钥库走统一解析（规范位优先，开发位一次性迁入）——
            // --stdout 把复原原文直吐终端，提示行走 stderr 不污染输出流。
            let (resolvedStore, loadedStore) = DbKeysFiles.openStore(explicit: keys, printNotes: false)
            let store = loadedStore
            for note in resolvedStore.notes {
                FileHandle.standardError.write(Data((note + "\n").utf8))
            }
            let sinceTS = try Audit.parseTimestamp(since)
            let accounts = WeChatDBFinder.accounts()
            guard !accounts.isEmpty else { throw ValidationError("未找到 xwechat_files 账号目录") }

            // 146 轮 I-8：--stdout 的 stdout 是纯原文流（管道/脚本消费合同）
            // ——进度/警告行在 --stdout 下改走 stderr（此前同走 stdout，原文
            // 流被「· FTS 会话映射…」等行污染）。非 --stdout 模式行为不变。
            let progress: (String) -> Void
            if stdout {
                progress = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
            } else {
                progress = { print($0) }
            }

            // 1. FTS session 映射（account → username → rowid；各账号编号独立）
            // 明文库披露（136 轮评审 P3）：isPlain 跳过此前全静默——check 有
            // plain 计数而 recover 无，口径不一致；明文库的灰条不进任何统计，
            // 复原覆盖面凭空缺一块且无线索。不收紧行为（加密库照旧全跑），
            // 只如实报数（FTS/消息/通讯录三处合计）。
            var plainSkipped = 0
            var unreadableDBs = 0   // 146 轮 I-10：page1 读失败不再静默蒸发
            var ftsUser2Sid: [String: [String: Int]] = [:]
            var ftsKeyed: [String: (url: URL, key: [UInt8])] = [:]
            // 123 轮体检 P2：FTS 密钥缺失的账号此前被静默 continue——其灰条
            // 全部落进「无 FTS 文档」桶且归因成「非文本原文为主」，用户以为
            // 原文确实不在。如实分报：单独点名 + 指引重捕。
            var ftsKeyMissing: [String] = []
            for account in accounts {
                guard let fts = WeChatDBFinder.encryptedDBs(account: account, live: true)
                    .first(where: { $0.lastPathComponent == "message_fts.db" }) else { continue }
                guard let page = WeChatDBFinder.page1(of: fts) else {
                    unreadableDBs += 1
                    continue
                }
                if WeChatDBFinder.isPlain(page) { plainSkipped += 1; continue }
                let salt = SQLCipherGeometry.saltOfPage1(page: page)
                guard let key = store.keyFor(basename: fts.lastPathComponent, account: account, salt: salt, page: page) else {
                    ftsKeyMissing.append(account)
                    continue
                }
                ftsKeyed[account] = (fts, key)
                var mapping: [String: Int] = [:]
                for line in try Audit.runSQL(exe, db: fts, key: key,
                                         statements: "SELECT rowid, username FROM name2id;") {
                    let p = line.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
                    guard p.count == 2, let sid = Int(p[0]) else { continue }
                    mapping[String(p[1])] = sid
                }
                ftsUser2Sid[account] = mapping
            }
            guard !ftsUser2Sid.isEmpty else {
                // 152 轮 lane2 P3-10：密钥缺失（ftsKeyMissing 非空）与「本机
                // 微信根本不产 message_fts.db」是两个案子——后者 dbkeys capture
                // 造不出 FTS 库，重试死循环。无库态独立成案，不给 capture 处方。
                if ftsKeyMissing.isEmpty {
                    throw ValidationError("本机微信未产出 message_fts.db（FTS 全文索引库）"
                        + "——撤回复原依赖该库，当前不可用（非密钥问题，dbkeys capture 无济于事）。"
                        + "微信版本/配置不产 FTS 库时此功能天然缺席。")
                }
                throw ValidationError(DbKeysFiles.unavailableKeyMessage(
                    db: "message_fts.db", account: ftsKeyMissing.joined(separator: "、"),
                    storeURL: resolvedStore.url, store: store)
                    + "（需微信已 patch 并重新扫码登录）")
            }
            // 142 P3：总数而非 max（「340 项 × 2 账号」原读作每账号 N 项）
            progress("· FTS 会话映射 合计 \(ftsUser2Sid.values.map(\.count).reduce(0, +)) 项 / \(ftsUser2Sid.count) 账号")

            // 2. 灰条收集（原地覆写形态：self/other；xml=78 轮已裁非洞原消息并存，不适用复原）
            var tips: [RevokeRecovery.RecoverTip] = []
            var unknownForm = 0
            for account in accounts {
                let dbs = WeChatDBFinder.encryptedDBs(account: account, live: true)
                    .filter { url in
                        let n = url.lastPathComponent
                        return n.hasPrefix("message_") && !n.contains("fts")
                            && !n.contains("biz") && !n.contains("resource")
                    }
                for db in dbs {
                    guard let page = WeChatDBFinder.page1(of: db) else {
                        unreadableDBs += 1
                        continue
                    }
                    if WeChatDBFinder.isPlain(page) { plainSkipped += 1; continue }
                    let salt = SQLCipherGeometry.saltOfPage1(page: page)
                    guard let key = store.keyFor(basename: db.lastPathComponent, account: account, salt: salt, page: page) else {
                        throw ValidationError(DbKeysFiles.unavailableKeyMessage(
                            db: db.lastPathComponent, account: account,
                            storeURL: resolvedStore.url, store: store))
                    }
                    let tables = try Audit.listMsgTables(db: db, exe: exe, key: key)
                    let names = try Audit.nameMap(db: db, exe: exe, key: key)
                    var dbTips = 0
                    for chunk in tables.chunked(into: 400) {
                        for line in try Audit.queryTips(db: db, exe: exe, key: key, tables: chunk, since: sinceTS) {
                            let parts = line.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
                            guard parts.count == 4 else { continue }
                            guard let raw = Audit.hexData(String(parts[3])),
                                  let body = Zstd.decompress(raw) else {
                                unknownForm += 1
                                continue
                            }
                            let form = RevokeTipClassifier.classify(body)
                            guard form == .selfRevoke || form == .otherRevoke else { continue }
                            let username = names[String(parts[0])] ?? String(parts[0])
                            if let chat, !username.contains(chat) { continue }
                            let ts = Int(parts[2]) ?? 0
                            tips.append(RevokeRecovery.RecoverTip(
                                account: account, username: username,
                                sid: ftsUser2Sid[account]?[username],
                                localId: Int(parts[1]) ?? 0, ts: ts, form: form,
                                db: db.lastPathComponent))
                            dbTips += 1
                        }
                    }
                    if dbTips > 0 { progress("· \(db.lastPathComponent)：灰条 \(dbTips) 条") }
                }
            }
            if unreadableDBs > 0 {
                progress("ℹ︎ \(unreadableDBs) 库 page1 不可读——已跳过（其灰条不在复原面内；核对文件完整性）")
            }
            progress("· 原地覆写灰条（复原候选）\(tips.count) 条（未分类 \(unknownForm)）")
            if plainSkipped > 0 {
                progress("· ℹ︎ 明文库跳过 \(plainSkipped) 库（FTS/消息/通讯录合计）——其灰条不在上述统计内")
            }

            // 3. FTS 反查（按账号隔离批化 ×4 分片——跨账号查同一批会把
            // sid 巧合相同的行错配进来；每账号只打自己的 fts 库）
            var accountBatches: [String: [String]] = [:]
            for account in accounts {
                var bySid: [(sid: Int, lids: [Int])] = []
                let grouped = Dictionary(grouping: tips.filter { $0.account == account && $0.sid != nil }) { $0.sid! }
                for (sid, group) in grouped {
                    bySid.append((sid, group.map(\.localId)))
                }
                bySid.sort { $0.sid < $1.sid }
                accountBatches[account] = RevokeRecovery.ftsQueryBatches(bySid)
            }
            var docs: [String: [Int: [Int: String]]] = [:]   // account → sid → localId → hex(c0)
            var shardNote = ""
            let ftsSorted = ftsKeyed.sorted { $0.key < $1.key }
            for shard in 0...3 {
                var sawRows = false
                for (account, fts) in ftsSorted {
                    guard let batches = accountBatches[account] else { continue }
                    for (i, term) in batches.enumerated() {
                        let sql = "SELECT c4, c1, hex(coalesce(c0,'')) FROM message_fts_v4_\(shard)_content WHERE \(term);"
                        // 分片表缺失（schema 漂移/老库无此分片）按空集容错——
                        // 其余错误（退出码/stderr）如实抛出，不再伪装成空结果。
                        let lines: [String]
                        do {
                            lines = try Audit.runSQL(exe, db: fts.url, key: fts.key, statements: sql)
                        } catch {
                            guard String(describing: error).contains("no such table") else { throw error }
                            continue
                        }
                        for line in lines {
                            let p = line.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
                            guard p.count == 3, let sid = Int(p[0]), let lid = Int(p[1]) else { continue }
                            if docs[account] == nil { docs[account] = [:] }
                            if docs[account]?[sid] == nil { docs[account]?[sid] = [:] }
                            if docs[account]?[sid]?[lid] == nil { docs[account]?[sid]?[lid] = String(p[2]) }
                            sawRows = true
                        }
                        if i % 40 == 39 { progress("·   分片\(shard) 反查 \(i + 1)/\(batches.count) 批") }
                    }
                }
                shardNote += sawRows ? "S\(shard)✓ " : "S\(shard)· "
            }
            progress("· FTS 命中分片：\(shardNote)")

            // 4. 会话显示名解析（contact.db：备注 > 昵称 > 微信号；按账号隔离）
            var displayNames: [String: [String: String]] = [:]
            var contactKeyMissing: [String] = []   // 124 轮体检 P3：与 FTS 密钥分报同款（静默 continue = 显示名缺失无解释）
            for account in accounts {
                guard let contact = WeChatDBFinder.encryptedDBs(account: account, live: true)
                    .first(where: { $0.lastPathComponent == "contact.db" }) else { continue }
                guard let page = WeChatDBFinder.page1(of: contact) else { continue }
                if WeChatDBFinder.isPlain(page) { plainSkipped += 1; continue }
                let salt = SQLCipherGeometry.saltOfPage1(page: page)
                guard let key = store.keyFor(basename: contact.lastPathComponent, account: account, salt: salt, page: page) else {
                    contactKeyMissing.append(account)
                    continue
                }
                var names: [String: String] = [:]
                for line in try Audit.runSQL(exe, db: contact, key: key,
                                         statements: "SELECT username, coalesce(remark,''), coalesce(nick_name,''), coalesce(alias,'') FROM contact;") {
                    let p = line.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
                    guard p.count == 4 else { continue }
                    let username = String(p[0])
                    names[username] = RevokeRecovery.displayName(
                        remark: String(p[1]), nickName: String(p[2]),
                        alias: String(p[3]), username: username)
                }
                displayNames[account] = names
            }
            progress("· 会话名映射 合计 \(displayNames.values.map(\.count).reduce(0, +)) 项 / \(displayNames.count) 账号")

            // 5. 复原判定与导出（纯函数 assembleRecords：账号隔离匹配）
            let assembled = RevokeRecovery.assembleRecords(
                tips: tips, docs: docs, displayNames: displayNames)
            let records = assembled.records.sorted { $0.time < $1.time }
            let named = records.filter { $0.name != nil }.count

            // 默认输出带时间戳：FTS 文档可能已被微信清理（不可再生），静默
            // 覆盖上一次复原报告 = 数据丢失。143 轮 A-6：秒级粒度对脚本化
            // 连跑不够——对齐 Backup.make 的亚秒 stamp；同路径在场仍拒。
            let stamp: String = {
                let f = DateFormatter()
                f.dateFormat = "yyyyMMdd-HHmmss-SSSSSS"
                // 149 轮（lane2 P3）：同上——文件名时间戳必须历法无关。
                f.locale = Locale(identifier: "en_US_POSIX")
                return f.string(from: Date())
            }()
            let ext = format == .markdown ? "md" : "jsonl"
            let outURL = output.map { URL(fileURLWithPath: PathUtil.expandTilde($0)) }
                ?? Config.userDataURL.appendingPathComponent("recovered/recovered-\(stamp).\(ext)")
            // 141 轮 P2：显式 --output 已存在 = 拒绝（默认路径带时间戳正是
            // 为防覆盖唯一复原记录——显式路径不该绕过同一保护）；143 轮：
            // 默认路径同款 fileExists 拒绝（亚秒撞名或手工预置同名件时兜底）。
            if FileManager.default.fileExists(atPath: outURL.path) {
                throw ValidationError(
                    "输出已存在：\(outURL.path)——为防覆盖唯一复原记录（FTS 文档可能已被微信清理、"
                    + "不可再生），请换一个输出路径（默认文件名自带时间戳不会冲突）")
            }
            try FileManager.default.createDirectory(
                at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            // 149 轮（lane2 P2，148 saveStore 同型位点）：sudo recover 的输出
            // 目录/报告落 root 属主——真实用户读不到自己含聊天内容的复原
            // 报告，且此后非 sudo recover 在该目录 EACCES（错误无 chown 处
            // 方）。目录走 ensureUserDataDir（收域后 chown 语义见 149 修复），
            // 报告文件写完归还真实用户。显式 --output 的域外目录：新建链
            // chown 安全、既有目录不动（ensureUserDataDir 收域规则）。
            try Config.ensureUserDataDir(outURL.deletingLastPathComponent())
            RealUser.chownToRealUser(outURL)
            let payload: Data
            switch format {
            case .jsonl:
                let enc = JSONEncoder()
                enc.outputFormatting = [.sortedKeys]
                var data = Data()
                for r in records {
                    data.append(try enc.encode(r))
                    data.append(Data("\n".utf8))
                }
                payload = data
            case .markdown:
                payload = Data(RevokeRecovery.renderMarkdown(records: records, generatedAt: Date()).utf8)
            }
            // 143 轮 A-5：机密件「权限先于 rename」（142 P2 dbkeys 同课）——
            // 旧序 atomic 落盘 0644 再补 chmod 存在世界可读窗 + chmod 失败
            // 时 0644 全文聊天记录留存。
            // 148 轮复核（P3）：换 createExclusive（O_CREAT|O_EXCL）——
            // overwrite 的 rename 尾段会静默替换 fileExists 预检之后才出现
            // 的同名件（并发 recover/脚本），唯一复原记录被无声销毁；预检
            // 保留为友好报错，独占创建承担真正的保护语义。
            do {
                try SafeWrite.createExclusive(payload, to: outURL, permissions: 0o600)
            } catch let err as NSError where err.domain == NSPOSIXErrorDomain && err.code == Int(EEXIST) {
                throw ValidationError(
                    "输出已存在：\(outURL.path)——为防覆盖唯一复原记录（FTS 文档可能已被微信清理、"
                    + "不可再生），请换一个输出路径（默认文件名自带时间戳不会冲突）")
            }

            progress("复原结果：成功=\(records.count)（含显示名 \(named)）无 FTS 文档（非文本原文为主）=\(assembled.absent) 文档不可解码=\(assembled.undecodable) 被同步覆盖=\(assembled.synced)")
            if !ftsKeyMissing.isEmpty {
                progress("⚠️ \(ftsKeyMissing.count) 个账号 FTS 密钥缺失（\(ftsKeyMissing.joined(separator: "、"))）——"
                      + "其灰条按「无 FTS 文档」计，可能低估可复原量；先 `wxkeep dbkeys capture` 重捕后重跑")
            }
            if !contactKeyMissing.isEmpty {
                progress("⚠️ \(contactKeyMissing.count) 个账号 contact.db 密钥缺失（\(contactKeyMissing.joined(separator: "、"))）——"
                      + "该账号显示名缺失（输出回退微信号/原始键）；同因 FTS 缺失则一并按上一行处理")
            }
            progress("输出：\(outURL.path)（0600，含聊天内容——注意保管，勿入仓库）")
            for r in records.suffix(max(latest, 0)).reversed() {   // 负值夹 0（同 dbkeys audit）
                let label = r.name ?? r.chat
                progress("  \(r.time > 0 ? Audit.fmt(r.time) : "?") [\(r.form)] \(label) (\(r.length)B)")
            }
            if stdout {
                for r in records {
                    print("---- \(Audit.fmt(max(r.time, 0))) [\(r.form)] \(r.name ?? r.chat)")
                    print(r.text)
                }
            }
        }
    }
}
