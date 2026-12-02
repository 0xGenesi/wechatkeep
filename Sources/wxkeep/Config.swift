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
            }
        }
    }

    // MARK: - Loading

    /// Local-first resolution: explicit flag > ./config.json > next to the
    /// executable (resolving symlinks — brew's /usr/local/bin/wxkeep points
    /// into the Cellar) > walk up from it (max 8 levels).
    static func load(explicit: String?, cwd: String = FileManager.default.currentDirectoryPath,
                     localOverride: URL? = nil) throws -> Config {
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
        candidates.append(cwd + "/config.json")
        // update-data 的安装位（用户级、免 sudo）：优先于随包分发 的旧数据
        candidates.append(Self.userDataURL.appendingPathComponent("config.json").path)
        // Resolve the executable's symlink: brew's /usr/local/bin/wxkeep →
        // ../Cellar/wxkeep/<ver>/bin/wxkeep, where config.json is staged.
        let exePath = URL(fileURLWithPath: CommandLine.arguments[0],
                          relativeTo: nil).resolvingSymlinksInPath().path
        let exeDir = URL(fileURLWithPath: exePath).deletingLastPathComponent()
        var dir = exeDir
        for _ in 0..<8 {
            candidates.append(dir.appendingPathComponent("config.json").path)
            dir.deleteLastPathComponent()
        }
        guard let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            throw LoadError.notFound(searched: candidates)
        }
        // 供应链门（sudo 面）：root 语境下隐式命中 **字面 cwd 候选** 的
        // config = 特权写的字节与 expected 基准可被工作目录内容供给——恰是
        // Ed25519 清单要防的攻击面。root 下要求显式 --config（清单校验仍按
        // 显式规则走）。144 轮修正：判定从「前缀匹配」收窄到「字面 cwd 候选」
        // ——用户从 ~ 跑 sudo 时，update-data 装到 userData 的正规 config
        //（~/Library/Application Support/wxkeep/）路径同样带 ~ 前缀，前缀
        // 匹配把它误杀（该 config 有 manifest 护航且由 update-data 安装，
        // 是正当信任域；下一行的清单门对它照常生效）。
        if explicit == nil, geteuid() == 0,
           sudoCwdRefusal(configPath: path, cwd: cwd) {
            throw LoadError.refusedSudoCwd(path)
        }

        // 供应链门：隐式发现的 config（非用户显式指定）做发布清单校验。
        // 清单缺失 = 旧分发（提示但不阻塞）；清单存在且校验不过 = 数据被改动，拒载。
        // 141 轮 P1-2：verifyCollecting 免竞窗——哈希与解码同一份内存字节
        //（「验盘上 A、再读换身 B」的毫秒窗换文件攻击面关死，Signatures/
        // UpdateData 同轮改道）。
        var verifiedData: Data?
        if explicit == nil {
            let dir = URL(fileURLWithPath: path).deletingLastPathComponent()
            switch Manifest.verifyCollecting(directory: dir) {
            case .legacy:
                // 145 轮 P2：userData 安装位不存在合法 legacy 态——update-data
                // 四件套必同装 manifest，清单缺失即「验前删签」（用户可写目录
                // rm 两件即绕过 Ed25519 硬门）。exe 侧（Cellar root 属主）保留
                // 旧分发提示不阻塞。
                if path.hasPrefix(Config.userDataURL.path) {
                    throw LoadError.manifestMissing(path)
                }
                noteToStderr("note: no signed manifest next to \(path) — pre-v0.1.3 data or dev copy")
            case .invalid(let reason):
                throw LoadError.malformed("manifest check FAILED for \(path): \(reason). "
                    + "Refusing to load data that does not match its signed manifest.")
            case .verified(let files):
                verifiedData = files["config.json"]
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

    /// 本地定位条目（locate --append 产物）：与签名目录分文件、不走清单门——
        // 它们派生自用户自己的二进制，expected 门在 patch 时仍然校验真实字节。
        // 本地定位文件固定在用户级数据目录：brew（Cellar root 目录）用户也可写
        let localURL = localOverride ?? Self.userDataURL.appendingPathComponent("config.local.json")
        if FileManager.default.fileExists(atPath: localURL.path) {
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
        return config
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
        let exePath = URL(fileURLWithPath: CommandLine.arguments[0],
                          relativeTo: nil).resolvingSymlinksInPath().path
        var dir = URL(fileURLWithPath: exePath).deletingLastPathComponent()
        var bundledPath: String?
        for _ in 0..<8 {
            let p = dir.appendingPathComponent("config.json").path
            if FileManager.default.fileExists(atPath: p) { bundledPath = p; break }
            dir.deleteLastPathComponent()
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
    /// 新构建→整条插入。
    mutating func merge(local: Config) {
        for lver in local.versions {
            if let idx = versions.firstIndex(where: { $0.version == lver.version }) {
                for lt in lver.targets {
                    let key = "\(lt.identifier)|\(lt.binary ?? "Contents/MacOS/WeChat")"
                    if let tidx = versions[idx].targets.firstIndex(
                        where: { "\($0.identifier)|\($0.binary ?? "Contents/MacOS/WeChat")" == key }) {
                        let existing = Set(versions[idx].targets[tidx].entries.map {
                            "\($0.arch.rawValue)|\($0.addr ?? "")"
                        })
                        versions[idx].targets[tidx].entries += lt.entries.filter {
                            !existing.contains("\($0.arch.rawValue)|\($0.addr ?? "")")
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
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        RealUser.chownToRealUser(target)
    }

    /// sudo-cwd 拒载的纯判定（144 轮抽出门便测）：仅当「未显式指定 + root +
    /// 命中的恰是字面 cwd 候选文件」时拒——userData/exe 侧候选不在此列
    ///（它们有 Ed25519 清单门护航）。fileName 参数化：Signatures.load 的
    /// 同型门（144 续）复用本判定，防两处漂移。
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
        let exePath = URL(fileURLWithPath: CommandLine.arguments[0],
                          relativeTo: nil).resolvingSymlinksInPath().path
        var dir = URL(fileURLWithPath: exePath).deletingLastPathComponent()
        for _ in 0..<8 {
            candidates.append(dir.appendingPathComponent("config.json").path)
            dir.deleteLastPathComponent()
        }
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
