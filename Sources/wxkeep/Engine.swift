import Foundation

/// Orchestrates one patch/restore run over an app bundle: catalog lookup,
/// variant-based target selection, per-binary grouping, backup, patching.
///
/// The CLI layer invokes Resigner afterwards for anything that wrote bytes.
enum Engine {
    enum EngineError: Error, CustomStringConvertible {
        case unsupportedBuild(String, known: Int)
        case variantUnavailable(String)
        /// 143 轮：--only 全未命中此前复用 variantUnavailable，把整句嵌进
        /// 「variant \`…\`」模板产出病句——独立成案并给可用目标处方。
        case onlyNoMatch(requested: [String], available: [String])
        case restoreUnavailable(String)
        case variantDeprecated(String)
        case foreignVariantPatched(target: String, sites: [String])

        var description: String {
            switch self {
            case .unsupportedBuild(let build, let known):
                "构建 \(build) 不在补丁目录（本地共 \(known) 个构建）。依次尝试："
                + "1) `wxkeep update-data` 拉取最新补丁数据（新构建 day-0 生效）；"
                + "2) 仍不支持时 `wxkeep locate` 自动定位（新签名代需等待适配）。"
            case .variantUnavailable(let variant):
                // 143 轮 B-P2-4：同族错误（unsupportedBuild）有三条处方，这里
                // 此前只报事实不给下一步——270152 等 x64-only 无 keeptip 条目
                // 的构建上用户会被卡住。处方按变体给方向。
                "此构建无 `\(variant)` 精编条目——`wxkeep patch --variant silent` 是全构建"
                + "通用的防撤回变体（本错误常见于 x64-only 无 keeptip 条目的构建）；"
                + "`wxkeep doctor` 可看本构建可用面。"
            case .onlyNoMatch(let requested, let available):
                "--only 未命中任何目标（\(requested.joined(separator: ", "))）。"
                + "本构建可用: \(available.joined(separator: ", "))。"
                + "核对拼写，或去掉 --only 全量打。"
            case .restoreUnavailable(let detail):
                "cannot restore: \(detail). Reinstall WeChat from the official dmg, or use a backup file."
            case .variantDeprecated(let variant):
                "variant `\(variant)` is deprecated: experiments proved it cannot preserve messages, "
                + "and its final revision crashes WeChat. Run `wxkeep restore` (sudo as needed for install location) to clean any "
                + "leftover bytes, then use `--variant keeptip`."
            case .foreignVariantPatched(let target, let sites):
                "deprecated target `\(target)` still has patched bytes at: "
                + "\(sites.joined(separator: ", ")). Run `wxkeep restore` (sudo as needed for install location) first, then re-run this command."
            }
        }
    }

    struct RunSummary {
        var lines: [String] = []
        var wroteAnything = false
        /// Bundle-relative paths of binaries whose bytes changed (for resign).
        var patchedBinaries: [String] = []
        /// 本事务实际写入位点的审计账目（125 轮 V5 深度轮）——CLI 收口时并入
        /// wxkeep.audit.json（PatchAudit.mergedRecord）。alreadyPatched 位点
        /// 不入账（无写入），故 `--only`/部分重跑必须走合并语义（126 轮 B6：
        /// 覆盖式写账曾把早前已打位点挤出账本 = 离线复算假红）。
        var auditSites: [PatchAudit.Site] = []
        /// 本事务**还原**（撤回到 pristine）的位点——变体切换 undo 臂与
        /// restore 路径产生；账本合并时按 (binary,arch,va) 键删除（126 轮）。
        var restoredSites: [PatchAudit.Site] = []
    }

    /// 部分写入后失败的标记错误（123 轮体检 P1 修）：本 run 已写过字节
    ///（跨 binary 的「A 已写→B Phase-1 PatchError」打破 111 轮「PatchError
    /// 全是写前」假设；恢复重签失败时盘上就是「字节已改+陈旧签名」必崩态）
    /// ——journal 必须保留给 doctor 的 interrupted 判读，故 `isPreWriteFailure`
    /// 对本包装恒 false。description 透传底层错误，CLI 输出不变。
    ///
    /// `summary`（135 轮体检 P1 修）：失败瞬间的 RunSummary 快照——
    /// auditSink 逐条交付后「已写成的位点」账目在此。此前 CLI 的失败路径
    /// 从 `summaryOrNil` 取账，但 `summaryOrNil = try Engine.patch(…)` 抛错
    /// 时赋值不发生，catch 里恒 nil——125/126 轮宣称的「失败路径账目保全」
    /// 实为死代码（字节在盘、audit 无记录 → 离线复算假红）。包装携带
    /// summary 后两本账（journal 记中断、audit 记已写）在失败路径也齐。
    struct PartialWriteFailure: Error, CustomStringConvertible {
        let underlying: Error
        let summary: RunSummary
        var description: String { "\(underlying)" }
    }

    /// 备份段（写前）失败：目标字节零写入。145 轮 P2——runtime install 路径
    /// 自 143 轮起就在自家 catch 里收口 journal（备份段=写前，注释明言），
    /// catalog patch/restore 路径的 Backup.make 抛错却落进 isPreWriteFailure
    /// 的 false → journal 永久残留 → doctor 按「中断事故」开重跑处方，而
    /// 引擎从未获得写入机会（备份失败恰是常见态：EACCES/ENOSPC）。包装后
    /// CLI 单点判别即可与 runtime 路径同语义。
    struct BackupSegmentFailure: Error, CustomStringConvertible {
        let underlying: Error
        var description: String {
            "备份创建失败（未写入任何目标字节，可直接重试）：\(underlying.localizedDescription)。"
        }
    }

    /// 配方名 → catalog target identifier。现役配方全为 revoke*（signatures.json
    /// 的 SSOT），但 locate_update_x64 等工具产出的 update* 配方一旦并入
    /// signatures.json，硬编码 "revoke" 会把它们错标成变体域目标（silent 才应用、
    /// keeptip 漏打）——按名字前缀归类，未知前缀保守归 revoke（现状行为）。
    static func identifier(forRecipeName name: String) -> String {
        let lower = name.lowercased()
        if lower.hasPrefix("update") { return "update" }
        if lower.hasPrefix("multiinstance") { return "multiInstance" }
        return "revoke"
    }

    /// Auto-locate fallback: when the installed build is not in the catalog,
    /// run every signature recipe against the real binaries and synthesize a
    /// version entry on the fly. Derived addresses still pass the expected
    /// gate — a recipe picks WHERE, the gate decides WHETHER.
    static func autoLocatedEntry(app: URL, signatures: Signatures) -> Config.VersionEntry? {
        var targetsByBinary: [String: [Config.Target]] = [:]
        guard let build = try? WeChatApp.buildNumber(app: app) else { return nil }
        for (name, spec) in signatures.recipes.sorted(by: { $0.key < $1.key }) {
            let relative = spec.binary ?? "Contents/MacOS/WeChat"
            let binary = WeChatApp.binaryURL(app: app, relative: relative)
            guard FileManager.default.fileExists(atPath: binary.path) else { continue }
            // Recipe(anchor:derive:confirm:) 不抛错（抛错的是 dict 变体）——直接构造
            let recipe = RecipeEngine.Recipe(
                anchor: spec.anchor, derive: spec.derive,
                confirm: spec.confirm.map { $0.split(separator: ";").map(String.init) } ?? [])
            guard let image = try? MachImage(file: binary, arch: spec.arch),
                  let va = try? RecipeEngine.resolve(recipe: recipe, image: image, arch: spec.arch)
            else { continue }
            let entry = Config.PatchEntry(
                arch: spec.arch, addr: String(va, radix: 16), recipe: nil,
                expected: Config.ExpectedVariants(spec.expected),
                asm: spec.asm, source: "recipe:\(name)")
            let identifier = identifier(forRecipeName: name)
            var group = targetsByBinary[relative, default: []]
            if let idx = group.firstIndex(where: { $0.identifier == identifier }) {
                group[idx].entries.append(entry)
            } else {
                group.append(Config.Target(identifier: identifier, binary: spec.binary, entries: [entry]))
            }
            targetsByBinary[relative] = group
        }
        guard !targetsByBinary.isEmpty else { return nil }
        let targets = targetsByBinary.flatMap { $0.value }
        return Config.VersionEntry(version: build, targets: targets,
                                   note: "auto-located via signature recipes")
    }

    /// locate --append 的合并核心（纯函数，便于回归测试）。
    /// 定位产物必须按 identifier+binary 分组落位：同 identifier 不同 binary 的
    /// 条目互不相干——gen0 主程序配方与 wechat.dylib 配方并存时，单键合并会把
    /// 主程序条目塞进 dylib 的 Target（或反之），expected 门就去错误的文件上
    /// 校验，patch 必然 expectedMismatch。命中 identifier+binary 双键的已有
    /// Target 则按 arch 去重追加；精编条目（无 recipe 溯源）优先不被覆盖。
    ///
    /// 溯源感知刷新（135 轮体检 P2）：已有条目本身是 locate 产物
    ///（`source` 以 `recipe:` 起头）时，**新派生胜出**——签名代更新后重跑
    /// locate 是更新的知识；旧行为按 arch 静默丢弃新条目，本地文件永远停在
    /// 陈旧地址，而 CLI 已打印「✓ site 0x<新址>」，用户被锁进
    /// expectedMismatch 死循环且无提示指向 config.local.json。返回被刷新的
    /// (arch, 旧址, 新址) 清单供 CLI 如实输出。
    @discardableResult
    static func mergeLocated(
        _ located: [(binary: String?, identifier: String, entry: Config.PatchEntry)],
        into versionEntry: inout Config.VersionEntry
    ) -> [(arch: String, oldAddr: String, newAddr: String)] {
        var groups: [String: (binary: String?, identifier: String, entries: [Config.PatchEntry])] = [:]
        for item in located {
            groups["\(item.identifier)|\(item.binary ?? "Contents/MacOS/WeChat")",
                   default: (item.binary, item.identifier, [])]
                .entries.append(item.entry)
        }
        var refreshed: [(arch: String, oldAddr: String, newAddr: String)] = []
        for (_, group) in groups.sorted(by: { $0.key < $1.key }) {
            if let idx = versionEntry.targets.firstIndex(where: {
                $0.identifier == group.identifier
                && ($0.binary ?? "Contents/MacOS/WeChat") == (group.binary ?? "Contents/MacOS/WeChat")
            }) {
                var archIdx: [Config.Arch: Int] = [:]
                for (i, e) in versionEntry.targets[idx].entries.enumerated() {
                    archIdx[e.arch] = i
                }
                for entry in group.entries {
                    if let i = archIdx[entry.arch] {
                        let existing = versionEntry.targets[idx].entries[i]
                        if existing.source?.hasPrefix("recipe:") == true {
                            if existing.addr != entry.addr {
                                refreshed.append((entry.arch.rawValue,
                                                  existing.addr ?? "-", entry.addr ?? "-"))
                            }
                            versionEntry.targets[idx].entries[i] = entry
                        }
                        // 精编条目（无 recipe 溯源）：保持不被覆盖（旧行为）
                    } else {
                        versionEntry.targets[idx].entries.append(entry)
                        archIdx[entry.arch] = versionEntry.targets[idx].entries.count - 1
                    }
                }
            } else {
                versionEntry.targets.append(Config.Target(
                    identifier: group.identifier, binary: group.binary, entries: group.entries))
            }
        }
        return refreshed
    }

    /// `--only` 逗分子集解析：修剪元素空白（"--only revoke, update" 与
    /// "--only revoke,update" 等价）——标识符按精确比对，不修剪的空白会让
    /// 过滤静默落空成 variantUnavailable。
    static func parseOnlyList(_ raw: String?) -> [String]? {
        raw?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// `--only` 的生效集合：「revoke」指代**当前变体**的防撤回域（silent→
    /// revoke、keeptip→revoke-keeptip）。纯精确匹配下 keeptip 用户照抄帮助
    /// 示例 `--only revoke,update` 会把 revoke-keeptip 静默滤掉——只剩 update
    /// 在打，用户以为有防撤回实际没有（㊷ 空白修剪同族的「意图静默落空」）。
    /// 显式全名（revoke-keeptip）与既有可用拼写行为不变；keeptip 下
    /// `--only revoke` 从 variantUnavailable 报错变为直观语义。
    static func effectiveOnlySet(_ only: [String]?, variant: String) -> Set<String>? {
        guard let only, !only.isEmpty else { return nil }
        var set = Set(only)
        if set.contains("revoke") {
            set.insert(variant == "keeptip" ? "revoke-keeptip" : "revoke")
        }
        return set
    }

    /// Selects targets for a variant: `revoke` for silent, `revoke-keeptip` for
    /// keeptip; every non-variant identifier (update, multiInstance, …) always applies.
    /// (`revoke-keeptip2` is deprecated and can no longer be selected — it is kept
    /// in the catalog solely so `restore` can unwind machines that ran the experiments.)
    static func targets(for version: Config.VersionEntry, variant: String,
                        only: [String]? = nil) throws -> [Config.Target] {
        let variantID = variant == "keeptip" ? "revoke-keeptip" : "revoke"
        var selected = [Config.Target]()
        for target in version.targets {
            if target.identifier == "revoke-keeptip2" {
                continue   // 废弃变体：永不自动应用（否则 else 分支会把它当 always-apply 目标）
            }
            if target.identifier == "revoke" || target.identifier == "revoke-keeptip" {
                if target.identifier == variantID { selected.append(target) }
            } else {
                selected.append(target)
            }
        }
        // 111 轮修（P2）：--only 作用域不含变体域时跳过变体存在性校验——
        // `--variant keeptip --only update` 在无 keeptip 条目的构建（如
        // 270152）此前必抛 variantUnavailable，尽管用户意图（只打 update）
        // 完全可满足。变体域被显式或经别名（"revoke"）选中时校验照常。
        let variantInScope: Bool
        if let effective = effectiveOnlySet(only, variant: variant) {
            variantInScope = effective.contains(variantID)
                || effective.contains("revoke")   // 别名（silent 恒映射 revoke；keeptip 见上）
        } else {
            variantInScope = true
        }
        if variantInScope {
            guard selected.contains(where: { $0.identifier == variantID }) else {
                throw EngineError.variantUnavailable(variant)
            }
        }
        return selected
    }

    /// Deprecated revoke-keeptip2 sites still holding its patched bytes,
    /// EXCLUDING sites also written by `coveredTargets` (shared writes —
    /// v1/keeptip2 both restore the prologue at 0x4bc5940 — are not leftovers).
    /// Empty result = clean.
    static func deprecatedLeftovers(
        app: URL, versionEntry: Config.VersionEntry, coveredTargets: [Config.Target]
    ) throws -> [String] {
        guard let legacy = versionEntry.targets.first(where: { $0.identifier == "revoke-keeptip2" }),
              !legacy.entries.isEmpty
        else { return [] }
        let covered = Set(coveredTargets.flatMap { target in
            target.entries.compactMap { en -> String? in
                guard let addr = en.addr?.lowercased() else { return nil }
                return "\(en.arch.rawValue):\(addr)"
            }
        })
        var leftover = [String]()
        let relative = legacy.binary ?? "Contents/MacOS/WeChat"
        let binary = WeChatApp.binaryURL(app: app, relative: relative)
        let inspections = (try? Patcher.inspect(
            binary: binary, entries: legacy.entries, identifier: legacy.identifier)) ?? []
        for i in inspections where i.state == .patched {
            let key = "\(i.arch.rawValue):\(String(i.va, radix: 16))"
            guard !covered.contains(key) else { continue }
            leftover.append("0x\(String(i.va, radix: 16))")
        }
        return leftover
    }

    /// Patches every selected target of `build` inside `app` (catalog path).
    @discardableResult
    static func patch(
        app: URL, build: String, config: Config, variant: String,
        dryRun: Bool, allowUnverified: Bool, only: [String]?
    ) throws -> RunSummary {
        guard let versionEntry = config.entry(build: build) else {
            throw EngineError.unsupportedBuild(build, known: config.versions.count)
        }
        return try patch(app: app, versionEntry: versionEntry, variant: variant,
                         dryRun: dryRun, allowUnverified: allowUnverified, only: only)
    }

    /// Core patch path — works with a catalog entry OR a recipe-synthesized one.
    @discardableResult
    static func patch(
        app: URL, versionEntry: Config.VersionEntry, variant: String,
        dryRun: Bool, allowUnverified: Bool, only: [String]?
    ) throws -> RunSummary {
        var summary = RunSummary()
        if variant == "keeptip2" {
            throw EngineError.variantDeprecated(variant)
        }
        var selected = try targets(for: versionEntry, variant: variant, only: only)

        // 遗留检测：废弃的 revoke-keeptip2 若还有补丁字节在盘上，拒绝应用并在
        // 报错里给出清理路径（而不是默默留下混合状态——今日实测的混淆根源）。
        // 例外：当前变体也覆盖的位点（v1/keeptip2 共享 0x4bc5940/0x32a0d9d——
        // 两变体在这些地址写相同字节，不算残留）。
        let leftover = try deprecatedLeftovers(app: app, versionEntry: versionEntry,
                                               coveredTargets: selected)
        if !leftover.isEmpty {
            throw EngineError.foreignVariantPatched(target: "revoke-keeptip2", sites: leftover)
        }

        // --only 先行过滤：`--only update` 不得触碰任何 revoke 变体的字节——
        // 否则下面的「变体切换还原」会把另一个变体默默撤防（过滤前跑就会如此）。
        if let effective = effectiveOnlySet(only, variant: variant) {
            // 未命中 token 点名（124 轮体检 P3）：多 token 部分命中此前静默收窄
            // （笔误 --only revoke,updat 只有单 token 全空才报错）——按当前
            // 构建 catalog 实际标识符判定后告警，不引入硬编码清单。
            // 141 轮 P3：`revoke` 别名触发的插入 token（revoke-keeptip）不进
            // unmatched——keeptip-only 目录上 `--only revoke` 恰好全量命中，
            // 原先必报一条假「未命中」。
            let aliasInserted = only == ["revoke"]
                && versionEntry.targets.contains(where: { $0.identifier == "revoke-keeptip" })
            let unmatched = effective.filter { id in
                !(aliasInserted && id == "revoke-keeptip")
                    && !versionEntry.targets.contains(where: { $0.identifier == id })
            }
            if !unmatched.isEmpty {
                print("⚠️ --only 未命中任何目标（按构建 \(versionEntry.version) 的 catalog）: "
                      + unmatched.joined(separator: ", ")
                      + "——可用: \(versionEntry.targets.map(\.identifier).joined(separator: ", "))。"
                      + "已命中的子集继续执行。")
            }
            selected = selected.filter { effective.contains($0.identifier) }
            guard !selected.isEmpty else {
                throw EngineError.onlyNoMatch(
                    requested: only ?? [],
                    available: versionEntry.targets.map(\.identifier))
            }
        }

        let grouped = Dictionary(grouping: selected, by: { $0.binary ?? "Contents/MacOS/WeChat" })
        do {
            // 变体切换：先还原另一变体的写入（幂等），再应用本变体。
            // 否则 silent 的 x64 补丁会与 keeptip 并存，静默语义覆盖 keeptip。
            // 仅当本变体目标在本次作用域内（selected 含 variantID）才还原。
            // （111 轮修：本块从 do{} 外迁入——还原的中途写失败此前穿透
            // 外层恢复重签 catch（不在其 try 范围），且 undo 丢弃使其内部
            // 记账不可达；partialWrite 把部分写事实保守记进本 run 的 summary。）
            let variantID = variant == "keeptip" ? "revoke-keeptip" : "revoke"
            let otherID = variant == "silent" ? "revoke-keeptip" : "revoke"
            if selected.contains(where: { $0.identifier == variantID }),
               let other = versionEntry.targets.first(where: { $0.identifier == otherID }),
               !other.entries.isEmpty, !dryRun {
                var undo = RunSummary()
                do {
                    undo = try restoreTargets(
                        app: app, targets: [other], dryRun: false,
                        partialWrite: { relative in
                            summary.wroteAnything = true
                            if !summary.patchedBinaries.contains(relative) {
                                summary.patchedBinaries.append(relative)
                            }
                        })
                    // 还原位点出账（126 轮 B6）：undo 撤回的键在账本合并时删除
                    //（此时 bytes==pristine，留键 = doctor 对账假 stale）。
                    // 135 轮 P1 改从 undo 结果合并（restoreTargets 自记——
                    // undo 中途失败时其账目经内层 PartialWriteFailure.summary
                    // 到达外层 catch 的解包合并，流式 siteSink 做不到这一点）。
                    summary.restoredSites += undo.restoredSites
                } catch let e as EngineError {
                    if case .restoreUnavailable = e {
                        // 另一变体缺 expected（如无溯源条目）——跳过还原，不阻塞
                    } else { throw e }
                } catch let inner as PartialWriteFailure {
                    // undo 中途写失败：内层账目（已还原位点）并入外层 summary
                    // 后按原语义重抛——外层 catch 会再包一层，不并即丢失。
                    summary.restoredSites += inner.summary.restoredSites
                    throw inner
                }
                if undo.wroteAnything {
                    summary.lines.append("  [switch] restored previous variant \(otherID) writes")
                    summary.patchedBinaries += undo.patchedBinaries
                    // 还原也是写：混合态机器上（revoke+keeptip 并存）本变体全部
                    // alreadyPatched 时，written=0 会让 CLI 跳过重签；下方失败路径
                    // 的恢复重签同样被 wroteAnything 门掉——字节已改+旧签名 =
                    // 启动必崩态，与该防线要防的半套态同构。
                    summary.wroteAnything = true
                }
            }
            for (relative, targets) in grouped.sorted(by: { $0.key < $1.key }) {
                let binary = WeChatApp.binaryURL(app: app, relative: relative)
                summary.lines.append("binary: \(relative) (\(targets.map(\.identifier).joined(separator: ", ")))")
                // Decide whether a backup is needed before mutating anything.
                // 145 轮 P3：探针区分「确定不写」与「可能写」——inspect 抛错
                // （recipe 解析失败/位点越界）= Phase-1 必拒该批，字节必未写，
                // 备份纯浪费且每轮失败重试都产出新备份，把 keep=3 轮换里
                // 成功事务的真备份挤出轮换（day-0 排障期反复 patch 放大）。
                var needsBackup = false
                for target in targets {
                    let inspections = (try? Patcher.inspect(
                        binary: binary, entries: target.entries,
                        identifier: target.identifier)) ?? []
                    // inspect 抛错/短账 = Phase-1 整批拒绝 → 该批确定不写
                    guard inspections.count == target.entries.count else { continue }
                    if inspections.contains(where: { $0.state != .patched && $0.state != .ambiguous }) {
                        needsBackup = true
                        break
                    }
                }
                if needsBackup && !dryRun {
                    let backup: URL
                    do { backup = try Backup.make(binary: binary) }
                    catch { throw BackupSegmentFailure(underlying: error) }
                    summary.lines.append("  backup: \(backup.lastPathComponent)")
                }
                for target in targets {
                    let outcomes: [Patcher.EntryOutcome]
                    do {
                        outcomes = try Patcher.patch(
                            binary: binary, entries: target.entries, identifier: target.identifier,
                            dryRun: dryRun, allowUnverified: allowUnverified,
                            auditSink: { site in
                                summary.auditSites.append(PatchAudit.Site(
                                    binary: relative,
                                    arch: site.arch.rawValue,
                                    identifier: site.identifier,
                                    va: String(site.va, radix: 16),
                                    before: site.before.hexUppercase,
                                    after: site.after.hexUppercase,
                                    source: site.source))
                            })
                    } catch {
                        // 记账滞后洞（110 轮修）：Patcher 的 Phase-2 写循环可在
                        // 中途抛错（EIO/ENOSPC）——此刻字节已部分落盘，但记账要
                        // 等正常返回才更新，外层「半套态补一次重签」的条件
                        // （wroteAnything && !patchedBinaries.isEmpty）恰在此恒假。
                        // 保守标记（该 binary 可能实际没写）无害：重签幂等，
                        // 多签一次只花时间；不标记 = 把启动必崩态留给下次启动。
                        if !dryRun {
                            summary.wroteAnything = true
                            if !summary.patchedBinaries.contains(relative) {
                                summary.patchedBinaries.append(relative)
                            }
                        }
                        throw error
                    }
                    let written = outcomes.filter { $0 == .written }.count
                    let skipped = outcomes.filter { $0 == .alreadyPatched }.count
                    summary.wroteAnything = summary.wroteAnything || written > 0
                    if written > 0, !summary.patchedBinaries.contains(relative) {
                        summary.patchedBinaries.append(relative)   // once per binary: multi-target groups re-sign once
                    }
                    summary.lines.append("  \(target.identifier): \(written) written, \(skipped) already-patched")
                }
            }
        } catch {
            // 半套态防线（与 runtime install 回滚同哲学）：本 run 已写入字节、
            // 却在后续 target 上失败抛错 → 不走正常重签，bundle 处于「字节已改
            // + 旧签名」的启动必崩态。尽力补一次重签：成功则微信可启动、doctor
            // 会把半套态如实报成 mixed；重签也失败则给人工恢复路径后再抛原错。
            if !dryRun && summary.wroteAnything, !summary.patchedBinaries.isEmpty {
                do {
                    try Resigner.resign(app: app, patchedBinaries: summary.patchedBinaries)
                    summary.lines.append("  [recovery] partial write re-signed — bundle launches; "
                                         + "run `wxkeep doctor` (expect mixed) and re-patch")
                } catch {
                    summary.lines.append("  [recovery] resign failed — run `wxkeep restore` (sudo as needed) BEFORE launching WeChat")
                }
            }
            // 已写字节（即使恢复重签成功也是 mixed 态）：包装重抛，journal 由
            // CLI 保留（isPreWriteFailure 对本类型恒 false）。summary 快照随行
            //（135 轮 P1：CLI 的 `try` 赋值在抛错时不发生，失败路径账目
            // 只有经错误对象才出得来）。
            if !dryRun && summary.wroteAnything {
                throw PartialWriteFailure(underlying: error, summary: summary)
            }
            throw error
        }
        return summary
    }

    /// Inverts every catalog patch: writes `expected[0]` back, accepting both
    /// pristine and patched states (idempotent). Fails before writing anything
    /// if any target lacks `expected`.
    @discardableResult
    static func restore(app: URL, build: String, config: Config, dryRun: Bool) throws -> RunSummary {
        guard let versionEntry = config.entry(build: build) else {
            throw EngineError.unsupportedBuild(build, known: config.versions.count)
        }
        return try restoreTargets(app: app, targets: versionEntry.targets, dryRun: dryRun)
    }

    /// Bytes `restore` writes back for an entry: `expected[0]` verbatim when
    /// concrete; when its wildcards start beyond the original asm span, only
    /// the asm-length prefix is needed — a patch never writes past
    /// `asm.count`, so the tail on disk already IS the original tail (the
    /// branch-flip form `expected 84C00F84???????? / asm 30C0` restores by
    /// writing `84C0` alone). Nil = not restorable from catalog data.
    static func restoreAsm(for entry: Config.PatchEntry) -> String? {
        guard let values = entry.expected?.values, let first = values.first else { return nil }
        if values.contains(entry.asm) { return entry.asm }   // normalized entry (asm ∈ expected)
        guard let pattern = ExpectedPattern(spec: first) else { return first }   // pre-validation data
        // 全具体时用物化字节而非原样透传 spec：带冗余 `:maskFFFF` 后缀的
        // 全具体条目若把后缀一起返回，下游 Data(hex:) 会解析失败。
        if let full = pattern.concretePrefix(pattern.byteCount) { return full.hexUppercase }
        guard let asm = Data(hex: entry.asm) else { return nil }
        return pattern.concretePrefix(asm.count)?.hexUppercase
    }

    /// Restore core for an explicit target list. Preflight: every target must
    /// be restorable (all entries carry materializable original bytes) BEFORE
    /// any write.`partialWrite`：Phase-2 中途抛错（字节已部分还原）时在重抛
    /// 前回调（relative 参数）——变体切换等「结果弃置」的调用方靠它保守
    /// 记账，外层恢复重签防线才可达（111 轮修：此前 undo=try 抛错时其
    /// 内部 summary 整体丢失，wroteAnything 恒假）。
    /// `siteSink`（126 轮 B6）：逐还原位点回调（写入成功一条交付一条，
    /// Patcher auditSink 同款时机）——undo 臂据此从审计账本出键。
    @discardableResult
    static func restoreTargets(app: URL, targets: [Config.Target], dryRun: Bool,
                               partialWrite: ((String) -> Void)? = nil,
                               siteSink: ((Patcher.SiteAudit, _ relative: String) -> Void)? = nil) throws -> RunSummary {
        var summary = RunSummary()
        // Preflight: every target must be restorable.
        for target in targets {
            let unrestorable = target.entries.enumerated().filter {
                $0.element.expected == nil || restoreAsm(for: $0.element) == nil
            }
            if !unrestorable.isEmpty {
                throw EngineError.restoreUnavailable(
                    "target \(target.identifier) entries \(unrestorable.map(\.offset)) have no "
                    + "materializable original bytes (missing expected, or wildcards reach into the written span)")
            }
        }
        let grouped = Dictionary(grouping: targets, by: { $0.binary ?? "Contents/MacOS/WeChat" })
        for (relative, group) in grouped.sorted(by: { $0.key < $1.key }) {
            let binary = WeChatApp.binaryURL(app: app, relative: relative)
            summary.lines.append("binary: \(relative)")
            // 写前备份（111 轮修，与 patch 主循环对齐）：restore 的写入面与
            // patch 同构（定点写 + expected 门），此前却是仅有的无备份字节写
            // 路径——catalog 数据事故（expected[0] 错序）下的盲写只能靠官方
            // dmg 恢复。仅在实际会写时备份（幂等重跑全 pristine 不白拷
            // 340MB；Backup 轮换 keep=3 也不被无用备份挤占）。
            if !dryRun {
                let invertedProbe = group.map { target in
                    target.entries.map { entry -> Config.PatchEntry in
                        var copy = entry
                        copy.asm = restoreAsm(for: entry) ?? entry.asm
                        copy.expected = Config.ExpectedVariants([entry.asm] + entry.expected!.values)
                        return copy
                    }
                }
                let willWrite = invertedProbe.contains { entries in
                    let inspections = (try? Patcher.inspect(
                        binary: binary, entries: entries, identifier: "restore-probe")) ?? []
                    return inspections.contains { $0.state != .patched && $0.state != .ambiguous }
                        || inspections.count != entries.count   // 检查不全 → 按会写处理（保守）
                }
                if willWrite {
                    let backup: URL
                    do { backup = try Backup.make(binary: binary) }
                    catch { throw BackupSegmentFailure(underlying: error) }
                    summary.lines.append("  backup: \(backup.lastPathComponent)")
                }
            }
            for target in group {
                let inverted = target.entries.map { entry -> Config.PatchEntry in
                    var copy = entry
                    // asm ∈ expected 的条目是「归一化条目」（如 keeptip 在 isRevokemsg
                    // 入口写的恢复型条目）：其 expected[0] 是另一变体的补丁字节而非
                    // 原始字节。恢复目标必须是 asm 本身，否则 restore 会把 silent
                    // 补丁写回去（269602 x64 实证：revoke 先还原、keeptip 再覆盖）。
                    // 通配条目只物化 asm 长度的前缀（见 restoreAsm 注释）。
                    copy.asm = restoreAsm(for: entry)!   // preflight 保证非空
                    copy.expected = Config.ExpectedVariants([entry.asm] + entry.expected!.values)
                    return copy
                }
                let outcomes: [Patcher.EntryOutcome]
                do {
                    outcomes = try Patcher.patch(
                        binary: binary, entries: inverted, identifier: target.identifier,
                        dryRun: dryRun,
                        auditSink: { site in
                            // 自记（135 轮 P1）：已还原位点账目先落本 summary
                            //——失败路径经 PartialWriteFailure.summary 带出
                            //（此前只经 siteSink 流式外送，throw 即随调用方
                            // 局部态丢失）；siteSink 保留为调用方实时观测缝。
                            summary.restoredSites.append(PatchAudit.Site(
                                binary: relative, arch: site.arch.rawValue,
                                identifier: site.identifier,
                                va: String(site.va, radix: 16),
                                before: site.before.hexUppercase,
                                after: site.after.hexUppercase, source: site.source))
                            siteSink?(site, relative)
                        })
                } catch {
                    // 与 patch 路径同款的记账滞后洞（110 轮修）：restore 反演条目
                    // 的 Phase-2 中途抛错时字节已部分还原——记账必须先于重抛。
                    if !dryRun {
                        summary.wroteAnything = true
                        if !summary.patchedBinaries.contains(relative) {
                            summary.patchedBinaries.append(relative)
                        }
                        partialWrite?(relative)
                        // 部分还原后未重签=陈旧签名态，比 patch 侧更需要 journal
                        //（doctor interrupted → 指引收口）；包装重抛防 CLI 按
                        // 写前失败误清（123 轮体检 P1 同款）。summary 随行
                        //（restoredSites 经 siteSink 已入账——失败路径出账同源）。
                        throw PartialWriteFailure(underlying: error, summary: summary)
                    }
                    throw error
                }
                let restored = outcomes.filter { $0 == .written }.count
                let skipped = outcomes.filter { $0 == .alreadyPatched }.count
                summary.wroteAnything = summary.wroteAnything || restored > 0
                if restored > 0, !summary.patchedBinaries.contains(relative) {
                    summary.patchedBinaries.append(relative)
                }
                summary.lines.append("  \(target.identifier): \(restored) restored, \(skipped) already-pristine")
            }
        }
        return summary
    }
}
