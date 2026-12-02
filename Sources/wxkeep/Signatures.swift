import Foundation

/// signatures.json — the SSOT for locator recipes (methodology as data).
/// Precise-VA entries in config.json remain the curated representation; these
/// recipes adapt to uncatalogued builds on day 0, and every derived address
/// still passes the Patcher's expected-byte gate before anything is written.
struct Signatures: Codable {
    struct RecipeSpec: Codable {
        let arch: Config.Arch
        let anchor: String
        let derive: String
        var confirm: String?
        /// Expected pristine bytes at the derived site (the WHAT to the recipe's WHERE).
        let expected: String
        let asm: String
        var binary: String?
        /// Optional behavioral-verification data (mini-loader route).
        var verify: Verifier.VerifySpec?
        /// 按构建绑定的 verify spec 变体：stubs/zero_regions 是绝对 VA，逐
        /// 构建漂移——legacy `verify` 只覆盖 270099 族，其余构建各自派生
        /// （gen_verify_spec*.py 从 thin 切片反解）。选中规则：本构建命中
        /// 变体优先；未命中回落 `verify`（不适用镜像由 worker 形态门
        /// exit 4 优雅跳过，语义不变）。旧 CLI 忽略未知 JSON 键，新字段
        /// 不破坏 update-data 的向后兼容。
        var verifyVariants: [VerifyVariant]?

        enum CodingKeys: String, CodingKey {
            case arch, anchor, derive, confirm, expected, asm, binary
            case verify, verifyVariants = "verify_variants"
        }

        /// 谓词变体只做选址：stubs/probes 的解码与校验复用 VerifySpec。
        struct VerifyVariant: Codable {
            /// 适用构建号（点分营销线无构建号，变体一律按构建号绑定）。
            let builds: [String]
            let stubs: [String: String]
            let zeroRegions: [[String]]
            let probes: [[String]]

            enum CodingKeys: String, CodingKey {
                case builds, stubs, probes
                case zeroRegions = "zero_regions"
            }
        }

        /// 行为验证 spec 的按构建选择：变体命中优先，回落 legacy `verify`。
        func verifySpec(for build: String) -> Verifier.VerifySpec? {
            if let hit = verifyVariants?.first(where: { $0.builds.contains(build) }) {
                return Verifier.VerifySpec(
                    stubs: hit.stubs, zeroRegions: hit.zeroRegions, probes: hit.probes)
            }
            return verify
        }
    }

    var recipes: [String: RecipeSpec]

    enum LoadError: Error, CustomStringConvertible {
        /// 145 轮：payload 化——隐式候选链落空带搜索清单，显式路径不存在
        /// 带路径（此前后者折进 malformed 产出「malformed: not found」病句）。
        case notFound(searched: [String])
        case malformed(String)
        /// 144 续：sudo-cwd 误伤修正的同型面——文件没坏却被冠 malformed
        /// 会把用户引向重建数据的错误方向，独立成案并给处方。
        case refusedSudoCwd(String)
        /// 145 轮 P2：userData 安装位清单缺失（update-data 四件套必同装，
        /// 合法 legacy 态不存在）。
        case manifestMissing(String)
        /// 146 轮 P0：隐式候选非正当位置且无清单（RELEASE 恒拒）。
        case untrustedImplicit(String)

        var description: String {
            switch self {
            case .notFound(let searched):
                if searched.count == 1 {
                    return "signatures.json not found at explicit path: \(searched[0]). "
                        + "核对路径拼写后重试（显式指定不会回落候选链）。"
                }
                return "signatures.json not found (searched: \(searched.joined(separator: ", "))). "
                    + "Run `wxkeep update-data` to install the signed recipe catalog (config/signatures/manifest 三件套同装)."
            case .manifestMissing(let path): return "userData 数据目录的发布清单缺失（manifest.json/manifest.sig 被删或未装）: \(path)。"
                + "该位置的 signatures 必须有 Ed25519 清单护航——运行 `wxkeep update-data` 重装签名数据包后重试。"
            case .malformed(let d): return "signatures.json malformed: \(d)"
            case .refusedSudoCwd(let path): return "sudo 下拒绝隐式使用工作目录的 signatures.json（信任域原因）：\(path)。"
                + "加 `--signatures <path>` 显式指定后重试；从 ~ 等非数据目录 cwd 跑则不会命中本门。"
            case .untrustedImplicit(let path): return "隐式发现的 signatures.json 缺少签名清单，且不在正当位置（userData 安装位 / 可执行文件随包目录）：\(path)。"
                + "工作目录里的未签名配方可驱动定点写——拒绝装载。运行 `wxkeep update-data` 安装签名数据包，"
                + "或加 `--signatures <path>` 显式指定后重试。"
            }
        }
    }

    /// 搜索序与 Config.load 同构：显式 > cwd > **update-data 安装位（用户级
    /// 数据目录）** > 可执行文件向上 8 级。安装位不可漏：update-data 会把
    /// signatures.json 装到那里，漏掉它 OTA 下发的配方与 verify 规格就永远
    /// 不被消费——brew 随包 signatures 冻结在安装时刻，用户会拿到「新
    /// catalog + 旧配方/旧 verify spec」的混代数据（verify spec 的 stubs/
    /// zero 区按构建漂移，旧 spec 在新镜像上必错）。
    static func searchOrder(explicit: String?, cwd: String, exePath: String) -> [String] {
        var candidates: [String] = []
        if let explicit { candidates.append(explicit) }
        candidates.append(cwd + "/signatures.json")
        candidates.append(Config.userDataURL.appendingPathComponent("signatures.json").path)
        let exeDir = URL(fileURLWithPath: exePath).deletingLastPathComponent()
        var dir = exeDir
        for _ in 0..<8 {
            candidates.append(dir.appendingPathComponent("signatures.json").path)
            dir.deleteLastPathComponent()
        }
        return candidates
    }

    static func load(explicit: String?, cwd: String = FileManager.default.currentDirectoryPath,
                     euid: UInt32 = geteuid(), exeChain: [URL]? = nil) throws -> Signatures {
        let exePath = ExecutablePath.current()
        let explicitPath = explicit.map { ($0 as NSString).expandingTildeInPath }
        // 显式路径必须真实存在（108 轮修，与 Config.load 同规）：拼错的
        // --signatures 静默回落候选链 = verify/locate 拿旧份/别份 spec 静默
        // 跑（旧 spec 在新镜像上必错——见 searchOrder 注释）而无任何提示。
        // 145 轮 P3：此前折进 malformed 产出「malformed: not found…」自相
        // 矛盾病句——独立 notFound(searched:) 与 Config.load 同构。
        if let explicitPath, !FileManager.default.fileExists(atPath: explicitPath) {
            throw LoadError.notFound(searched: [explicitPath])
        }
        let candidates = searchOrder(explicit: explicitPath, cwd: cwd, exePath: exePath)
        guard let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            throw LoadError.notFound(searched: candidates)
        }
        // 位置分类（与 Config.load 同规，146 P0 信任规则基准）。
        let source = Config.implicitSource(
            of: path, cwd: cwd, exeChain: exeChain ?? Config.exeSideChain(exePath: exePath),
            canonicalPath: Config.userDataURL.appendingPathComponent("signatures.json").path)
        // 供应链门（sudo 面，与 Config.load 同规）：root 语境下隐式候选只
        // 允许正当位置（userData 规范位 / exe 侧链）；cwd 与 cwd 祖先等可写
        // 目录一概拒载（146 P0 A-1 同门）。144 续的字面 cwd 判定由分类吸收。
        if explicit == nil, euid == 0, source == .other {
            throw LoadError.refusedSudoCwd(path)
        }
        // 供应链门（与 Config.load 同语义）：隐式发现的 signatures 做发布
        // 清单校验（manifest 同时守护 config+signatures）；显式 --signatures
        // 是用户自己的选择，不做门。141 轮 P1-2：verifyCollecting 免竞窗——
        // 哈希与解码用同一份内存字节（验盘上 A、再读换身 B 的毫秒窗关死）。
        var verifiedBytes: Data?
        if explicit == nil {
            switch Manifest.verifyCollecting(directory: URL(fileURLWithPath: path).deletingLastPathComponent()) {
            case .legacy:
                // 146 轮 P0：合法的无清单 legacy 态只剩 DEBUG dev-copy——
                // userData 硬拒（145 已立）+ 其余位置 RELEASE 拒载（cwd/
                // cwd 祖先可写目录），brew 随包四件套自带 manifest 不受影响。
                // 124 轮同型漏网（D-7）：提示走 stderr 不走 stdout。
                if source == .canonicalUserData {
                    throw LoadError.manifestMissing(path)
                }
                guard Config.allowImplicitLegacyWithoutManifest else {
                    throw LoadError.untrustedImplicit(path)
                }
                Config.noteToStderr("note: no signed manifest next to \(path) — pre-v0.1.3 data or dev copy (DEBUG)")
            case .invalid(let reason):
                throw LoadError.malformed("manifest check FAILED for \(path): \(reason). "
                    + "Refusing to load data that does not match its signed manifest.")
            case .verified(let files):
                verifiedBytes = files["signatures.json"]
            }
        }
        do {
            let signatures = try JSONDecoder().decode(
                Signatures.self,
                from: verifiedBytes ?? Data(contentsOf: URL(fileURLWithPath: path)))
            // 与 Config.validate 同规：asm/expected 坏 hex 不许进入补丁链路。
            // auto-locate 合成的条目绕过 Config 的校验直达 Patcher，坏数据
            // 会让 buildPlans 的 Data(hex:) 强解包 trap 而非报干净错误。
            for (name, spec) in signatures.recipes {
                // binary bundle 逃逸门（145 轮 P2，135 轮 Config.validate 同型门
                // 的漏网点）：auto-locate 合成条目绕过 Config.validate 直达
                // Patcher——显式 --signatures（无清单门）植入 `../` 逃逸可把
                // root 定点写引出 bundle，Backup.make 还会把该文件拷进用户
                // 可见 backups（信息外泄原语）。精编数据全为 "Contents/…"。
                if let binary = spec.binary,
                   binary.hasPrefix("/") || binary.components(separatedBy: "/").contains("..") {
                    throw LoadError.malformed(
                        "recipe \(name): binary must be a bundle-relative path without "
                        + "escapes, got \"\(binary)\" (\(path))")
                }
                // 空 asm 半边（124 轮体检 P2）：Data(hex:"")==空 Data 非nil，
                // 空配面过门 → buildPlans 的 current.prefix(0)==空 恒真 → 条目
                // 永远假报 alreadyPatched（静默 no-op 假成功）。Config 路径同款
                // 洞已修（Config.validate isEmpty 门），本路径对齐。
                if spec.asm.isEmpty || Data(hex: spec.asm) == nil {
                    throw LoadError.malformed("recipe \(name): bad hex asm \"\(spec.asm)\" (\(path))")
                }
                guard let pattern = ExpectedPattern(spec: spec.expected) else {
                    throw LoadError.malformed("recipe \(name): bad expected \"\(spec.expected)\" (\(path))")
                }
                // 与 Config.validate 的「asm 跨度 ≤ expected 可复原面」同规：
                // auto-locate 合成条目绕过 Config 校验直达 Patcher——asm 比每
                // 个 expected 变体都长 = 写得进.restore 不回（不可复原写入面）。
                if let asmBytes = Data(hex: spec.asm), asmBytes.count > pattern.byteCount {
                    throw LoadError.malformed(
                        "recipe \(name): asm (\(asmBytes.count)B) longer than every expected variant "
                        + "(\(pattern.byteCount)B) — write would touch unrestorable bytes (\(path))")
                }
            }
            return signatures
        } catch let e as LoadError {
            throw e
        } catch {
            throw LoadError.malformed("\(error.localizedDescription) (\(path))")
        }
    }
}
