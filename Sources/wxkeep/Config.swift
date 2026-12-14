import Foundation

/// Patch catalog: `config.json`, a JSON array of per-build entries.
///
/// Two entry modes coexist:
/// - precise: `addr` (hex VA into the arch slice) — curated, verified data
/// - recipe:  `recipe` (M2) — resolved to a VA at patch time by RecipeEngine,
///            then gated by `expected` exactly like precise entries
///
/// Safety invariant: an entry without `expected` (original bytes) is quarantined —
/// `Patcher` refuses to write it unless explicitly overridden, and `restore`
/// can never invert it.
struct Config {
    var versions: [VersionEntry]

    // MARK: - Model

    struct VersionEntry: Codable {
        let version: String
        var targets: [Target]
        var note: String?
    }

    struct Target: Codable {
        let identifier: String
        /// Path inside the .app bundle. Missing = "Contents/MacOS/WeChat".
        var binary: String?
        var entries: [PatchEntry]
    }

    struct PatchEntry: Codable {
        let arch: Arch
        /// Hex VA within the arch slice (precise mode). Nil for recipe entries.
        var addr: String?
        /// Locator recipe (M2). Reserved now so the schema is stable.
        var recipe: [String: String]?
        /// Original bytes accepted before patching, hex. May list several
        /// variants (pristine + already-patched states). Nil = quarantined.
        var expected: ExpectedVariants?
        /// Bytes to write, hex. (`var`: restore inverts asm/expected in a copy.)
        var asm: String
        /// Provenance: which upstream catalog / analysis produced this entry.
        var source: String?
    }

    struct ExpectedVariants: Codable, Equatable {
        let values: [String]

        init(_ values: [String]) { self.values = values }
        init(_ single: String) { self.values = [single] }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let single = try? container.decode(String.self) {
                values = [single]
            } else {
                values = try container.decode([String].self)
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(values)
        }
    }

    enum Arch: String, Codable {
        case arm64
        case x86_64

        var cpuType: Int32 {
            switch self {
            case .arm64: return 0x0100000C
            case .x86_64: return 0x01000007
            }
        }
    }

    // MARK: - Errors

    enum LoadError: Error, CustomStringConvertible {
        case notFound(searched: [String])
        case malformed(String)
        case refusedSudoCwd(String)
        /// 145 轮 P2：userData 安装位清单缺失（合法形态不存在——update-data
        /// 四件套必同装）。独立成案给处方，不落 malformed 病句。
        case manifestMissing(String)
        /// 146 轮 P0：隐式候选落在非正当位置（非 userData 规范位、非 exe 侧）
        /// 且无清单——cwd/cwd 祖先等用户可写目录的字节本可以驱动特权/常规
        /// 补丁写（Ed25519 门被「无清单即 legacy 放行」旁路）。RELEASE 恒拒。
        case untrustedImplicit(String)
        /// 146 轮 P1-2：sudo 语境拒绝并入 config.local.json（无签名、用户
        /// 可写——root 定点写不被未签名输入驱动）。
        case localRefusedUnderSudo(String)

        var description: String {
            switch self {
            case .notFound(let searched):
                "config.json not found. Searched: \(searched.joined(separator: ", ")). "
                + "Run `wxkeep update-data` to install the signed catalog, pass --config <path>, "
                + "or place config.json next to the executable."
            case .manifestMissing(let path):
                "userData 数据目录的发布清单缺失（manifest.json/manifest.sig 被删或未装）: \(path)。"
                + "该位置的 config 必须有 Ed25519 清单护航——运行 `wxkeep update-data` 重装签名数据包后重试。"
            case .malformed(let detail):
                "config.json is malformed: \(detail)"
            /// 143 轮 B-P2-3：sudo 下隐式 cwd 拒载此前复用 malformed——文件
            /// 没坏却被冠「malformed」前缀，把用户引向重建配置的错误排障
            /// 方向。独立成案，处方即解法。
            case .refusedSudoCwd(let path):
                "sudo 下拒绝隐式使用工作目录的 config.json（信任域原因）：\(path)。"
                + "加 `--config <path>` 显式指定后重试（如仓库根目录的 config.json）。"
            case .untrustedImplicit(let path):
                "隐式发现的 config.json 缺少签名清单，且不在正当位置（userData 安装位 / 可执行文件随包目录）：\(path)。"
                + "工作目录里的未签名数据可驱动补丁写入——拒绝装载。运行 `wxkeep update-data` 安装签名数据包，"
                + "或加 `--config <path>` 显式指定后重试。"
            case .localRefusedUnderSudo(let path):
                "sudo 下拒绝并入 config.local.json（无签名、用户可写——特权定点写不被未签名输入驱动）：\(path)。"
                + "非 sudo 运行（WeChat.app 通常用户自有可写），或接受仅用显式 --config 指定的目录。"
            }
        }
    }

    // MARK: - Loading

    /// Local-first resolution: explicit flag > ./config.json > next to the
    /// executable (resolving symlinks — brew's /usr/local/bin/wxkeep points
    /// into the Cellar) > walk up from it (max 8 levels).
    /// `euid` 参数化便测（sudo 门不可在测试进程真成 root）；`exeChain`
    /// 同（exe 侧分类与候选注入，nil = 按当前可执行文件解析）。
    static func load(explicit: String?, cwd: String = FileManager.default.currentDirectoryPath,
                     localOverride: URL? = nil, euid: UInt32 = geteuid(),
                     exeChain: [URL]? = nil) throws -> Config {
        var candidates: [String] = []
        if let explicit {
            // 显式路径必须真实存在：拼错的 --config 静默回落到候选链 = 加载
            // 到另一份目录（expected 门拿错基准）而无任何提示。~ 同步展开。
            let expanded = (explicit as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: expanded) else {
                throw LoadError.notFound(searched: [expanded])
            }
            candidates.append(expanded)
        }
        let chain = exeChain ?? Self.exeSideChain()
        candidates.append(cwd + "/config.json")
        // update-data 的安装位（用户级、免 sudo）：优先于随包分发 的旧数据
        candidates.append(Self.userDataURL.appendingPathComponent("config.json").path)
        // Resolve the executable's symlink: brew's /usr/local/bin/wxkeep →
        // ../Cellar/wxkeep/<ver>/bin/wxkeep, where config.json is staged.
        candidates.append(contentsOf: chain.map { $0.appendingPathComponent("config.json").path })
        guard let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            throw LoadError.notFound(searched: candidates)
        }
        // 候选位置分类（146 轮 P0 信任规则的基准）：userData 规范位 /
        // exe 侧（brew Cellar 布局随包四件套）/ 其余（cwd、cwd 祖先——
        // PATH 调用误解析的历史形态，及其它一切用户可写目录）。
        let source = implicitSource(
            of: path, cwd: cwd, exeChain: chain,
            canonicalPath: Self.userDataURL.appendingPathComponent("config.json").path)
        // 供应链门（sudo 面）：root 语境下隐式候选只允许正当位置——字面
        // cwd 与 cwd 祖先等可写目录一概拒载（144 轮「字面 cwd 收窄」的完全
        // 形态：146 P0 A-1 证明祖先候选可绕过字面比对，此处按位置分类判）。
        // userData/exe 侧候选不在此列（下一行的清单门对它们照常生效）。
        if explicit == nil, euid == 0, source == .other {
            throw LoadError.refusedSudoCwd(path)
        }

        // 供应链门：隐式发现的 config（非用户显式指定）做发布清单校验。
        // 清单缺失 = 旧分发；清单存在且校验不过 = 数据被改动，拒载。
        // 141 轮 P1-2：verifyCollecting 免竞窗——哈希与解码同一份内存字节
        //（「验盘上 A、再读换身 B」的毫秒窗换文件攻击面关死，Signatures/
        // UpdateData 同轮改道）。
        var verifiedData: Data?
        if explicit == nil {
            let dir = URL(fileURLWithPath: path).deletingLastPathComponent()
            switch Manifest.verifyCollecting(directory: dir) {
            case .legacy:
                // 146 轮 P0：合法的无清单 legacy 态只剩 DEBUG dev-copy。
                // 145 轮已立 userData 硬拒（rm 两件绕 Ed25519）；本轮补齐
                // 其余位置——cwd/cwd 祖先是攻击者可写目录，RELEASE 下无清单
                // 即拒载（P0 X-1/D-1/A-1 三触发面同关）。brew 0.2.x 随包
                // 四件套自带 manifest（Formula 可证），合法安装不受影响。
                if source == .canonicalUserData {
                    throw LoadError.manifestMissing(path)
                }
                guard allowImplicitLegacyWithoutManifest else {
                    throw LoadError.untrustedImplicit(path)
                }
                noteToStderr("note: no signed manifest next to \(path) — pre-v0.1.3 data or dev copy (DEBUG)")
            case .invalid(let reason):
                throw LoadError.malformed("manifest check FAILED for \(path): \(reason). "
                    + "Refusing to load data that does not match its signed manifest.")
            case .verified(let files):
                verifiedData = files["config.json"]
                // 146 安装面：min_cli 时效提示（清单可声明随包数据要求的
                // 最低 CLI 版本——brew CLI 落后于数据时给升级处方而非
                // 「不识别字段」的裸报错）。
                if let notice = Manifest.minCliNotice(collectedManifest: files["manifest.json"]) {
                    noteToStderr("⚠️ \(notice)")
                }
            }
        }
        let data: Data
        if let verifiedData {
            data = verifiedData
        } else {
            do { data = try Data(contentsOf: URL(fileURLWithPath: path)) }
            catch { throw LoadError.malformed("unreadable at \(path): \(error.localizedDescription)") }
        }
        var config = try Config(data: data, origin: path)
        // OTA 遮蔽检测（111 轮 UX P1）：加载位 = 用户级（update-data 安装位，
        // 搜索序优先于随包数据）时与随包目录比构建数——旧快照会永久压住
        // brew upgrade 带来的新数据且无提示，用户会被引向注定可能失败的
        // locate。提示刷新动作（刷新后本提示自然消失）。
        if explicit == nil, let notice = staleCatalogNotice(loadedPath: path) {
            noteToStderr("⚠️ \(notice)")
        }

        // 本地定位条目（locate --append 产物）：与签名目录分文件、不走清单门——
        // 它们派生自用户自己的二进制，expected 门在 patch 时仍然校验真实字节。
        // 本地定位文件固定在用户级数据目录：brew（Cellar root 目录）用户也可写。
        // 146 轮 P1-2 并入面收窄：
        // - explicit --config 时**不并入**——显式指定 = 完全使用那份文件
        //  （此前无条件并入 = 隐式混入第二数据源；在场时 stderr 点名提示）。
        // - sudo 语境**拒载**——无签名、用户可写的输入不该驱动特权定点写
        //  （expected 全通配即可任意写，见 ExpectedPattern 的全通配门）。
        let localURL = localOverride ?? Self.userDataURL.appendingPathComponent("config.local.json")
        let localExists = FileManager.default.fileExists(atPath: localURL.path)
        if localExists {
            if explicit != nil {
                noteToStderr("note: --config 显式指定——config.local.json 不并入（\(localURL.path)）")
            } else if euid == 0 {
                throw LoadError.localRefusedUnderSudo(localURL.path)
            } else {
                do {
                    let ldata = try Data(contentsOf: localURL)
                    let local = try Config(data: ldata, origin: localURL.path)
                    config.merge(local: local)
                } catch {
                    // 本地定位文件坏 ≠ 主目录坏：点名文件 + 给出修复动作（该文件
                    // 是 locate --append 的派生产物，可安全删除重建）。
                    throw LoadError.malformed(
                        "config.local.json (\(localURL.path)) 损坏: \(error.localizedDescription). "
                        + "修复：删除该文件后重跑 locate --append（或修正其 JSON）。")
                }
            }
        }
        return config
    }

    // MARK: - 隐式候选信任规则（146 轮 P0）

    /// 隐式候选无清单 legacy 的放行开关：DEBUG 构建默认 true（dev copy /
    /// 本地实验照旧），RELEASE 恒 false（P0：一切隐式位置必须清单 verified）。
    /// 测试缝：显式置 false 可在 DEBUG 下锁 RELEASE 行为。
    nonisolated(unsafe) static var allowImplicitLegacyWithoutManifest: Bool = {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }()

    enum ImplicitSource: Equatable {
        case canonicalUserData   // update-data 安装位（必有 manifest，缺失即拒）
        case exeSide             // 可执行文件随包链（brew Cellar 布局）
        case other               // cwd / cwd 祖先 / 其它用户可写目录
    }

    /// exe 侧候选目录链（可执行文件所在目录向上 8 级）。单一出处供 load /
    /// staleCatalogNotice / locatedDirectory 三处复用（防三处漂移）。
    static func exeSideChain(exePath: String = ExecutablePath.current()) -> [URL] {
        var dir = URL(fileURLWithPath: exePath).deletingLastPathComponent()
        var chain = [URL]()
        for _ in 0..<8 {
            chain.append(dir)
            dir.deleteLastPathComponent()
        }
        return chain
    }

    /// 命中候选的位置分类。`canonicalPath` = userData 规范位 + 文件名
    ///（Config 与 Signatures 文件名不同，调用方各传各的）；含测试注入的
    /// override（WXKEEP_DATA_DIR / _userDataURLOverride——沙盒测试里
    /// userDataURL 被重定向，候选比对按「规范位函数值」而非字面 home 判）。
    /// cwd 项与 exe 侧按标准化路径比对（防 symlink/`.`/`..` 形态漏判）。
    /// cwd 判定优先于 exeSide：仓库根 cwd 与 exe 侧链重叠时（.build/debug
    /// 场景），sudo 门仍按 cwd 拒（143/144 轮行为保持）。
    static func implicitSource(of path: String, cwd: String, exeChain: [URL],
                               canonicalPath: String) -> ImplicitSource {
        let canon = URL(fileURLWithPath: path).standardizedFileURL.path
        if canon == URL(fileURLWithPath: canonicalPath).standardizedFileURL.path {
            return .canonicalUserData
        }
        if path == cwd + "/" + (path as NSString).lastPathComponent { return .other }
        let chainSet = Set(exeChain.map { $0.standardizedFileURL.path })
        if chainSet.contains(URL(fileURLWithPath: path).deletingLastPathComponent()
            .standardizedFileURL.path) { return .exeSide }
        return .other
    }



    /// stderr 直写（124 轮体检 P2 修）：doctor --json 的 stdout 是机器契约
    /// （single-verdict，README 安全模型），Config.load 的提示行此前混进
    /// stdout 使 jq 直接解析失败。人话提示一律走 stderr。
    static func noteToStderr(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    /// 用户级 catalog 与随包数据的陈旧比对（见 load 内注释）。返回人话提示；
    /// 无遮蔽/不可比返回 nil。
    static func staleCatalogNotice(loadedPath: String) -> String? {
        let userDataConfig = Self.userDataURL.appendingPathComponent("config.json").path
        guard loadedPath == userDataConfig else { return nil }
        var bundledPath: String?
        for dir in exeSideChain() {
            let p = dir.appendingPathComponent("config.json").path
            if FileManager.default.fileExists(atPath: p) { bundledPath = p; break }
        }
        guard let bundledPath, bundledPath != loadedPath,
              let bData = try? Data(contentsOf: URL(fileURLWithPath: bundledPath)),
              let bCfg = try? Config(data: bData, origin: bundledPath),
              let lData = try? Data(contentsOf: URL(fileURLWithPath: loadedPath)),
              let lCfg = try? Config(data: lData, origin: loadedPath),
              bCfg.versions.count > lCfg.versions.count
        else { return nil }
        return "数据目录补丁库（\(lCfg.versions.count) 构建）旧于随包版本（\(bCfg.versions.count) 构建）——"
            + "运行 `wxkeep update-data` 刷新（微信升级后的新构建支持可能已在随包数据里）"
    }

    /// 合并本地定位条目：同构建→同 identifier+binary 目标按 (arch, addr) 去重追加；
    /// 新构建→整条插入。146 轮 D-3：去重键统一小写——addr 的大小写形态
    ///（"1A2B" vs "1a2b"，locate 工具间输出惯例不同）此前视为两个位点，
    /// 同址双条目让 patch 的 overlappingEntries 恒拒（该构建永远打不上）。
    mutating func merge(local: Config) {
        for lver in local.versions {
            if let idx = versions.firstIndex(where: { $0.version == lver.version }) {
                for lt in lver.targets {
                    let key = "\(lt.identifier)|\(lt.binary ?? "Contents/MacOS/WeChat")"
                    if let tidx = versions[idx].targets.firstIndex(
                        where: { "\($0.identifier)|\($0.binary ?? "Contents/MacOS/WeChat")" == key }) {
                        let existing = Set(versions[idx].targets[tidx].entries.map {
                            "\($0.arch.rawValue)|\($0.addr ?? "")".lowercased()
                        })
                        versions[idx].targets[tidx].entries += lt.entries.filter {
                            !existing.contains("\($0.arch.rawValue)|\($0.addr ?? "")".lowercased())
                        }
                    } else {
                        versions[idx].targets.append(lt)
                    }
                }
            } else {
                versions.append(lver)
            }
        }
    }

    /// 用户级数据目录（wxkeep update-data 的安装位；测试可注入）。
    /// 家目录锚 RealUser：sudo 补丁/装数据时落在真实用户家（journal/
    /// 备份/OTA 与普通用户 doctor 同域），不跟 euid 漂到 /var/root。
    static var userDataURL: URL {
        if let override = _userDataURLOverride { return override }
        #if DEBUG
        // L16 非合作崩溃缝（V7-DEPTH D20/R20）的隔离钥匙：子进程真跑 CLI 时
        // 把 journal/备份导向沙盒目录，不污染真实用户数据位。DEBUG-only +
        // 未设环境变量时零行为差（与 Patcher.debugWriteFailureAt 同款纪律）。
        if let dir = ProcessInfo.processInfo.environment["WXKEEP_DATA_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        #endif
        return RealUser.homeURL()
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent("wxkeep")
    }
    nonisolated(unsafe) static var _userDataURLOverride: URL?   // 仅测试注入（Swift 并发门）

    /// userData 目录的就位保证（143 轮六面深审 A-1/A-4）：全新机器首跑
    /// `patch`/`restore` 在 journal 落盘即死（`Data.write(.atomic)` 对缺失
    /// 父目录抛 Cocoa 病句「The folder "patch.journal.json" doesn't exist」
    /// ——update-data/recover 先跑过的机器全被掩盖）。所有 userData 写事务
    /// 入口（journal/audit/backup）统一先走此门；sudo 首命令造目录随即
    /// chownToRealUser（RuntimeConfig 142 P1 同规——root 属主目录会让此后
    /// 所有非 sudo 用户态写入 EACCES）。
    static func ensureUserDataDir(_ dir: URL? = nil) throws {
        let target = dir ?? userDataURL
        let preExisting = FileManager.default.fileExists(atPath: target.path)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        // 149 轮（lane2 P1）：递归 chown 收域——saveStore 把显式 --keys 路径
        // 的父目录传进来（DbKeys.saveStore），sudo 下 `--keys /tmp/x.json`
        // 曾把整棵 /tmp chown 给用户（~/db.json → 整个家目录；命令行符号
        // 链接默认跟随，/tmp → /private/tmp）。只碰两类目录：① 本次新建
        // （我们造的链，归还安全）；② userData 规范位子树内的既有目录
        // （142/148 卫生语义）。域外既有目录不动（所有权是文件系统既有
        // 事实，工具无权改写）。
        // 150 轮 P3：前缀比较补路径边界——裸 hasPrefix 会把兄弟目录
        //（userData=…/wxkeep 时，…/wxkeepnote/…）判成「域内」对既有目录树
        // chown -R（恰好违反上面自己写的「域外既有目录不动」不变量）。
        // 归一化后按「相等或带分隔符前缀」判定。
        if chownDomainCovers(target.path, userDataPath: userDataURL.path,
                             preExisting: preExisting) {
            RealUser.chownToRealUser(target)
        }
    }

    /// chown 收域判定（150 轮抽出门便测，对齐 sudoCwdRefusal 先例）：
    /// ① 本次新建（我们造的链，归还安全）；② userData 规范位子树内的
    /// 既有目录。域外既有目录不动（所有权是文件系统既有事实）。边界按
    /// 「相等或带分隔符前缀」——裸 hasPrefix 会把兄弟目录判成域内。
    static func chownDomainCovers(_ targetPath: String, userDataPath: String,
                                  preExisting: Bool) -> Bool {
        if !preExisting { return true }
        let t = URL(fileURLWithPath: targetPath).standardizedFileURL.path
        let u = URL(fileURLWithPath: userDataPath).standardizedFileURL.path
        return t == u || t.hasPrefix(u + "/")
    }

    /// sudo-cwd 拒载的纯判定（144 轮抽出门便测）：仅当「未显式指定 + root +
    /// 命中的恰是字面 cwd 候选文件」时拒——userData/exe 侧候选不在此列
    ///（它们有 Ed25519 清单门护航）。fileName 参数化：Signatures.load 的
    /// 同型门（144 续）复用本判定，防两处漂移。146 轮：load 主链改按
    /// implicitSource 分类判（含 cwd 祖先形态），本判定保留为字面 cwd 的
    /// 单点位纯函数（测试锚 + 分类判定的 cwd 特例同源）。
    static func sudoCwdRefusal(configPath: String, cwd: String,
                               explicit: String? = nil, euid: UInt32 = geteuid(),
                               fileName: String = "config.json") -> Bool {
        explicit == nil && euid == 0 && configPath == cwd + "/" + fileName
    }

    /// 隐式 config 的定位目录（doctor/manifest 用于在同一目录校验 manifest）。
    /// 候选顺序必须与 `load` 保持一致（含 userDataURL——update-data 的安装位），
    /// 否则 doctor 会去校验另一个目录的清单：装入用户目录的数据被篡改也检不出。
    static func locatedDirectory() -> URL? {
        var candidates = [FileManager.default.currentDirectoryPath + "/config.json"]
        candidates.append(Self.userDataURL.appendingPathComponent("config.json").path)
        candidates.append(contentsOf: exeSideChain().map { $0.appendingPathComponent("config.json").path })
        guard let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            return nil
        }
        return URL(fileURLWithPath: path).deletingLastPathComponent()
    }

    init(versions: [VersionEntry]) { self.versions = versions }

    init(data: Data, origin: String) throws {
        let decoder = JSONDecoder()
        do { versions = try decoder.decode([VersionEntry].self, from: data) }
        catch { throw LoadError.malformed("\(error.localizedDescription) (\(origin))") }
        try validate()
    }

    /// Fail fast on bad hex / ambiguous modes so Patcher never sees garbage.
    private func validate() throws {
        for v in versions {
            for t in v.targets {
                // binary 必须是 bundle 内相对路径（135 轮体检 P3-5）：
                // `sudo wxkeep patch` 以 root 按 binary 字段定点写——主 catalog
                // 有 Ed25519 清单守护，但 config.local.json 是无签名输入，
                // 植入 `../` 逃逸或绝对路径可把 root 定点写引出 bundle。
                // 精编数据全为 "Contents/…" 形态，此门零误伤。
                if let binary = t.binary {
                    if binary.hasPrefix("/") || binary.components(separatedBy: "/").contains("..") {
                        throw LoadError.malformed(
                            "build \(v.version) target \(t.identifier): binary must be a "
                            + "bundle-relative path without escapes, got \"\(binary)\"")
                    }
                }
                for e in t.entries {
                    if e.addr == nil && e.recipe == nil {
                        throw LoadError.malformed(
                            "build \(v.version) target \(t.identifier): entry needs addr or recipe")
                    }
                    if e.addr != nil && e.recipe != nil {
                        throw LoadError.malformed(
                            "build \(v.version) target \(t.identifier): addr and recipe are mutually exclusive")
                    }
                    if let addr = e.addr, UInt64(addr, radix: 16) == nil {
                        throw LoadError.malformed(
                            "build \(v.version) target \(t.identifier): bad hex addr \"\(addr)\"")
                    }
                    // 空 asm 此前经 Data(hex:"")==空 Data 过门 → prefix(0)
                    // 恒等 → 条目永远 alreadyPatched（静默 no-op 假成功）。
                    if e.asm.isEmpty || Data(hex: e.asm) == nil {
                        throw LoadError.malformed(
                            "build \(v.version) target \(t.identifier): bad hex asm \"\(e.asm)\"")
                    }
                    for variant in e.expected?.values ?? [] {
                        if ExpectedPattern(spec: variant) == nil {
                            throw LoadError.malformed(
                                "build \(v.version) target \(t.identifier): bad expected \"\(variant)\" "
                                + "(hex, `?` wildcard nibbles, optional :maskHEX suffix)")
                        }
                    }
                    // 写入跨度不得超出溯源跨度：expected 门只校验 expected 长度的
                    // 前缀，asm 超过所有 expected 变体的字节数 = 覆盖无出处的尾部
                    // 字节，restore 无法回补（安全不变量，宁拒载不暗写）。
                    if let expected = e.expected {
                        let asmLen = Data(hex: e.asm)?.count ?? 0
                        let provenance = expected.values
                            .compactMap { ExpectedPattern(spec: $0)?.byteCount }.max() ?? 0
                        if asmLen > provenance {
                            throw LoadError.malformed(
                                "build \(v.version) target \(t.identifier): asm span (\(asmLen)B) "
                                + "exceeds expected provenance (\(provenance)B) — the write would "
                                + "touch bytes the catalog cannot restore")
                        }
                    }
                }
            }
        }
    }

    // MARK: - Queries

    func entry(build: String) -> VersionEntry? {
        versions.first { $0.version == build }
    }
}

// MARK: - Hex helpers

extension Data {
    /// Uppercase-hex string → bytes. Nil on odd length or non-hex characters.
    init?(hex: String) {
        let chars = Array(hex.unicodeScalars)
        guard chars.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(chars.count / 2)
        var index = 0
        while index < chars.count {
            guard let hi = chars[index].hexValue, let lo = chars[index + 1].hexValue else { return nil }
            bytes.append(UInt8(hi << 4 | lo))
            index += 2
        }
        self = Data(bytes)
    }

    var hexUppercase: String {
        map { String(format: "%02X", $0) }.joined()
    }
}

extension Unicode.Scalar {
    var hexValue: Int? {
        switch self {
        case "0"..."9": return Int(value - Unicode.Scalar("0").value)
        case "a"..."f": return Int(value - Unicode.Scalar("a").value + 10)
        case "A"..."F": return Int(value - Unicode.Scalar("A").value + 10)
        default: return nil
        }
    }
}
