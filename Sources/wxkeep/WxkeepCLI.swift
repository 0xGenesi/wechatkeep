import ArgumentParser
import Foundation

/// 全仓版本常量（141 轮提取为单点）：`--version`、装面 dylib 版本门
///（RuntimeCommand.dylibVersionTag 扫描比对）、测试契约锁三处共用。
/// dylib 侧的 WXKEEP_DYLIB_VERSION 串必须与本值同步（runtime.m
/// wxkeep_dylib_version_tag；RuntimeHookTests 契约锁双侧一致）。
enum WxkeepVersion {
    // 146 轮 0.2.19→0.2.20：P0 隐式候选信任规则 + config.local/sudo 门 +
    // get-task-allow 随包注入等行为面变化。三面同步（CLI/Formula/dylib 串
    // + GUI expectedCLIVersion）；装面版本门凭 dylib 自标识串比对。
    static let current = "0.2.20"
}

struct Wxkeep: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "wxkeep",
        abstract: "WeChatKeep — dual-architecture (arm64 + x86_64) anti-revoke patcher for WeChat 3.x/4.x on macOS.",
        version: WxkeepVersion.current,
        subcommands: [Versions.self, Patch.self, Restore.self, Locate.self, Verify.self, DoctorCommand.self, UpdateDataCmd.self, ManifestCmd.self, UpdateGuardCommand.self, PrivacyGuardCommand.self, CloneCommand.self, RuntimeCommand.self, DbKeysCommand.self]
    )

    /// 146 轮：根命令挂同款选项组——`wxkeep --config X doctor` / `wxkeep -a <app>
    /// patch` 此前 exit 64「Unknown option '--config'」（144 轮登记「新手坑
    /// 两次」）。ArgumentParser 语义：同一 ParsableArguments 类型出现在父子
    /// 两级时首次遇到即解码、子级复用（previouslyDecoded），选项放在子命令
    /// 前后皆可。
    @OptionGroup var options: Options

    struct Options: ParsableArguments {
        @Option(name: [.customShort("a"), .long], help: "Path of WeChat.app", transform: {
            // tilde 展开：引号传入的 ~/Applications/... 不展开会让校验误报
            // 「不是 app bundle」（shell 只对未引号形式展开）。
            let expanded = ($0 as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded)
            guard FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/Info.plist").path)
            else { throw ValidationError("\($0) is not an app bundle — 需要含 Contents/Info.plist 的 .app 目录（如 /Applications/WeChat.app）") }
            return url
        })
        var app: URL = URL(fileURLWithPath: "/Applications/WeChat.app")

        @Option(name: [.customShort("c"), .long], help: "Path to config.json (default search: ./, user data dir, next to the executable)")
        var config: String?
    }
}

// MARK: - versions

extension Wxkeep {
    struct Versions: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show installed build and all catalog builds")

        @OptionGroup var options: Options

        mutating func run() throws {
            let config = try Config.load(explicit: options.config)
            let build = try WeChatApp.buildNumber(app: options.app)
            let version = WeChatApp.marketingVersion(app: options.app) ?? "?"
            print("------ Installed ------")
            print("build \(build) (v\(version)) at \(options.app.path)")
            print("------ Catalog (\(config.versions.count) builds) ------")
            // 143 轮（调研 #1）：数据时效可见——WeChatTweak 每次 patch 现场拉
            // 远程 config 的「新构建零发版可用」优势，本仓以 update-data+
            // Ed25519 验签对等实现，但用户此前看不到数据多旧。
            if let dir = Config.locatedDirectory(),
               let age = Manifest.generatedAgeDays(in: dir) {
                print("catalog 生成: \(age) 天前" + (age > 14 ? "——`wxkeep update-data` 刷新补丁数据" : ""))
            }
            let known = config.versions.contains { $0.version == build }
            print(known
                ? "(installed build is in the catalog)"
                : "(installed build is NOT in the catalog — 先 `wxkeep update-data` 刷新补丁数据，仍未知再 `wxkeep locate`)")
            for entry in config.versions {
                let marks = entry.targets.map(\.identifier).joined(separator: ",")
                let quarantine = entry.targets.flatMap(\.entries).contains { $0.expected == nil }
                    ? "  [unverified: lacks expected bytes]" : ""
                print("  \(entry.version)  \(marks)\(quarantine)")
            }
        }
    }
}

// MARK: - patch

extension Wxkeep {
    struct Patch: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Patch WeChat (anti-revoke + update block)")

        @OptionGroup var options: Options

        @Option(help: "silent (default): revoked messages stay, no tip. keeptip: keep the recall tip where supported.")
        var variant: Variant = .silent

        @Flag(help: "Read and verify everything, write nothing.")
        var dryRun: Bool = false

        @Flag(help: "Allow entries without `expected` provenance bytes (quarantined by default).")
        var allowUnverified: Bool = false

        @Option(name: [.customShort("o"), .long], help: "Comma-separated subset of targets (e.g. revoke,update; `revoke` = the anti-revoke target of the current --variant; `keeptip` = alias of `revoke-keeptip`, implies variant keeptip)")
        var only: String?

        @Flag(help: "Skip re-signing after patching (debug only — the bundle will be killed on launch).")
        var noResign: Bool = false

        @Option(name: [.customShort("s"), .customLong("signatures-path"), .customLong("signatures")],
                help: "Path to signatures.json for the auto-locate fallback (--signatures alias; unified with verify/locate)")
        var signaturesPath: String?

        enum Variant: String, ExpressibleByArgument { case silent, keeptip }

        mutating func run() throws {
            try WeChatApp.validate(options.app)
            // dry-run only reads bytes from disk — safe while WeChat runs.
            if !dryRun && WeChatApp.isRunning(app: options.app) { throw WeChatApp.AppError.running }
            let config = try Config.load(explicit: options.config)
            // 143 轮 B-P2-2：可写性前置——漏 sudo 的首跑此前要深入到备份步
            // 才 EACCES（报错还带着 sudo 用户的 TCC 指引，方向错）。判定
            // Contents 目录（=「能否写进这个 bundle」）：不要求主可执行在
            // 场 Engines 单测 fixture 只造 dylib；doctor 的同款结论前置到
            // 命令入口。
            if !dryRun,
               !FileManager.default.isWritableFile(
                   atPath: options.app.appendingPathComponent("Contents").path) {
                throw ValidationError("目标不可写——请用 `sudo wxkeep patch` 重试"
                    + "（macOS 14+ 还需终端具备「App 管理」权限；`wxkeep doctor` 可看现状）")
            }
            let build = try WeChatApp.buildNumber(app: options.app)
            let version = WeChatApp.marketingVersion(app: options.app).map { " (v\($0))" } ?? ""
            // 153 轮 lane① F1：`--only ""`（或纯空白/逗号）此前静默降级为
            // 全量补丁——脚本把空环境变量插进 --only 时范围与意图相反；
            // 与 `--only nonexistent` 的 onlyNoMatch 同为「子集为空」两种
            // 行为相反而不可接受。显式给值但解析为空 = 参数错误。
            guard Engine.validateOnlyRaw(only) else {
                throw ValidationError("--only 值为空——要么省略该 flag（全量），要么给出逗号分隔的目标名")
            }
            let onlyList = Engine.parseOnlyList(only)
            // 146 轮：--only 显式点名另一防撤回变体（silent 下 `--only keeptip`）
            // 按被点名的变体执行——引擎同款归一；头部如实显示生效变体，journal /
            // 审计账也记生效值（doctor 对账口径一致）。
            let effectiveVariant = Engine.effectiveVariant(variant: variant.rawValue, only: onlyList)
            let variantNote = effectiveVariant == variant.rawValue
                ? "" : "（--only 点名 \(effectiveVariant == "keeptip" ? "keeptip" : "revoke") 目标 → 按 \(effectiveVariant) 变体执行）"
            print("build \(build)\(version) — variant \(effectiveVariant)\(variantNote)\(dryRun ? " — dry run" : "")")
            // journal 残留在场（上次 patch 死在收口前）→ 本次成功路径**强制重签**
            // 一次（不受 wroteAnything 门）：全部 alreadyPatched 的幂等重跑会
            // 跳过重签直接 complete()，把「字节已改+陈旧签名」的启动必崩态洗白
            // 成 protected——110 轮修（双评审 P1）。重签幂等，未必要时多花几秒。
            let journalAtStart = PatchJournal.pending()
            let journalPendingAtStart = !dryRun && journalAtStart.exists
            // 跨 app 残留如实可见（135 轮体检 P3）：journal 是单槽——本事务的
            // begin 会覆盖另一 app 的未收口记录；提示先行（不拒——doctor 的
            // 判读语义本就是「跨 app 残留不劫持本 app」）。
            if let prev = journalAtStart.record, !dryRun, prev.app != options.app.path {
                print("⚠️ 另一 app 有未收口事务（\(prev.app)，\(prev.kind.rawValue) @ \(prev.startedAt)）"
                      + "——本次事务将覆盖其 journal；如需保全其证据，先对该 app 跑 doctor/restore")
            }
            // WAL 意图 journal：引擎获得写入机会之前落盘；全链成功（含重签）
            // 后由 complete 收口。中断（SIGKILL/断电）→ journal 残留 →
            // doctor 精确指路。dry-run 不写盘，不立 journal。
            if !dryRun {
                try PatchJournal.begin(kind: .patch, build: build, variant: effectiveVariant,
                                       app: options.app.path)
            }
            var summaryOrNil: Engine.RunSummary? = nil
            // 142 轮 P2：本构建是否带字节级 update 目标（成功行的「字节级
            // 目标随 patch 已附带」按实写条件化的判据面）
            var updateTargetsInCatalog = false
            do {
                if config.entry(build: build) != nil {
                    updateTargetsInCatalog = config.entry(build: build)!
                        .targets.contains { $0.identifier.hasPrefix("update") }
                    summaryOrNil = try Engine.patch(
                        app: options.app, build: build, config: config, variant: effectiveVariant,
                        dryRun: dryRun, allowUnverified: allowUnverified, only: onlyList)
                } else {
                    // Auto-locate fallback: uncatalogued build → run signature recipes.
                    print("build not in catalog — auto-locating via signature recipes…")
                    // 写前失败（签名载入/定位不中）= 引擎从未获得写入机会：
                    // journal 即刻收口（108 轮修）——否则新构建日的正常失败会
                    // 被 doctor 报成 interrupted patch，把「跑 wxkeep locate」
                    // 的正确指引覆盖成注定再失败的 re-patch。
                    // 旧账保全（135 轮体检 P3，124 轮 P3 同款）：complete 会把
                    // begin 覆盖掉的上一事务中断记录一并洗掉——原样写回。
                    let signatures = try {
                        do { return try Signatures.load(explicit: signaturesPath) }
                        catch {
                            if !dryRun {
                                if let prev = journalAtStart.record, journalAtStart.exists {
                                    PatchJournal.restore(record: prev)
                                } else {
                                    PatchJournal.complete()
                                }
                            }
                            throw error
                        }
                    }()
                    guard let synthesized = Engine.autoLocatedEntry(app: options.app, signatures: signatures) else {
                        if !dryRun {
                            if let prev = journalAtStart.record, journalAtStart.exists {
                                PatchJournal.restore(record: prev)
                            } else {
                                PatchJournal.complete()
                            }
                        }
                        throw Engine.EngineError.unsupportedBuild(build, known: config.versions.count)
                    }
                    print("recipes resolved: \(synthesized.targets.map { t in t.identifier }.joined(separator: ", "))")
                    updateTargetsInCatalog = synthesized.targets.contains { $0.identifier.hasPrefix("update") }
                    summaryOrNil = try Engine.patch(
                        app: options.app, versionEntry: synthesized, variant: effectiveVariant,
                        dryRun: dryRun, allowUnverified: allowUnverified, only: onlyList)
                }
            } catch {
                Wxkeep.printPermissionHintIfTCC(error)
                // 失败路径的账目保全（125 续双评审 P1 修 + 126 轮合并；
                // 135 轮 P1 再修）：Phase-2 逐条交付后，「已写成的位点」
                // 账目必须随错误对象带出——`summaryOrNil = try Engine.patch(…)`
                // 抛错时赋值不发生，从 summaryOrNil 取账恒 nil（125/126 轮的
                // 合并块在此前是死代码）。现从 PartialWriteFailure.summary 取
                //（Engine 两个抛点都携带）；字节在盘 = 账目必须在场（journal
                // 记中断事实，audit 记已写位点，两本账各司其职）。合并语义
                // 与成功路径一致（undo 臂已还原的键同样出账）；失败路径不
                // clear（收口只属于成功的 restore）；坏账不覆盖；账本层失败
                // 不拆错误路径语义。
                if !dryRun, let failed = (error as? Engine.PartialWriteFailure)?.summary ?? summaryOrNil {
                    let pendingAudit = PatchAudit.pending()
                    if !(pendingAudit.exists && pendingAudit.record == nil) {
                        let merged = PatchAudit.mergedRecord(
                            previous: pendingAudit.record, build: build,
                            variant: effectiveVariant, app: options.app.path,
                            written: failed.auditSites, restored: failed.restoredSites)
                        // 146 轮 E-04：合并后空账（如 undo 臂把旧账位点全部还原）
                        // 此前既不写也不清——pending 旧记录残留，doctor 对账把
                        // 已还原位点判成假 stale。空账 = 收口事实，显式 clear。
                        // 148 轮复核（P3）：clear 补 app 守卫——mergedRecord 对
                        // app/build 不匹配的旧账整体丢弃（:89），此时「合并后
                        // 空账」也成立，但那是**别人家的账**：克隆体/异 app 的
                        // pending 账本会被本 app 的失败事务顺手删掉
                        //（writeAuditLedger 成功路径的 app 守卫语义在此对齐）。
                        // record 不可读（nil）同样不清——在场即证据。
                        if !merged.sites.isEmpty {
                            try? PatchAudit.write(record: merged)
                        } else if pendingAudit.exists,
                                  pendingAudit.record?.app == options.app.path {
                            PatchAudit.clear()
                        }
                    }
                }
                // 写前失败收口（111 轮修，catalog 路径覆盖面）：variant 不可用/
                // 异变体在位/Patcher Phase-1 全族——引擎从未获得写入机会，
                // journal 即刻收口，避免 doctor 的 interrupted 噪音与死循环处方。
                if !dryRun && Wxkeep.isPreWriteFailure(error) {
                    // 旧账保全（124 轮体检 P3）：本次 begin 已覆盖上一事务记录
                    // ——写前失败时旧记录原样写回（无旧账才 complete 收口本次）。
                    if let prev = journalAtStart.record, journalAtStart.exists {
                        PatchJournal.restore(record: prev)
                    } else {
                        PatchJournal.complete()
                    }
                }
                throw error
            }
            guard let summary = summaryOrNil else {
                // 结构上不可达（catch 恒 throw）；满足编译器的定值分析。
                throw Engine.EngineError.variantUnavailable("internal: patch returned without summary")
            }
            summary.lines.forEach { print($0) }
            // 强制重签条件（110 轮修）：本次写了字节，或上次事务死在收口前
            // （journal 残留——幂等重跑全 alreadyPatched 时也要把陈旧签名治好）。
            if !dryRun && (summary.wroteAnything || journalPendingAtStart) && !noResign {
                print("------ Resign ------")
                do {
                    try Resigner.resign(app: options.app, patchedBinaries: summary.patchedBinaries)
                } catch {
                    Wxkeep.printPermissionHintIfTCC(error)
                    // 重签失败但字节已落盘（136 轮评审 P3）：位点账目必须先落账
                    // 再抛——「字节在盘 = 账目必须在场」不变量（135 轮 P1 对
                    // 引擎失败路径立的规）此前只覆盖引擎抛错；CLI 级重签失败
                    // 同样丢弃 summary.auditSites，离线复算假红窗口。journal
                    // 保持 pending（doctor 指引不受影响），账本 best-effort。
                    if summary.wroteAnything {
                        Wxkeep.writeAuditLedger(summary: summary, build: build,
                                              variant: effectiveVariant, app: options.app.path)
                    }
                    throw error
                }
                PatchJournal.markResigned()   // 重签确认位（doctor 洗白链判读依据）
                // 偏好层防护附带（108 轮复装）：patch 要求微信退出 = cfprefd 安全
                // 写窗，且 README/update-guard 的报错文案一直承诺「随 patch 附
                // 带」——dcbad63 审查把 restore 的「不附带偏好写入」正确原则
                // 误删到了 patch 头上（restore 保持不附带；patch 恢复附带）。
                // best-effort 如实分报，失败不拆已完成的补丁事务。
                // 146 轮 C-06：偏好域是**主微信**的 com.tencent.xinWeChat——
                // 对克隆体（--app 指向 clone）附带写会把「关闭主微信自动更新/
                // 遥测」的偏好强加给主安装（克隆多开机器上主微信可能就是要让
                // 它自己更新的那份），且「防升级覆盖补丁」文案对克隆体失实
                //（克隆不参与 brew/官方升级链）。非主安装路径跳过附带块并
                // 点名说明；主安装判定 = 既有 Clone.isClone。
                let isCloneBundle = Clone.isClone(app: options.app)
                if isCloneBundle {
                    print("------ Preferences ------")
                    print("  ℹ︎ 克隆体跳过附带偏好写入（update-guard/privacy-guard 作用于主微信域"
                          + " com.tencent.xinWeChat——需要时对主安装显式跑 `wxkeep update-guard` / `wxkeep privacy-guard`）")
                } else {
                    print("------ Update guard ------")
                    if UpdateGuard.disable() {
                        // 142 轮 P2：字节级条款按事实说话（审计账 identifiers 实测
                        // ——本事务写了 update 位点 / catalog 带而已先前在位 / 本
                        // 构建根本没有。22 个在册构建无 update 目标（随 day-0 增量浮动），旧文案在那些
                        // 构建上是谎报）
                        let wroteUpdateNow = summary.auditSites.contains { $0.identifier.hasPrefix("update") }
                        let byteClause = wroteUpdateNow
                            ? "字节级更新目标已随本次 patch 写入"
                            : (updateTargetsInCatalog ? "字节级更新目标已在位（先前事务写入）" : "本构建无字节级更新目标——偏好层是唯一防线")
                        print("  更新防护已开启（防升级覆盖补丁；4.1.13+ 两键 best-effort，\(byteClause)）")
                    } else {
                        // 148 轮（C-09）：补 ssh 语境死循环处方的成因——cfprefd
                        // 归控制台用户，ssh 会话写偏好必被拒，「稍后重试」永远
                        // 同败；诚实指明前提。
                        print("  ⚠️ 更新防护偏好未完全生效——请在真实用户会话的终端（不经 ssh）跑 `wxkeep update-guard` 重试"
                            + "（ssh 会话写 cfprefd 必被拒，重试永远同败）")
                    }
                    print("------ Privacy guard ------")
                    if PrivacyGuard.disable() {
                        print("  遥测/诊断上报已最小化")
                    } else {
                        print("  ⚠️ 遥测最小化未完全生效——请在真实用户会话的终端（不经 ssh）跑 `wxkeep privacy-guard` 重试"
                            + "（微信须已退出，⌘Q 后等 ~10s 让 helper 退场）")
                    }
                }
            }
            if !dryRun && noResign && summary.wroteAnything {
                // 149 轮（lane1 P3）：--no-resign 静默跳过整个附带偏好块——
                // README/报错文案一直承诺「随 patch 附带」，无提示的跳过 =
                // 用户以为偏好层已写（148 轮 C-09 同族的另一半）。
                print("ℹ︎ --no-resign：重签已跳过（bundle 处于启动必崩态，仅供调试）——")
                print("  附带的 update-guard/privacy-guard 偏好写入也随之跳过，需要时单独跑")
            }
            if !dryRun && summary.wroteAnything {
                #if arch(arm64)
                let host = "arm64"
                #else
                let host = "x86_64"
                #endif
                print("本机架构 \(host)：可运行 `wxkeep verify` 行为级确认补丁效果")
            }
            if !dryRun {
                Wxkeep.writeAuditLedger(summary: summary, build: build,
                                      variant: effectiveVariant, app: options.app.path)
                PatchJournal.complete()   // 事务确认成功（无写入或写入+重签均达终态）
            }
            print(dryRun ? "dry run complete — nothing written" : "done")
        }
    }

    /// restore 收口时的台账清理决定（136 轮评审 P3 抽出供回归锁）：单槽
    /// 台账可能记的是**另一** app 的位点（patch 本体 → clone → restore
    /// 克隆体）；无守卫的 clear 会抹掉本体的账目——本体仍 patched 但
    /// doctor 对账能力丢失。patch 侧同名清理自始有 app 守卫，此处对齐；
    /// 外 app 台账保留并如实提示（doctor 的对账只对 record.app == app 做，
    /// 保留不产生假 stale）。
    static func closeAuditLedgerIfOwn(app: String, userData: URL? = nil) {
        let pendingAudit = PatchAudit.pending(userData: userData)
        if pendingAudit.record?.app == app {
            PatchAudit.clear(userData: userData)   // 回到 pristine：位点账目随之收口（幂等无抛，125 轮）
        } else if let foreign = pendingAudit.record?.app {
            print("  ℹ︎ 审计台账属另一 app（\(foreign)）——保留不误抹；对它跑 doctor 可见位点对账")
        } else if pendingAudit.exists {
            // 148 轮复核（P3）：台账在场但不可解码——doctor 的「unreadable →
            // restore 归一」处方此前是死循环（app 守卫对 nil record 永不 clear，
            // 而 journal 侧 unreadable 由 complete() 无条件清除、可归一）。
            // 不可解码 = 无法归属任何 app 的坏账，归一路径清掉并如实告知。
            PatchAudit.clear(userData: userData)
            print("  ℹ︎ 审计台账不可读（损坏）——已清除（对账归一）")
        }
    }

    /// runtime hooks 行偏移的严格 0x-hex 解析（111 轮修）：此前 dropFirst(2)
    /// 硬剥两字符——无前缀的手编/被改 runtime.json 行会被静默截成错址 VA
    ///（"4cd5e8c"→"d5e8c"），remove 路径上据此误判「入口补丁不在位」后照删
    /// dylib，留下真跳板在位而 SLOT 恒零的必崩态。与 C 侧 parse_hex_u32
    /// 宽严一致：必须 "0x" 前缀 + 全程可解析。
    static func strictHexVA(_ s: String) -> UInt64? {
        guard s.hasPrefix("0x"), s.count > 2 else { return nil }
        return UInt64(s.dropFirst(2), radix: 16)
    }

    /// per-site 审计清单落账（125 轮）+ 合并语义（126 轮 B6）：alreadyPatched
    /// 位点不入账 → 部分重跑必须并旧账（键级删/增），否则账本面 < 盘上差异面
    /// = 离线复算假红。坏账（在场不可解码）不覆盖——检测能力优先（doctor 报
    /// unreadable），静默覆盖 = 把检测吞掉。账本层失败不拆已成功的字节事务
    /// （try? + 告警，doctor 可见缺失）。
    /// 独立成函数（136 轮评审 P3）：成功路径与重签失败路径共用——字节已落盘
    /// 时账目必须在场是同一不变量，两处各写一份必漂移。
    static func writeAuditLedger(summary: Engine.RunSummary, build: String,
                                 variant: String?, app: String) {
        let pendingAudit = PatchAudit.pending()
        if pendingAudit.exists && pendingAudit.record == nil { return }   // 坏账不覆盖
        let merged = PatchAudit.mergedRecord(
            previous: pendingAudit.record, build: build, variant: variant, app: app,
            written: summary.auditSites, restored: summary.restoredSites)
        if !merged.sites.isEmpty {
            do {
                try PatchAudit.write(record: merged)
            } catch {
                print("  ⚠️ 审计清单写入失败（\(error)）——补丁字节已生效；doctor 将不显示位点对账")
            }
        } else if pendingAudit.record?.app == app {
            PatchAudit.clear()   // 合并归零（本次全程还原到 pristine）
        }
    }

    /// macOS 14+ 的「App 管理」TCC 权限：root 也绕不过（社区高频卡点，
    /// sunnyyoung #1025 / zengtianli user-blockers）。写 /Applications 下的
    /// App 报权限错误时，把指引打在人话层面再抛原错误。
    /// patch / restore / runtime install|remove 等写盘命令统一接入。
    static func printPermissionHintIfTCC(_ error: Error) {
        let ns = error as NSError
        let denied = (ns.domain == NSCocoaErrorDomain
                      && (ns.code == CocoaError.Code.fileWriteNoPermission.rawValue
                          || ns.code == CocoaError.Code.fileReadNoPermission.rawValue))
            || (ns.domain == NSPOSIXErrorDomain && (ns.code == Int(EPERM) || ns.code == Int(EACCES)))
        guard denied else { return }
        print("⚠️ 写入被系统拒绝（Permission denied）。macOS 14+ 即使 sudo 也会被「App 管理」"
            + "隐私权限拦截：系统设置 → 隐私与安全性 → App 管理 → 打开你所用的终端 App"
            + "（Terminal/iTerm/Warp 等），然后重试。")
    }

    /// guard 命令的 --action 与位置参数二选一（146 轮）：都给且一致=放行，
    /// 不一致=拒（不猜用户意图）；都没给=缺省值。
    static func resolveAction<A: Equatable & RawRepresentable>(
        flag: A?, positional: A?, default defaultValue: A
    ) throws -> A where A.RawValue == String {
        switch (flag, positional) {
        case let (given?, nil): return given
        case let (nil, given?): return given
        case let (f?, p?):
            guard f == p else {
                throw ValidationError("--action \(f.rawValue) 与位置参数 \(p.rawValue) 不一致——二选一")
            }
            return f
        case (nil, nil): return defaultValue
        }
    }

    /// 写前失败判别（111 轮，journal 收口覆盖面补全）：引擎/补丁器在任何
    /// 字节写入**之前**抛出的错误族——这类失败若不收口 journal，doctor 会
    /// 把正常失败报成 interrupted transaction、开出注定再失败的重跑处方
    ///（108 轮修了 auto-locate 路径，110 轮修了 restore 两类；本函数把
    /// 判别收敛为单点，patch catalog 路径与 restore 一致使用）。
    /// PatchError 全部是 Phase-1（验证）错误；EngineError 五类均在写前抛出。
    /// Cocoa/POSIX 错误（磁盘满/EIO）**不判写前**——备份失败（写前）与
    /// Phase-2 中途写失败（写中）同型不可分，保守留 journal 让 doctor
    /// 指引收口（重跑幂等，方向安全）。
    static func isPreWriteFailure(_ error: Error) -> Bool {
        // 部分写入后失败（123 轮体检 P1 修）：字节已落盘——journal 必须保留，
        // 优先于底层错误类型判别（包装内的 PatchError 不是写前失败）。
        if error is Engine.PartialWriteFailure { return false }
        // 备份段失败（145 轮 P2）：目标字节零写入——与 runtime install 路径
        // 的备份段收口同语义，journal 不再残留假「中断」账。
        if error is Engine.BackupSegmentFailure { return true }
        if error is Patcher.PatchError { return true }
        if let e = error as? Engine.EngineError {
            switch e {
            case .unsupportedBuild, .variantUnavailable, .restoreUnavailable,
                 .variantDeprecated, .foreignVariantPatched,
                 .onlyNoMatch,      // 143 轮：--only 全未命中=选靶失败，字节必未写
                 .onlyAmbiguous:    // 146 轮：--only 歧义同为选靶失败
                return true
            }
        }
        return false
    }
}

// MARK: - restore

extension Wxkeep {
    struct Restore: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Write every patch point back to its original bytes")

        @OptionGroup var options: Options

        @Flag(help: "Verify only, write nothing.")
        var dryRun: Bool = false

        @Flag(help: "Skip re-signing after restore (debug only).")
        var noResign: Bool = false

        mutating func run() throws {
            try WeChatApp.validate(options.app)
            if !dryRun && WeChatApp.isRunning(app: options.app) { throw WeChatApp.AppError.running }
            let config = try Config.load(explicit: options.config)
            // 143 轮 B-P2-2：与 patch 同款可写前置（漏 sudo 早拒 + 方向正确的
            // 指引；判 Contents 目录——语义同 patch 侧注释）
            if !dryRun,
               !FileManager.default.isWritableFile(
                   atPath: options.app.appendingPathComponent("Contents").path) {
                throw ValidationError("目标不可写——请用 `sudo wxkeep restore` 重试"
                    + "（macOS 14+ 还需终端具备「App 管理」权限；`wxkeep doctor` 可看现状）")
            }
            let build = try WeChatApp.buildNumber(app: options.app)
            print("restore build \(build)\(dryRun ? " — dry run" : "")")
            // journal 残留在场 → 成功路径强制重签一次（与 patch 同款洗白链防线）。
            let journalAtStart = PatchJournal.pending()
            let journalPendingAtStart = !dryRun && journalAtStart.exists
            // 跨 app 残留如实可见（135 轮体检 P3，patch 侧同款）：单槽 journal
            // 的 begin 会覆盖另一 app 的未收口记录。
            if let prev = journalAtStart.record, !dryRun, prev.app != options.app.path {
                print("⚠️ 另一 app 有未收口事务（\(prev.app)，\(prev.kind.rawValue) @ \(prev.startedAt)）"
                      + "——本次事务将覆盖其 journal；如需保全其证据，先对该 app 跑 doctor/restore")
            }
            // WAL 意图 journal：restore 也是多点写（Patcher 反演），同样有
            // 中断窗口；成功收口时顺带清掉任何残留（含 patch 留下的）。
            if !dryRun {
                try PatchJournal.begin(kind: .restore, build: build, variant: nil,
                                       app: options.app.path)
            }
            let summary: Engine.RunSummary
            do {
                summary = try Engine.restore(app: options.app, build: build, config: config, dryRun: dryRun)
            } catch {
                Wxkeep.printPermissionHintIfTCC(error)
                // 写前失败即收口（110 轮修引入；111 轮收敛进 isPreWriteFailure
                // 单点并扩面）：unsupportedBuild/restoreUnavailable/variant 族
                // /Patcher Phase-1 全族——字节未写即失败时残留 journal 只会让
                // doctor 开出注定再失败的重跑处方（微信自动升级后 / 含隔离
                // 条目的构建 / --variant keeptip 无条目构建）。
                if !dryRun && Wxkeep.isPreWriteFailure(error) {
                    // 旧账保全（124 轮体检 P3）：本次 begin 已覆盖上一事务记录
                    // ——写前失败时旧记录原样写回（无旧账才 complete 收口本次）。
                    if let prev = journalAtStart.record, journalAtStart.exists {
                        PatchJournal.restore(record: prev)
                    } else {
                        PatchJournal.complete()
                    }
                }
                // 143 轮 D②：部分写入后失败（PartialWriteFailure）此前不并
                // 审计账——restore Phase-2 中途 EIO 时盘上部分位点已还原
                // pristine，而 audit.json 仍记 after=补丁字节 → doctor 报
                // stale、复算 FAIL（把成功一半的还原误诊为异常写入）。与
                // patch 失败路径（135 P1）对称：summary 快照随错误对象落账。
                if !dryRun, let partial = error as? Engine.PartialWriteFailure {
                    // 149 轮（146 P3 登记落地）：restore 无变体——落账 nil 而非
                    // 空串（Record.variant 本就是 Optional；"" 会被对账面读成
                    // 哑值变体，与 patch 记录的 "silent"/"keeptip" 域混淆）。
                    Wxkeep.writeAuditLedger(summary: partial.summary, build: build,
                                            variant: nil, app: options.app.path)
                }
                throw error
            }
            summary.lines.forEach { print($0) }
            // 143 轮（六面深审 A-2 收敛）：中止窗可能在 Resources 留下未封存
            // 备份/使已封存备份消失（Backup.make 的 make→重签之间失败，如
            // runtime remove 的 sliceRelativeOffset/兜底扫描中止路径）——字节
            // 全 pristine 但封印已破，verify 必败态。doctor 对该态的处方就是
            // `wxkeep restore`——处方必须真正收敛：verify 实测失败也强制重签
            //（根签名无条件执行=封印再生；幂等，多签一次只花时间）。
            let sealBroken = !dryRun && !noResign
                && Shell.run("/usr/bin/codesign", ["--verify", "--strict", options.app.path]).status != 0
            // 强制重签条件（110 轮修）：全 pristine 的幂等 restore 在 journal
            // 残留时也重签——「字节已还原+旧签名」同样是启动必崩态。
            if !dryRun && (summary.wroteAnything || journalPendingAtStart || sealBroken) && !noResign {
                print("------ Resign ------")
                do {
                    try Resigner.resign(app: options.app, patchedBinaries: summary.patchedBinaries)
                } catch {
                    Wxkeep.printPermissionHintIfTCC(error)
                    throw error
                }
                PatchJournal.markResigned()
                // restore 语义 = 回到原始；不附带任何偏好写入
            }
            if !dryRun {
                Wxkeep.closeAuditLedgerIfOwn(app: options.app.path)
                PatchJournal.complete()   // 事务成功（幂等 restore 到达 pristine 终态）
            }
            print(dryRun ? "dry run complete — nothing written" : "done")
        }
    }
}

// MARK: - M2/M3 placeholders (stable CLI surface)

extension Wxkeep {
    struct Locate: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Auto-locate patch points for the installed build via signature recipes")

        @OptionGroup var options: Options

        @Option(name: .shortAndLong, help: "Path to signatures.json (default: ./, user data dir, or next to the executable)")
        var signatures: String?

        @Flag(help: "Append derived entries to config.local.json in the user data dir (backed up first; with --config: to that file)")
        var append: Bool = false

        mutating func run() throws {
            try WeChatApp.validate(options.app)
            let build = try WeChatApp.buildNumber(app: options.app)
            let signatures = try Signatures.load(explicit: self.signatures)
            print("build \(build) — \(signatures.recipes.count) recipes")

            var derived: [Config.PatchEntry] = []
            // 定位产物带 binary 归属与目标域：合并时按 identifier+binary 分组
            // 落进各自的 Target（Engine.mergeLocated），不再池化进单组——gen0
            // 主程序配方与 wechat.dylib 配方并存时，池化会把 binary 字段写错文件。
            var located: [(binary: String?, identifier: String, entry: Config.PatchEntry)] = []
            for (name, spec) in signatures.recipes.sorted(by: { $0.key < $1.key }) {
                let binary = WeChatApp.binaryURL(app: options.app, relative: spec.binary)
                guard FileManager.default.fileExists(atPath: binary.path) else {
                    print("  [\(name)] binary missing: \(spec.binary ?? "-") — skipped")
                    continue
                }
                let recipe = RecipeEngine.Recipe(
                    anchor: spec.anchor, derive: spec.derive,
                    confirm: spec.confirm.map { $0.split(separator: ";").map(String.init) } ?? [])
                do {
                    let image = try MachImage(file: binary, arch: spec.arch)
                    let va = try RecipeEngine.resolve(recipe: recipe, image: image, arch: spec.arch)
                    print("  [\(name)] ✓ site 0x\(String(va, radix: 16, uppercase: true)) expected \(spec.expected)")
                    let entry = Config.PatchEntry(
                        arch: spec.arch, addr: String(va, radix: 16), recipe: nil,
                        expected: Config.ExpectedVariants(spec.expected),
                        asm: spec.asm, source: "recipe:\(name)")
                    derived.append(entry)
                    located.append((spec.binary, Engine.identifier(forRecipeName: name), entry))
                } catch {
                    print("  [\(name)] — \(error)")
                }
            }
            guard !derived.isEmpty else {
                // 非零退出码：脚本/watch 流水线要能区分「无匹配」与成功
                // （新构建日 PR 的自动定位据此走人工分析分支）。
                throw ValidationError("此构建无匹配配方——先 `wxkeep update-data` 刷新签名数据；仍无匹配 = 新签名代（需人工分析，欢迎回报 build 号）")
            }
            if append {
                // 本地定位条目写入 config.local.json（与签名目录分离）：
                // locate 派生数据信任域=用户机器，不走 Ed25519 清单门；
                // 否则普通用户改完 config 会被 patch 拒绝且无私钥可重签。
                // 信任域分流：缺省写用户级数据目录（用户派生数据，免签名）；
                // 显式 --config 时写该文件（CI/开发者管理签名与提交的路径）。
                let localURL: URL
                if let explicit = options.config {
                    let expanded = (explicit as NSString).expandingTildeInPath
                    localURL = URL(fileURLWithPath: expanded)
                    // 写签名目录 = 该目录清单对 config.json 失效（implicit 载入
                    // 会拒载）——开发路径要知道这个连带后果。
                    let manifestProbe = localURL.deletingLastPathComponent()
                        .appendingPathComponent("manifest.json")
                    if FileManager.default.fileExists(atPath: manifestProbe.path) {
                        print("⚠️ \(localURL.deletingLastPathComponent().path) 含 manifest.json——"
                              + "改写后该目录的隐式载入会因清单校验失败而拒载；提交前需重签清单")
                    }
                } else {
                    localURL = Config.userDataURL.appendingPathComponent("config.local.json")
                }
                let backup = localURL.appendingPathExtension("bak." + String(Int(Date().timeIntervalSince1970)))
                var backedUp = false
                if FileManager.default.fileExists(atPath: localURL.path) {
                    // 备份是覆盖写的前置条件（110 轮修）：copyItem 失败（磁盘满/
                    // 权限）继续写 = 旧定位数据无备份即丢，且下方文案还会把
                    // 「备份失败」谎报成「首次定位」。中止并给修复动作。
                    do {
                        try FileManager.default.copyItem(at: localURL, to: backup)
                    } catch {
                        throw ValidationError(
                            "config.local.json 备份失败：\(error.localizedDescription)——已中止写入，原文件未动。\n"
                            + "释放磁盘空间后重试，或先手工备份 \(localURL.path)")
                    }
                    backedUp = (try? FileManager.default.fileExists(atPath: backup.path)) ?? false
                    // 保留策略：config.local.json.bak.* 只留最新 3 个
                    let dir = localURL.deletingLastPathComponent()
                    if let entries = try? FileManager.default.contentsOfDirectory(atPath: dir.path) {
                        let baks = entries.filter { $0.hasPrefix(localURL.lastPathComponent + ".bak.") }
                            .sorted(by: >)
                        for stale in baks.dropFirst(3) {
                            try? FileManager.default.removeItem(atPath: dir.appendingPathComponent(stale).path)
                        }
                    }
                }
                var localConfig: Config
                if FileManager.default.fileExists(atPath: localURL.path) {
                    // 123 轮体检 P3：Config.LoadError 的描述硬编码「config.json」
                    // ——这里实际坏的是 config.local.json，点名文件 + 修复动作
                    //（与 Config.load 的本地文件包裹文案对齐）。
                    do {
                        localConfig = try Config(data: Data(contentsOf: localURL), origin: localURL.path)
                    } catch {
                        throw ValidationError(
                            "config.local.json (\(localURL.path)) 损坏: \(error.localizedDescription)\n"
                            + "修复：删除该文件后重跑 locate --append（该文件是派生产物，可安全重建）。")
                    }
                } else {
                    localConfig = Config(versions: [])   // 首次定位：本地文件尚不存在
                }
                let existingIdx = localConfig.versions.firstIndex { $0.version == build }
                var versionEntry = existingIdx.map { localConfig.versions[$0] }
                    ?? Config.VersionEntry(version: build, targets: [], note: nil)
                let refreshed = Engine.mergeLocated(located, into: &versionEntry)
                // 如实输出（135 轮体检 P2）：同 arch 旧条目被新配方派生刷新时
                // 显式点名——否则「✓ site 0x<新址>」与实际写入（新址）一致，
                // 但用户不知道旧地址为何失效；被丢弃的从来不是精编条目。
                for r in refreshed {
                    print("  ↳ 刷新 \(r.arch) 位点 0x\(r.oldAddr) → 0x\(r.newAddr)"
                          + "（本地旧条目来自先前 locate，新配方派生胜出）")
                }
                if let idx = existingIdx {
                    localConfig.versions[idx] = versionEntry
                } else {
                    localConfig.versions.append(versionEntry)
                }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                // 原子写：中途断电/中断不留半文件（半文件会让下一次 patch 的
                // Config.load 直接 malformed 拒载，本地定位数据不可用）
                try encoder.encode(localConfig.versions).write(to: localURL, options: .atomic)
                print("appended to \(localURL.path)"
                      + (backedUp ? " (backup: \(backup.lastPathComponent))" : " (首次定位，无先前文件)"))
                print("next: wxkeep patch --variant silent")
            } else {
                // 143 轮 B-P3-2：预览态收场提示——裸 locate 静默结束会让用户
                // 不确定「写了什么/下一步干嘛」（README 快速上手含裸 locate）。
                print("以上为定位预览（未写盘）——patch 会自动走同款配方；持久化加 --append")
            }
        }
    }

    struct UpdateGuardCommand: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Block WeChat's updater at the preferences layer (no binary changes)")
        static var _commandName: String { "update-guard" }

        enum Action: String, ExpressibleByArgument { case status, off, on }

        @OptionGroup var options: Options

        @Option(help: "off = 开启防护（关闭微信自动更新，缺省）/ on = 恢复更新检查 / status = 查看状态")
        var action: Action?

        /// 146 轮：子命令式写法 `wxkeep update-guard status|on|off`（与
        /// `runtime status` 同风格——此前 exit 64「Unexpected argument」，真机
        /// 上最顺手的写法恰好不可用）。与 --action 等价，二选一。
        @Argument(help: "同 --action：status / on / off（省掉 --action 的简写）")
        var actionPositional: Action?

        /// 偏好域属主守卫（149 轮 lane1 P3）：com.tencent.xinWeChat 域属
        /// **主微信**——--app 指向克隆体时只查克隆会漏掉运行中的主微信
        ///（cfprefd 照旧丢弃写入 →「确认微信已退出后重试」死循环处方）。
        /// 守卫扩面：--app 自身 + 同目录主微信（clone create 与本体同目录）。
        static func preferenceOwnerRunning(_ app: URL) -> URL? {
            var owners = [app]
            let siblingMain = app.deletingLastPathComponent().appendingPathComponent("WeChat.app")
            if siblingMain != app { owners.append(siblingMain) }
            return owners.first {
                FileManager.default.fileExists(atPath: $0.path) && WeChatApp.isRunning(app: $0)
            }
        }

        mutating func run() throws {
            let action = try Wxkeep.resolveAction(
                flag: action, positional: actionPositional, default: .off)
            switch action {
            case .status:
                let statuses = UpdateGuard.read()
                print(UpdateGuard.render(statuses))
                if UpdateGuard.rewrittenByApp {
                    print("更新防护：✗ 已被微信改回（4.1.13+ 启动时重写更新开关的已知行为）。"
                        + "偏好层挡不住自动更新——可靠的防护是 `wxkeep patch` 附带的字节级目标（可用构建）；"
                        + "若微信已升级，请重跑 `wxkeep doctor`。")
                } else {
                    // 143 轮 B-P2-9：sudo+ssh 下读侧全 sentinel——汇总行不
                    // 下「未开启」结论（与 .off 失败文案「在真实用户会话的
                    // 终端重试」同哲学，不给死循环重跑处方）。
                    if statuses.contains(where: { $0.value == UpdateGuard.unreadableSentinel }) {
                        print("更新防护：不可读（sudo/ssh 语境——偏好域归控制台用户所有）——在真实用户会话的终端查看")
                    } else if allGuarded {
                        print("更新防护：已开启（偏好层；4.1.13+ 前两键可能被微信改回，见 keys 说明）")
                    } else {
                        print("更新防护：未开启（存在升级弹窗/自动安装风险）——跑 `wxkeep update-guard` 开启")
                    }
                }
            case .off:
                // cfprefd 把运行中沙盒 app 的域交给其 agent，外部写入会被丢弃
                if let owner = Self.preferenceOwnerRunning(options.app) {
                    throw ValidationError(
                        owner == options.app
                        ? "WeChat 正在运行，偏好写入会被系统丢弃。请先退出微信（⌘Q）再执行，\n"
                          + "或使用 `wxkeep patch` —— 打补丁流程要求微信退出，会自动附带更新防护。"
                        : "主微信正在运行（\(owner.path)）——偏好域 com.tencent.xinWeChat 属主微信，\n"
                          + "写入会被系统丢弃。请先退出主微信（⌘Q）再执行。")
                }
                let ok = UpdateGuard.disable()
                print(UpdateGuard.render(UpdateGuard.read()))
                if ok {
                    print("✓ 三个偏好键已写入（SUSendProfileInfo 实测可长期存活）")
                    print("  注意：微信 4.1.13+ 会在启动时把 SUEnableAutomaticChecks / SUAutomaticallyUpdate"
                        + " 改回「开」——本层是 best-effort。真正可靠的更新防护随 `wxkeep patch` 附带；"
                        + "若微信之后自动升级，重跑 `wxkeep doctor`。")
                } else {
                    // 123 轮体检 P3：sudo+ssh 语境该路径必失败（偏好域归控制台
                    // 用户）——privacy-guard 同款诚实文案，不给死循环重试建议。
                    // 141 轮 P1：✗ 必须配非零退出码——脚本/CI 链判据面。
                    if geteuid() == 0 && UpdateGuard.consoleUserDelegation() == nil {
                        print("✗ 未生效：sudo 语境下无法定位控制台用户（ssh 无 GUI 会话/登录窗口态）——"
                            + "请在真实用户会话的终端重试")
                    } else {
                        print("✗ 写入未完全生效，请重试或检查权限")
                    }
                    throw ExitCode(1)
                }
            case .on:
                // 108 轮修：与 .off 同款运行守卫——微信运行中写入被 cfprefd
                // 丢弃，且旧版方向盲的成败判定会把丢弃报成成功。
                // 149 轮：守卫扩面到偏好域属主（主微信，见 preferenceOwnerRunning）。
                if let owner = Self.preferenceOwnerRunning(options.app) {
                    throw ValidationError(
                        owner == options.app
                        ? "WeChat 正在运行，偏好写入会被系统丢弃。请先退出微信（⌘Q）再执行。"
                        : "主微信正在运行（\(owner.path)）——偏好域 com.tencent.xinWeChat 属主微信，\n"
                          + "写入会被系统丢弃。请先退出主微信（⌘Q）再执行。")
                }
                let ok = UpdateGuard.enable()   // enable 内部清除改回检测标记
                print(UpdateGuard.render(UpdateGuard.read()))
                if ok {
                    print("已恢复更新检查（两个更新开关；SUSendProfileInfo 遥测键保持关闭）")
                } else {
                    // 141 轮 P1 规矩的对侧漏网：.on 的 ✗ 同样配非零退出码
                    print("✗ 恢复未生效（写入被丢弃或键值未翻转）——确认微信已退出后重试")
                    throw ExitCode(1)
                }
            }
        }

        private var allGuarded: Bool { UpdateGuard.allGuarded }
    }

    struct CloneCommand: ParsableCommand {
        static var _commandName: String { "clone" }
        static let configuration = CommandConfiguration(
            abstract: "Clone-based multi-instance (independent data, no binary patching)",
            subcommands: [CloneCreate.self, CloneList.self, CloneRemove.self, CloneLaunch.self])

        @OptionGroup var options: Options

        struct CloneCreate: ParsableCommand {
            static var _commandName: String { "create" }
            static let configuration = CommandConfiguration(abstract: "Create a new WeChat clone")
            @OptionGroup var options: Options
            @Flag(help: "Overwrite an existing clone at the destination") var replace: Bool = false
            mutating func run() throws {
                if WeChatApp.isRunning(app: options.app) {
                    // 143 B-P3-3 收尾：同款全档指引（理由前缀保留复制一致性语义）
                    throw WeChatApp.AppError.running
                }
                let dest: URL
                do {
                    // 143 轮 B-P2-7：340MB 拷贝全程零输出会被当成卡死（calibrate
                    // 心跳注释自认的同一条 UX 原则——「5 分钟纯沉默会被当成
                    // 卡死」，此处是秒级但同病）。
                    print("正在复制 WeChat.app（约 340MB，数秒～1 分钟）…")
                    dest = try Clone.create(source: options.app, replace: replace)
                } catch {
                    // 152 轮 lane2 P2-2：clone 链此前不接 TCC 提示——「App 管理」
                    // 拒绝只报 Cocoa 裸错，用户拿不到指路。
                    Wxkeep.printPermissionHintIfTCC(error)
                    throw error
                }
                let idx = Clone.list(in: options.app.deletingLastPathComponent())
                    .first { $0.url == dest }?.index
                print("✓ 克隆已创建: \(dest.path)")
                print("  独立 bundle ID + 独立数据目录；可正常打开登录第二账号")
                // 序号未命中（list 识别规则外）不能回退 0——序号从 1 起，
                // 提示 launch 0 必然再失败；退到名字/路径形态。
                if let idx {
                    print("  打开: wxkeep clone launch \(idx)")
                } else {
                    print("  打开: wxkeep clone launch \"\(dest.lastPathComponent)\"")
                }
            }
        }

        struct CloneList: ParsableCommand {
            static var _commandName: String { "list" }
            static let configuration = CommandConfiguration(abstract: "List wxkeep clones")
            @OptionGroup var options: Options
            mutating func run() throws {
                let clones = Clone.list(in: options.app.deletingLastPathComponent())
                if clones.isEmpty { print("无克隆（wxkeep clone 创建）"); return }
                for c in clones {
                    print("  #\(c.index)  \(c.url.lastPathComponent)  \(c.bundleID)")
                }
            }
        }

        struct CloneRemove: ParsableCommand {
            static var _commandName: String { "remove" }
            static let configuration = CommandConfiguration(abstract: "Remove a wxkeep clone")
            @OptionGroup var options: Options
            @Argument(help: "Clone .app 路径或名称（如 'WeChat wxkeep 1.app'）")
            var target: String
            static func resolve(_ t: String, in dir: URL) -> URL {
                // tilde 展开（108 轮补，100/102 轮清扫漏项）：引号传入的
                // ~/Applications/… 不展开必报「未找到」。
                let t = PathUtil.expandTilde(t)
                if t.hasSuffix(".app"), FileManager.default.fileExists(atPath: t) {
                    return URL(fileURLWithPath: t)
                }
                let direct = dir.appendingPathComponent(t.hasSuffix(".app") ? t : t + ".app")
                if FileManager.default.fileExists(atPath: direct.path) { return direct }
                if let n = Int(t), let hit = Clone.list(in: dir).first(where: { $0.index == n }) {
                    return hit.url
                }
                return direct
            }
            mutating func run() throws {
                let url = Self.resolve(target, in: options.app.deletingLastPathComponent())
                guard FileManager.default.fileExists(atPath: url.path) else {
                    // 名称/序号都未命中时给出可用清单，而不是把不存在路径
                    // 丢给 Clone.remove 报一个下游含糊错误。
                    let clones = Clone.list(in: options.app.deletingLastPathComponent())
                    let hint = clones.isEmpty
                        ? "当前没有 wxkeep 克隆"
                        : "可用克隆:\n" + clones.map { "  \($0.index) \($0.url.lastPathComponent)" }
                            .joined(separator: "\n")
                    throw ValidationError("未找到克隆 \"\(target)\"。\(hint)")
                }
                do {
                    try Clone.remove(url)
                } catch {
                    // 152 轮 lane2 P2-2：TCC 提示 + root 属主克隆的 sudo 指引
                    //（clone create 加 sudo 的旧处方产物在此收口）。
                    Wxkeep.printPermissionHintIfTCC(error)
                    let ns = error as NSError
                    let denied = (ns.domain == NSPOSIXErrorDomain
                                  && (ns.code == Int(EPERM) || ns.code == Int(EACCES)))
                        || (ns.domain == NSCocoaErrorDomain
                            && ns.code == CocoaError.Code.fileWriteNoPermission.rawValue)
                    if denied {
                        throw ValidationError(
                            "删除失败（Permission denied）——克隆可能属 root（sudo clone create 的产物）。"
                            + "用 `sudo wxkeep clone remove \"\(target)\"` 重试。")
                    }
                    throw error
                }
                print("✓ 已删除 \(url.lastPathComponent)")
                // 143 轮 B-P2-6：成功面此前不披露数据容器——用户删克隆时两种
                // 意图（彻底清掉第二账号 vs 保留数据）都得不到答案。
                print("  ℹ︎ 该账号数据容器（~/Library/Containers/<bundleID>）已保留；"
                    + "如需彻底清除请手动删除")
            }
        }

        struct CloneLaunch: ParsableCommand {
            static var _commandName: String { "launch" }
            static let configuration = CommandConfiguration(abstract: "Launch a clone")
            @OptionGroup var options: Options
            @Argument(help: "Clone .app 路径、名称或序号")
            var target: String
            mutating func run() throws {
                let url = Wxkeep.CloneCommand.CloneRemove.resolve(target, in: options.app.deletingLastPathComponent())
                guard FileManager.default.fileExists(atPath: url.path) else {
                    // 未命中给可用清单（与 clone remove 同款），不把不存在路径
                    // 丢给 open 报一个含糊的系统错误。
                    let clones = Clone.list(in: options.app.deletingLastPathComponent())
                    let hint = clones.isEmpty
                        ? "当前没有 wxkeep 克隆（wxkeep clone create 创建）"
                        : "可用克隆:\n" + clones.map { "  \($0.index) \($0.url.lastPathComponent)" }
                            .joined(separator: "\n")
                    throw ValidationError("未找到克隆 \"\(target)\"。\(hint)")
                }
                try Clone.launch(url)
                print("已启动 \(url.lastPathComponent)")
            }
        }
    }

    struct RuntimeCommand: ParsableCommand {
        static var _commandName: String { "runtime" }
        static let configuration = CommandConfiguration(
            abstract: "Runtime component (optional): inject a support dylib into WeChat",
            subcommands: [RuntimeStatus.self, RuntimeCalibrate.self, RuntimeHooks.self, RuntimeTip.self, RuntimeClone.self, RuntimeProbe.self, RuntimeInstall.self, RuntimeRemove.self])

        // MARK: - 计数签名校准（137 轮方案 v2）

        /// 校准的计数器面别。语义依据 runtime.m marker_content 键序 + CLI
        /// status 展示注释：
        /// - product：用户可见结果面（zero=保留动作、fires=tip 改写）——
        ///   合成事件唯一替代不了的面（渲染层肉眼确认的机读代理）
        /// - boundary：selfskip 自发放行（裸 ret/自撤设计的边界确认）
        /// - instrument：克隆证据链（R6/R8 计数——M4 采样与链路校准）
        enum Facet { case product, boundary, instrument }

        static let calibrationCounters: [(key: String, label: String, facet: Facet)] = [
            ("zero", "保留动作", .product),
            ("fires", "tip 改写", .product),
            ("selfskip", "自发放行", .boundary),
            ("clone", "捕获派发", .instrument),
            // 148 轮 M2-03 口径对齐：runtime.m marker 的 clmiss= 实参是
            // g_clone_nomethods（工作函数无宿主方法表丢弃计数，runtime.m:284）
            // ——status 两处（hook 证据/克隆实验行）同口径「插入未激活的丢弃
            // 计数」，唯此处旧文案「无 newmsgid 跳过」是漂移的独立口径。
            ("clmiss", "无宿主方法丢弃", .instrument),
            ("clrow", "写点挂点", .instrument),
            ("clpair", "配对完整", .instrument),
            ("clsvc", "服务身份门", .instrument),
            ("clkey", "key 快照", .instrument),
            ("clhit", "重查命中", .instrument),
            ("clmissq", "重查未中", .instrument),
            ("clget", "取到消息对象", .instrument),
            ("clinner", "行集合在位", .instrument),
            ("clpub", "publisher 探针", .instrument),
            ("clpubm", "publisher 认证命中", .instrument),
            ("clins", "插入调用", .instrument),
            ("clsvc2", "svc 二次命中", .instrument),
            ("cldrop", "队列丢弃", .instrument),
            ("clgap", "队列间隙", .instrument),
        ]

        /// marker 文本 → 计数器字典（只取 `key=<digits>` 形；字符串键
        /// mr2/last/inner/probe 与 ts/istep 等天然落选——ts 含小数点）。
        static func parseCounters(_ marker: String?) -> [String: Int] {
            guard let marker else { return [:] }
            var out: [String: Int] = [:]
            for (key, _, _) in calibrationCounters {
                guard let r = marker.range(of: "\(key)=") else { continue }
                let digits = marker[r.upperBound...].prefix(while: \.isNumber)
                if let v = Int(digits) { out[key] = v }
            }
            return out
        }

        struct CalibrationVerdict {
            var lines: [String]
            var productProven: Bool
            var instrumentSampled: Bool
            /// marker 重置（微信重启）= 窗口内增量不可比
            var reset: Bool
            /// 结构化判读（机读账本用）
            var summary: String
        }

        /// 前后快照 → 判读（纯函数；面别语义见 calibrationCounters 注）。
        static func calibrationVerdict(before: [String: Int], after: [String: Int])
            -> CalibrationVerdict {
            var deltas: [String: Int] = [:]
            var reset = false
            for (key, _, _) in calibrationCounters {
                let b = before[key] ?? 0
                let a = after[key] ?? 0
                deltas[key] = a - b
                if a < b { reset = true }
            }
            var lines: [String] = []
            var productProven = false
            var instrumentSampled = false
            if reset {
                lines.append("⚠️ marker 重置（微信重启）——窗口内计数不可比，重跑本次校准")
            }
            let d = { (key: String) in deltas[key] ?? 0 }
            // 产品面（唯一不可合成的证明——137 轮方案 v2 第一性原理拆解）
            let zeroD = d("zero"), firesD = d("fires")
            if zeroD > 0 {
                lines.append("✓ 保留动作 +\(zeroD)（消息保留已实证——产品面）")
                productProven = true
            }
            if firesD > 0 {
                lines.append("✓ tip 改写 +\(firesD)（自定义文案生效）")
                productProven = true
            }
            if d("selfskip") > 0 {
                lines.append("△ 自发放行 +\(d("selfskip"))（selfskip 边界确认——他撤链未经过）")
            }
            // 仪器面
            var inst: [String] = []
            for (key, label, facet) in calibrationCounters where facet == .instrument {
                if d(key) > 0 { inst.append("\(key)=+\(d(key))（\(label)）") }
            }
            if !inst.isEmpty {
                instrumentSampled = true
                lines.append("✓ 克隆证据链：" + inst.joined(separator: " "))
                if d("clpub") > 0 {
                    lines.append("  M4 认证采样可行——bootlog r8pub 行携带 subvt/msgvt 切片偏移（派生输入）")
                }
                if d("clins") > 0 {
                    lines.append("  插入调用已激活（pub_vt 认证门通过——克隆行插入在役）")
                }
            }
            let summary: String
            if reset {
                summary = "reset"
            } else if productProven && instrumentSampled {
                summary = "product+instrument"
            } else if productProven {
                summary = "product-only"
            } else if instrumentSampled {
                summary = "instrument-only"
            } else if d("selfskip") > 0 {
                summary = "selfskip-only"
            } else {
                summary = "no-event"
            }
            if summary == "no-event" {
                lines.append("窗口内无他撤事件（产品/仪器面零增量）——做一次真实撤回（他号→本机）后重跑")
            }
            return CalibrationVerdict(lines: lines, productProven: productProven,
                                      instrumentSampled: instrumentSampled,
                                      reset: reset, summary: summary)
        }

        static func mainExecURL(_ app: URL) -> URL {
            WeChatApp.binaryURL(app: app, relative: "Contents/MacOS/WeChat")
        }

        /// marker 是 dylib 启动时回写的历史证据。组件不在位（未注入或 dylib
        /// 缺失，如 runtime remove 之后）时，marker 里的「已加载/已武装」只是
        /// 上次在装期的快照——照现状陈述会让用户以为 hook 仍生效（remove 不
        /// 清 marker 的存量机器实测踩中）。展示必须按组件在位与否降格。
        static func runtimeMarkerLine(active: Bool, markerExists: Bool) -> String {
            if !markerExists { return "无记录" }
            return active ? "已加载（上次启动）" : "已加载（上次启动；历史快照——组件已移除）"
        }

        static func runtimeHookStateText(active: Bool, markerExists: Bool, armed: Bool) -> String {
            if !markerExists { return "未知（无启动记录）" }
            if !active {
                return armed ? "曾武装（历史快照——组件已移除，重启微信后不再生效）"
                             : "未武装（历史快照——组件已移除）"
            }
            return armed ? "已武装（对已匹配构建生效）"
                         : "未武装（当前构建无匹配地址行或序言不符）"
        }

        /// marker `status=` 位域判读（77 续，与 runtime.m 的 g_hook_status
        /// 诊断位一一对应——两側同步改）。旧编码 kStInstallFail=3 与
        /// uuid(1)+prologue(2) 同形（status=11 曾被误读为序言门，实为
        /// callback+install-fail）；新 dylib 写出的 marker 带 enc=2 标记，
        /// 只对带标记的 marker 判读（见 markerStatusFlags）——武装态的权威
        /// 表达是 mr2= 字段，本函数只解诊断位。
        static func runtimeStatusFlags(_ status: Int) -> [String] {
            var flags: [String] = []
            if status & 1 != 0 { flags.append("uuid-mismatch") }
            if status & 2 != 0 { flags.append("prologue-mismatch") }
            if status & 4 != 0 { flags.append("install-fail") }
            if status & 8 != 0 { flags.append("armed") }
            if status & 16 != 0 { flags.append("callback") }
            if status & 32 != 0 { flags.append("scan-missed") }
            if status & 64 != 0 { flags.append("func-id-mismatch") }
            if status & 128 != 0 { flags.append("clone-fail") }
            return flags.isEmpty ? ["idle"] : flags
        }

        /// 从 marker 文本提取 status 位域判读：带 enc=2（新编码）才解位，
        /// 否则返回 nil（旧 dylib 写出的数字按旧编码不可靠，展示原值即可，
        /// 重启微信后 marker 自动更新）。附带 istep/ierr（安装失败步骤与
        /// errno，定位 mmap/mprotect/vm_remap 哪一步炸的——77 轮排障实证
        /// 这两个数是唯一可靠信号）。
        static func markerStatusDecode(_ marker: String) -> (status: Int, flags: [String]?,
                                                            installStep: Int?, installErrno: Int?)? {
            func intValue(_ key: String) -> Int? {
                guard let r = marker.range(of: "\(key)=") else { return nil }
                let digits = marker[r.upperBound...].prefix(while: { $0.isNumber })
                return digits.isEmpty ? nil : Int(digits)
            }
            guard let status = intValue("status") else { return nil }
            let newEncoding = marker.contains("enc=2")
            let flags = newEncoding ? runtimeStatusFlags(status) : nil
            return (status, flags, intValue("istep"), intValue("ierr"))
        }
        static func frameworkDylibURL(_ app: URL) -> URL {
            WeChatApp.binaryURL(app: app, relative: "Contents/Frameworks/wxkeep_runtime.dylib")
        }
        static let lcPath = "@executable_path/../Frameworks/wxkeep_runtime.dylib"

        /// 组件注入态探测（110 轮修）：tip/clone 写配置时组件未装则没有任何
        /// 读者——「≤30s 热生效」的效果主张空转（`runtime status` 才会揭穿）。
        /// 未装时改打「已保存，install 后生效」。
        static func runtimeInjected(app: URL) -> Bool {
            guard let data = try? Data(contentsOf: mainExecURL(app), options: .alwaysMapped)
            else { return false }
            return MachOInjector.isInjectedAnySlice(data: data, path: lcPath)
        }

        struct RuntimeHooks: ParsableCommand {
            static var _commandName: String { "hooks" }
            static let configuration = CommandConfiguration(
                abstract: "Refresh the hooks address table in runtime.json (effective on next WeChat launch)")
            @OptionGroup var options: Options
            mutating func run() throws {
                do {
                    let rows = try RuntimeConfig.mergeKnownHooks()
                    var builds: [String] = []
                    for r in rows where !builds.contains(r.build) { builds.append(r.build) }
                    print("✓ hooks: \(rows.count) 行（构建 \(builds.joined(separator: "/"))）")
                    // 141 轮 P3：只报实际写成的份（writePlist 部分失败时
                    // ⚠️ 已点名失败份——成功块不再把两份都列上）
                    let written = RuntimeConfig.hooksLastWrittenTargets.isEmpty
                        ? RuntimeConfig.configWriteTargets
                        : RuntimeConfig.hooksLastWrittenTargets
                    for u in written { print("  \(u.path)") }
                    print("  微信下次启动生效——已装运行时组件时无需重装 dylib")
                } catch {
                    print("⚠️ runtime.json hooks 写入失败: \(error.localizedDescription)")
                    throw error
                }
            }
        }

        struct RuntimeTip: ParsableCommand {
            static var _commandName: String { "tip" }
            static let configuration = CommandConfiguration(
                abstract: "Show / set the custom revoke tip text (validated against the render-layer skeleton contract)")
            @OptionGroup var options: Options

            @Argument(help: "Tip text, e.g. \"⚠️\" 撤回了一条消息 （省略 = 查看当前配置）")
            var text: String?

            @Option(help: "on: 自发撤回（「你撤回了一条消息」）也改写；off: 保持诚实反馈（默认）")
            var rewriteSelf: Mode?

            @Option(help: "on: 通用 keeptip（解析前清零 newmsgid，原消息保留，默认）；off: 撤回原生处理——V3 克隆实验的写点链（clone_message=on 时）需要 off 才触发")
            var keep: Mode?

            enum Mode: String, ExpressibleByArgument { case on, off }

            @Flag(help: "Remove tip_text (hook stays armed; universal keeptip unaffected)")
            var clear: Bool = false

            mutating func run() throws {
                if clear {
                    if text != nil || rewriteSelf != nil || keep != nil {
                        // --clear 与其它写动作互斥：早退分支会静默吞掉开关，
                        // 用户以为组合已生效（123 轮体检 P3——如实拒绝）。
                        throw ValidationError("--clear 不能与 tip 文案/--keep/--rewrite-self 同时使用")
                    }
                    let written = try RuntimeConfig.removeTip()
                    print("✓ tip_text 已移除（不影响 hook 武装状态：keep_message 通用 keeptip 不受影响）")
                    written.forEach { print("  \($0.path)") }
                    return
                }
                guard let text else {
                    if rewriteSelf != nil || keep != nil {
                        // 开关单独写（无需文案）：runtime tip --keep off 是克隆
                        // 实验文档指路的标准动作，必须有独立命令面。
                        let written = try RuntimeConfig.writeTip(
                            text: nil,
                            rewriteSelf: rewriteSelf.map { $0 == .on },
                            keep: keep.map { $0 == .on })
                        print("✓ 开关已写入（tip_text 不变）")
                        if let keep { print("  keep_message: \(keep == .on ? "on" : "off")") }
                        if let rewriteSelf { print("  rewrite_self: \(rewriteSelf == .on ? "on" : "off")") }
                        written.forEach { print("  \($0.path)") }
                        return
                    }
                    let tip = RuntimeConfig.readTip()
                    print("runtime.json: \(RuntimeConfig.configWriteTargets.map(\.path).joined(separator: "\n              "))")
                    print("tip_text:     \(tip.text ?? "<未配置（hook 只武装不改写）>")")
                    if let t = tip.text {
                        let (_, verdict) = RuntimeConfig.validateTip(t)
                        switch verdict {
                        case .ok: print("骨架校验:     ✓ 合规")
                        case .acceptedWithNotes(let notes): notes.forEach { print("骨架校验:     ⚠️ \($0)") }
                        case .rejected(let why): print("骨架校验:     ✗ \(why)")
                        }
                    }
                    print("rewrite_self: \(tip.rewriteSelf ? "on（自发撤回也改写）" : "off（自发撤回保持诚实反馈）")")
                    print("keep_message: \(tip.keepMessage ? "on（解析前清零 newmsgid，原消息保留）" : "off")")
                    print("设置示例:     wxkeep runtime tip '\"⚠️\" 撤回了一条消息'")
                    return
                }
                let (normalized, verdict) = RuntimeConfig.validateTip(text)
                switch verdict {
                case .rejected(let why):
                    throw ValidationError(why)
                case .acceptedWithNotes(let notes):
                    notes.forEach { print("⚠️ \($0)") }
                case .ok:
                    break
                }
                let written = try RuntimeConfig.writeTip(
                    text: normalized,
                    rewriteSelf: rewriteSelf.map { $0 == .on },
                    keep: keep.map { $0 == .on })
                print("✓ tip_text = \(normalized)")
                let selfOn = rewriteSelf.map { $0 == .on } ?? RuntimeConfig.readTip().rewriteSelf
                print("  rewrite_self: \(selfOn ? "on" : "off")")
                let keepOn = keep.map { $0 == .on } ?? RuntimeConfig.readTip().keepMessage
                print("  keep_message: \(keepOn ? "on" : "off")")
                written.forEach { print("  \($0.path)") }
                if RuntimeCommand.runtimeInjected(app: options.app) {
                    print("  （策略键 ≤30s 热生效——含 tip/开关；hooks 地址表仍需重启微信）")
                } else {
                    print("  ℹ︎ runtime 组件未安装——配置已保存，`wxkeep runtime install` 并启动微信后生效")
                }
            }
        }

        struct RuntimeStatus: ParsableCommand {
            static var _commandName: String { "status" }
            static let configuration = CommandConfiguration(
                abstract: "Show runtime injection / hooks / tip / evidence status")
            @OptionGroup var options: Options
            mutating func run() throws {
                try WeChatApp.validate(options.app)
                let main = RuntimeCommand.mainExecURL(options.app)
                let data = try Data(contentsOf: main, options: .alwaysMapped)
                let injected = MachOInjector.isInjectedAnySlice(data: data, path: lcPath)
                let dylib = RuntimeCommand.frameworkDylibURL(options.app)
                let dylibExists = FileManager.default.fileExists(atPath: dylib.path)
                let markerText = RuntimeConfig.readMarkerText()
                let markerExists = markerText != nil
                let active = injected && dylibExists
                print("LC_LOAD_DYLIB 注入: \(injected ? "是" : "否")")
                print("runtime dylib:     \(dylibExists ? "存在" : "缺失") (\(dylib.path))")
                // 版本门披露（141 轮）：装内 dylib 自标识 vs 本 CLI——错位=
                // 加固/修复未进装机面（138 轮 brew 0.2.17=pre-136 实弹）。
                if dylibExists {
                    if let inst = RuntimeCommand.installedDylibVersion(app: options.app) {
                        print("dylib 版本:        \(inst)"
                              + (inst == WxkeepVersion.current ? " ✓（与 CLI 同版）"
                                 : " ⚠️ ≠ CLI \(WxkeepVersion.current)——重装: `runtime remove && runtime install`"))
                    } else {
                        print("dylib 版本:        无自标识串（≤141 轮前旧件）⚠️ 重装: `runtime remove && runtime install`")
                    }
                }
                let markerLine = RuntimeCommand.runtimeMarkerLine(active: active, markerExists: markerExists)
                print("加载标记:          \(markerLine)")
                // 克隆共享面披露（108 轮）：克隆保留同款 entitlements → 与本体
                // 共用 App Group 容器（runtime.json/marker 双份都在那里）——
                // 下方全部证据是「最后启动的实例」的快照，remove 会一并清掉
                // 共享 marker。多实例并跑时计数互混，如实告知而非静默混淆。
                let clones = Clone.list(in: options.app.deletingLastPathComponent())
                    // 149 轮（lane1 P3）：--app 指向克隆体时把克隆自身滤掉——
                    // 此前「另有 N 个克隆」把 --app 自身计入（计数 +1 且点名
                    // 自己）。
                    .filter { $0.url.standardizedFileURL != options.app.standardizedFileURL }
                if !clones.isEmpty {
                    print("⚠️ 同目录另有 \(clones.count) 个 wxkeep 克隆（\(clones.map { $0.url.lastPathComponent }.joined(separator: "、"))）")
                    print("   克隆与本体共用 App Group 容器——hook 配置共享、marker/证据计数是最后启动实例的快照；")
                    print("   `runtime remove` 会清掉共享 marker（本体与克隆的启动证据一并消失，配置与注入态不受影响）。")
                }
                // runtime.json 在微信 App Group 容器（98 轮勘误：ad-hoc 装机
                // 进程内 Group 读写被拒，dylib 真读沙盒容器份——按 dylib 同序
                // 候选取进程有效配置），plist 格式——与 mergeKnownHooks 同源。
                let cfg = RuntimeConfig.effectiveConfigDict()
                if let hooks = cfg?["hooks"] as? [[String: Any]] {
                    let builds = Set(hooks.compactMap { $0["build"] as? String })
                        .sorted().joined(separator: "/")
                    print("hooks 地址表:      \(hooks.count) 行（\(builds)）")
                    let currentBuild = (try? WeChatApp.buildNumber(app: options.app)) ?? "?"
                    let rowsForBuild = hooks.filter { ($0["build"] as? String) == currentBuild }
                    let matchNote = rowsForBuild.isEmpty
                        ? "无地址行——hook 不会武装（新构建：升级 wxkeep（brew upgrade）后跑 `wxkeep runtime hooks` 写入新数据行）"
                        : "\(rowsForBuild.count) 行匹配（\(rowsForBuild.compactMap { $0["arch"] as? String }.joined(separator: "+"))）"
                    print("当前构建 \(currentBuild):    \(matchNote)")
                } else {
                    // 无 hooks 行 = runtime.json 从未写入（install/hooks 都没跑过）
                    // 或被清空——dylib 回落内置表（仅 270099 x64 兜底）。给出
                    // 实际修复动作而不是陈述现状。行数从 knownHooks 派生：
                    // 表会随新构建派生轮增长，硬编码数字必然漂移成谎报。
                    print("hooks 地址表:      无（dylib 回落内置表，仅 270099 x64 兜底）")
                    print("                   → 跑 `wxkeep runtime hooks` 写入全量 \(RuntimeConfig.knownHooks.count) 行地址表")
                }
                if let tip = cfg?["tip_text"] as? String, !tip.isEmpty {
                    print("自定义文案:        \(tip)")
                } else {
                    print("自定义文案:        未配置（无 tip_text 则 hook 只武装不改写）")
                }
                // 双份配置分歧告警（P1：叠加视图 vs dylib 首个可读文件选径的
                // 语义差——两份不一致时上面展示的叠加值可能不是进程真值）。
                if let divergence = RuntimeConfig.configDivergenceDescription() {
                    print("⚠️ \(divergence)")
                }
                // hook 实际武装状态来自 marker 的 mr2= 字段（dylib 每次启动
                // 回写）——「已启用」只代表注入在位；构建无匹配地址行/序言
                // 不符时 dylib 加载但 hook 不武装，必须显式区分。
                let armed = markerText?.contains("mr2=hook-armed") ?? false
                let hookState = RuntimeCommand.runtimeHookStateText(
                    active: active, markerExists: markerExists, armed: armed)
                print("hook 武装:         \(hookState)")
                // 改写证据计数（dylib 30s 周期回写 marker；微信重启归零——
                // 读到的是当前会话的最近快照）。组件不在位时是上次在装期的
                // 冻结数据，不再展示（上方加载标记行已注明历史快照在档）。
                // fires=完成改写次数、hits=「撤回」needle 命中（含自发跳过/
                // 超长放弃）、zero=newmsgid 清零次数（消息保留动作）。
                if active, let markerText {
                    func markerDigits(_ key: String) -> String? {
                        guard let r = markerText.range(of: "\(key)=") else { return nil }
                        let digits = markerText[r.upperBound...].prefix(while: \.isNumber)
                        return digits.isEmpty ? nil : String(digits)
                    }
                    func markerInt(_ key: String) -> String {
                        guard let r = markerText.range(of: "\(key)=") else { return "?" }
                        let digits = markerText[r.upperBound...].prefix(while: \.isNumber)
                        return digits.isEmpty ? "?" : String(digits)
                    }
                    print("hook 证据:         fires=\(markerInt("fires")) hits=\(markerInt("hits")) "
                        + "zero=\(markerInt("zero")) selfskip=\(markerInt("selfskip"))（本次启动累计，30s 粒度回写）")
                    // V3-M2 克隆证据（仅实验开启时可见非零——默认关时恒 0）
                    if let cloneCap = markerDigits("clone").flatMap({ Int($0) }), cloneCap > 0 {
                        let rows = markerDigits("clrow").flatMap({ Int($0) }) ?? 0
                        var line = "克隆实验:          clone=\(cloneCap) clmiss=\(markerInt("clmiss"))"
                        if rows > 0 {
                            line += " clrow=\(rows)（R4 写点挂点事件）"
                            if let len = markerDigits("cllastlen").flatMap({ Int($0) }), len > 0 {
                                line += " lastlen=\(len)B"
                            }
                            if let pairs = markerDigits("clpair").flatMap({ Int($0) }), pairs > 0 {
                                line += " clpair=\(pairs)（R5 配对完整记录）"
                            }
                            // R6 证据步（110 轮）：clsvc = [x19+0xb78] vtable 身份门
                            // 命中数——非零即「x19=consumer this + 成员服务对象」
                            // 运行时假设在真机成立（R6 接线的钥匙已到手）。
                            if let svc = markerDigits("clsvc").flatMap({ Int($0) }), svc > 0 {
                                line += " clsvc=\(svc)（R6 服务身份门命中）"
                            }
                        }
                        // R6 读路径接线（111 轮）：clkey=帧内 key 快照成功数、
                        // clhit=lookup+wrap 命中、clmissq=未命中/守卫退出、
                        // clget=getter 拿到 msg_obj、clinner=+0x6b0 行集合在位。
                        // 非零链 = 异步重查在真机全通——插入族接线（M4）前的
                        // 最后一道证据。
                        let rdLine = [("clkey", "key 快照"), ("clhit", "重查命中"),
                                      ("clmissq", "重查未中"), ("clget", "取到消息对象"),
                                      ("clinner", "行集合在位")]
                            .compactMap { key, label -> String? in
                                guard let v = markerDigits(key).flatMap({ Int($0) }), v > 0 else { return nil }
                                return "\(key)=\(v)（\(label)）"
                            }
                        if !rdLine.isEmpty {
                            print("克隆读路径:        " + rdLine.joined(separator: " ")
                                  + "（R6 异步重查；上限 32 次/进程）")
                        }
                        // M4 插入链（113 轮 R8）：clpub=publisher 形态探针成功数
                        //（bootlog r8pub 行携带 subvt/msgvt 切片偏移——publisher
                        // 认证值与容器合同的派生输入）；clins=插入调用数
                        //（认证门与容器合同落地前恒 0）。
                        let insLine = [("clpub", "publisher 探针"), ("clins", "插入调用")]
                            .compactMap { key, label -> String? in
                                guard let v = markerDigits(key).flatMap({ Int($0) }), v > 0 else { return nil }
                                return "\(key)=\(v)（\(label)）"
                            }
                        if !insLine.isEmpty {
                            print("克隆插入链:        " + insLine.joined(separator: " ")
                                  + "（M4；认证门待 clpub 证据派生）")
                        }
                        // 124 轮事件池健康面：cldrop=池满丢弃（消费滞后 ≥256——
                        // 撤回事件频率下不可达）、clgap=票洞（同槽双占覆盖）。
                        // 正常态恒 0；非零 = 池行为异常的诚实信号（连同 bootlog
                        // 一起反馈）。
                        let poolDrop = markerDigits("cldrop").flatMap({ Int($0) }) ?? 0
                        let poolGap = markerDigits("clgap").flatMap({ Int($0) }) ?? 0
                        if poolDrop > 0 || poolGap > 0 {
                            print("克隆事件池:        cldrop=\(poolDrop) clgap=\(poolGap)（正常态恒 0；非零请连同 boot.log 反馈）")
                        }
                        line += "（M2 原型缝+R6 读链+M4 探针；clmiss=插入未激活的丢弃计数，非故障）"
                        print(line)
                    }
                    if let cfg = markerDigits("cfg").flatMap({ Int($0) }), cfg > 0 {
                        let t = Date(timeIntervalSince1970: TimeInterval(cfg))
                        let df = DateFormatter(); df.dateFormat = "HH:mm:ss"
                        print("配置戳:            \(df.string(from: t))（热重载已应用的 runtime.json mtime）")
                    }
                    // cfg_hash（V4 需求 3）：marker 携带已应用配置内容的指纹。
                    // 与当前候选配置文件实算指纹对比（98 轮：双文件语境下进程
                    // 可能读 Group 或容器 AS 任一份——任一候选匹配即视为一致，
                    // 全部不匹配才告警）。mtime 可被 touch -r 还原，内容指纹
                    // 不能。
                    if let r = markerText.range(of: "cfgh=") {
                        let hex = markerText[r.upperBound...].prefix(16)
                            .filter { $0.isHexDigit }
                        if hex.count == 16 {
                            let hashes = RuntimeConfig.configContentHashes()
                            let match = hashes.first { String(format: "%016llx", $0.hash) == hex }
                            let same: Bool? = hashes.isEmpty ? nil : (match != nil)
                            let detail = match.map { "（与 \($0.url.lastPathComponent) 所在份一致）" }
                                ?? hashes.map { String(format: "%016llx", $0.hash) }
                                    .joined(separator: "/")
                            print("配置指纹:          \(hex)"
                                + (same == true ? "\(detail)"
                                   : same == false ? " ≠ 候选配置 \(detail)"
                                     + "——变更待 30s 热重载应用或 marker 陈旧"
                                   : "（候选配置不可读）"))
                        }
                    }
                    // 诊断位判读（77 续）：install-fail 时 istep/ierr 指明
                    // mmap(1)/页改写(2) 与 errno——macOS 27 W^X 排障的钥匙。
                    if let decode = RuntimeCommand.markerStatusDecode(markerText) {
                        if let flags = decode.flags {
                            var line = "hook 诊断:         status=\(decode.status)（\(flags.joined(separator: "+"))）"
                            if flags.contains("install-fail") {
                                line += "——istep=\(decode.installStep.map(String.init) ?? "?") "
                                    + "errno=\(decode.installErrno.map(String.init) ?? "?")"
                                    + "（istep 1=mmap 蹦床 2=目标页改写；errno 13=W^X 拒写）"
                            } else if flags.contains("armed") && flags.contains("uuid-mismatch") {
                                // 143 轮 B-P2-5：健康机（armed+fires 正常）上
                                // 「uuid-mismatch」与已武装并排出现会读成「坏」
                                // ——位域本义是多行地址表扫描的常态残留。
                                line += "——uuid-mismatch 为多行地址表扫描的正常痕迹（非故障）"
                            }
                            print(line)
                        } else {
                            print("hook 诊断:         status=\(decode.status)（旧编码 dylib 写出，"
                                + "重启微信后 marker 更新为新编码）")
                        }
                    }
                }
                let state = active ? (markerExists ? "已启用" : "已注入（启动微信后生效）") : "未启用"
                print("整体:              \(state)")
            }
        }

        /// 计数签名校准（137 轮方案 v2）：把「一场冒烟」压缩成一条命令——
        /// 快照 → 开窗（用户做一次真实撤回）→ 快照 → 面别判读。
        /// 第一性原理拆解（ROADMAP 137 节）：真实撤回事件的唯一不可合成
        /// 产出 = 渲染层肉眼结果（机读代理 = 产品面计数）；仪器校准与 M4
        /// 采样面随同一事件自动落账（此前要 N 场 ad-hoc drive 脚本）。
        /// 合成触发边界如实登记：hook 门是字节 needle（内容可合成），但
        /// parse 直驱注入被 R11 诚实边界①阻塞（args[0]/x0 语义未证——假
        /// 对象入 parse 体即崩），见 RUNTIME-DESIGN「R18 合成触发边界」。
        struct RuntimeCalibrate: ParsableCommand {
            static var _commandName: String { "calibrate" }
            static let configuration = CommandConfiguration(
                abstract: "Counters signature calibration: snapshot → event window → delta verdict (机读 JSON)")
            @OptionGroup var options: Options
            /// 观测窗秒数（默认 300s——一次撤回 + 余量）
            @Flag(name: .long, help: "机读 JSON 输出（账本管道用）")
            var json: Bool = false
            @Option(name: .long, help: "窗口秒数")
            var window: Int = 300
            @Option(name: .long, help: "样本标签（入 JSON；如 smoke-20261115）")
            var label: String?

            mutating func run() throws {
                try WeChatApp.validate(options.app)
                let main = RuntimeCommand.mainExecURL(options.app)
                let data = try Data(contentsOf: main, options: .alwaysMapped)
                let injected = MachOInjector.isInjectedAnySlice(data: data, path: lcPath)
                let dylibExists = FileManager.default.fileExists(
                    atPath: RuntimeCommand.frameworkDylibURL(options.app).path)
                let active = injected && dylibExists
                let beforeText = RuntimeConfig.readMarkerText()
                guard active, let beforeText else {
                    throw ValidationError(
                        "runtime 组件未在位或 marker 不存在——先 `wxkeep runtime install` 并启动微信；"
                        + "历史快照（组件已移除）不参与校准（计数冻结无事件语义）")
                }
                // 141 轮 P3：窗值负/零=立即假判读（与真实 no-event 不可区分），
                // 拒收；微信未运行=计数永不增长，前置告知（原先是沉默 5 分钟
                // 后误导性的 no-event）。148 轮 P3：上界 1h——误敲
                // --window 999999999 此前会沉默挂起天数级。
                guard window > 0 else {
                    throw ValidationError("--window 须为正秒数（got \(window)）")
                }
                guard window <= 3600 else {
                    throw ValidationError("--window 上限 3600 秒（got \(window)）——一次撤回 + 余量通常 300s 足够")
                }
                if !WeChatApp.isRunning(app: options.app) {
                    throw ValidationError(
                        "微信未运行——marker 计数不会增长，校准必得误导性的 no-event 判读。"
                        + "先启动微信再跑本命令。")
                }
                let before = RuntimeCommand.parseCounters(beforeText)
                if !json {
                    print("校准窗开启（\(window)s）——现在做一次真实撤回（他号 → 本机 \(options.app.lastPathComponent)）")
                    print("before: " + RuntimeCommand.calibrationCounters
                        .map { "\($0.key)=\(before[$0.key] ?? 0)" }.joined(separator: " "))
                }
                // 进度心跳（30s 一拍——5 分钟纯沉默会被当成卡死）
                var elapsed = 0
                while elapsed < window {
                    let slice = min(30, window - elapsed)
                    Thread.sleep(forTimeInterval: TimeInterval(slice))
                    elapsed += slice
                    if !json, elapsed < window {
                        print("  … 校准中 \(elapsed)s/\(window)s（marker 30s 粒度回写）")
                    }
                }
                let afterText = RuntimeConfig.readMarkerText()
                let after = RuntimeCommand.parseCounters(afterText)
                let verdict = RuntimeCommand.calibrationVerdict(before: before, after: after)
                if json {
                    // 机读账本：before/after/delta 全量 + 结构化判读（证据族管道）
                    var delta: [String: Int] = [:]
                    for (key, _, _) in RuntimeCommand.calibrationCounters {
                        delta[key] = (after[key] ?? 0) - (before[key] ?? 0)
                    }
                    let obj: [String: Any] = [
                        "label": label ?? "",
                        "window_s": window,
                        "app": options.app.path,
                        "before": before,
                        "after": after,
                        "delta": delta,
                        "summary": verdict.summary,
                        "product_proven": verdict.productProven,
                        "instrument_sampled": verdict.instrumentSampled,
                        "marker_reset": verdict.reset,
                        "captured_at": ISO8601DateFormatter().string(from: Date()),
                    ]
                    let jsonData = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .prettyPrinted])
                    print(String(decoding: jsonData, as: UTF8.self))
                } else {
                    print("after:  " + RuntimeCommand.calibrationCounters
                        .map { "\($0.key)=\(after[$0.key] ?? 0)" }.joined(separator: " "))
                    print("------ 判读 ------")
                    verdict.lines.forEach { print($0) }
                    print("summary: \(verdict.summary)（product=\(verdict.productProven) instrument=\(verdict.instrumentSampled) reset=\(verdict.reset)）")
                }
                if verdict.reset { throw ExitCode(2) }
            }
        }

        /// runtime dylib 搜索序（返回候选列表，第一个存在者胜出）：
        /// 1. 显式 --dylib（绝对或相对 cwd）
        /// 2. 环境变量 WXKEEP_RUNTIME_DYLIB
        /// 3. brew 布局：<Cellar>/wxkeep/<v>/lib/libwxkeep_runtime.dylib
        ///    （/usr/local/bin/wxkeep 是符号链接，resolve 后 ../lib 命中）
        /// 4. 可执行文件同目录（随手放置）
        /// 5. 开发构建：cwd/.build/release/
        static func dylibSearchOrder(
            explicit: String?, env: String?, exePath: String, cwd: String
        ) -> [String] {
            var c: [String] = []
            // tilde 展开：引号传入的 ~/… 路径不展开必报「dylib 未找到」
            // （与 --app/--config/--signatures 同款处理，100 轮收口项）。
            if let explicit, !explicit.isEmpty { c.append(PathUtil.expandTilde(explicit)) }
            if let env, !env.isEmpty { c.append(PathUtil.expandTilde(env)) }
            let bin = URL(fileURLWithPath: exePath).resolvingSymlinksInPath()
                .deletingLastPathComponent()
            c.append(bin.deletingLastPathComponent()
                .appendingPathComponent("lib/libwxkeep_runtime.dylib").path)
            c.append(bin.appendingPathComponent("libwxkeep_runtime.dylib").path)
            // macOS 27 SDK 的 Foundation：相对 URL 的 .path 不再并入 base
            // （实测返回 "/.build/…"，cwd 前缀丢失）——先落成绝对 URL 再取 path。
            c.append(URL(fileURLWithPath: cwd)
                .appendingPathComponent(".build/release/libwxkeep_runtime.dylib").path)
            return c
        }

        static func resolveDylibPath(explicit: String?) -> String? {
            dylibSearchOrder(
                explicit: explicit,
                env: ProcessInfo.processInfo.environment["WXKEEP_RUNTIME_DYLIB"],
                exePath: ExecutablePath.current(),
                cwd: FileManager.default.currentDirectoryPath
            ).first { FileManager.default.fileExists(atPath: $0) }
        }

        /// dylib 版本门（141 轮）：dylib 二进制内的自标识串
        /// "WXKEEP_DYLIB_VERSION=<semver>"（runtime.m wxkeep_dylib_version_tag，
        /// __TEXT __cstring 段原样可扫）。返回 nil = 串缺席（构建过旧——
        /// 门加入前/异常产物）。138 轮实弹教训：brew 0.2.17 在役而 CLI 已
        /// 前行一个版本，装机面错位只能靠人工登记发现——装前扫描比对收口。
        static func dylibVersionTag(of data: Data) -> String? {
            let needle = Data("WXKEEP_DYLIB_VERSION=".utf8)
            guard !data.isEmpty, !needle.isEmpty else { return nil }
            let n = needle.count
            guard data.count >= n else { return nil }
            // 首块匹配（Data.range(of:) 全文件扫；340MB fat dylib 实测可承受
            // ——install 面本来就有多次全量读，MachImage 复用已在 136 续②）
            guard let r = data.range(of: needle) else { return nil }
            var end = r.upperBound
            while end < data.count {
                let b = data[end]
                if b == 0 || b == 0x0a { break }
                end += 1
                if end - r.upperBound > 31 { return nil }   // 越界长度=不是 semver 形态
            }
            let v = String(data: data[r.upperBound..<end], encoding: .utf8) ?? ""
            return v.isEmpty ? nil : v
        }

        /// 装内 dylib 的版本读回（未装/不可读返回 nil）。
        static func installedDylibVersion(app: URL) -> String? {
            let url = WeChatApp.binaryURL(app: app, relative: "Contents/Frameworks/wxkeep_runtime.dylib")
            guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
            return dylibVersionTag(of: data)
        }

        // MARK: - 能力探针（93 轮）

        /// 探针输出解析：三行 key=<int>（缺行=缺项）。153 轮 lane① F8：
        /// 删除死代码正则路径（定义后仅一次丢弃式调用，真正解析走前缀
        /// 循环——此前会误导后来者以为输出按正则合同校验）。
        static func parseProbeOutput(_ text: String) -> (mprotect: Int?, remap: Int?, jit: Int?) {
            var m: Int?, rp: Int?, j: Int?
            for line in text.split(separator: "\n") {
                if line.hasPrefix("mprotect_direct=") { m = Int(line.dropFirst("mprotect_direct=".count)) }
                if line.hasPrefix("remap_cow=") { rp = Int(line.dropFirst("remap_cow=".count)) }
                if line.hasPrefix("jit_write=") { j = Int(line.dropFirst("jit_write=".count)) }
            }
            return (m, rp, j)
        }

        /// 判定（纯函数）：「可武装」要求既有签名代码页存在一条可写化路径
        /// （mprotect 直写或 vm_remap COW）——MAP_JIT 新区可写不算（那是
        /// 新分配区，runtime 阶梯需要的是改写既有页）。
        static func probeVerdict(mprotect: Int?, remap: Int?) -> String {
            guard let m = mprotect, let r = remap else { return "inconclusive" }
            if m == 0 || r == 0 { return "writable" }
            return "blocked"
        }

        /// entitlements 过滤：只保留 CS 策略面键（allow-jit 等）。剥掉
        /// app-sandbox/application-identifier/application-groups/
        /// keychain-access-groups——带这些键重签临时件会触发沙盒容器绑定
        /// 校验（AppEx 副本 libsecinit .cold.9 崩溃同源），而 W^X 策略面
        /// 由 CS 键决定，沙盒键与写化能力无关。
        static func csOnlyEntitlements(_ xml: String) -> String? {
            guard let data = xml.data(using: .utf8),
                  let obj = try? PropertyListSerialization.propertyList(
                      from: data, options: [], format: nil) as? [String: Any]
            else { return nil }
            let keep = obj.filter {
                guard let k = $0.key as String? else { return false }
                return k.hasPrefix("com.apple.security.cs.")
                    || k == "com.apple.security.get-task-allow"
            }
            guard !keep.isEmpty, let out = try? PropertyListSerialization.data(
                fromPropertyList: keep, format: .xml, options: 0)
            else { return nil }
            return String(data: out, encoding: .utf8)
        }

        /// 定位 wxprobe 探针件：exe 同目录 → ../libexec（brew 布局）→
        /// .build/release → .build/debug。
        /// brew 符号链接（/opt/homebrew/bin/wxkeep → Cellar）必须先解析——
        /// 未解析的 ../libexec 落在 /opt/homebrew/libexec（brew 从不把
        /// libexec 链出去），探针永远找不到（与 dylibSearchOrder 同序修正）。
        static func locateWxprobe() -> URL? {
            let fm = FileManager.default
            var exeDirs = [
                // 解析后的真实目录（brew Cellar 布局命中 ../libexec）——
                // 146 轮 P1-1：经 ExecutablePath 解析，PATH 裸名调用不再
                // 相对 cwd 误指。
                URL(fileURLWithPath: ExecutablePath.current())
                    .resolvingSymlinksInPath().deletingLastPathComponent(),
            ]
            // 未解析目录（手工并排放置 / PATH 直装场景）——argv[0] 是裸名
            // （PATH 调用）时无未解析目录可言，跳过（旧形态会把 cwd 误当
            // exe 目录）。
            if let argv0 = CommandLine.arguments.first, argv0.contains("/") {
                exeDirs.append(URL(fileURLWithPath: argv0).deletingLastPathComponent())
            }
            var cands: [URL] = []
            for dir in exeDirs {
                cands.append(dir.appendingPathComponent("wxprobe"))
                cands.append(dir.appendingPathComponent("../libexec/wxprobe"))
            }
            cands.append(URL(fileURLWithPath: "wxprobe"))
            for dir in exeDirs {
                cands.append(dir.appendingPathComponent("../../release/wxprobe"))
                cands.append(dir.appendingPathComponent("../../debug/wxprobe"))
            }
            return cands.first { fm.isExecutableFile(atPath: $0.path) }
        }

        /// 跑能力探针：拷贝 wxprobe 到临时目录 → 以微信主程序提取的
        /// CS 面 entitlements 重签 → 运行 → 解析判定。
        /// 返回 (verdict, 详述行)；探针件缺失 = (nil, 说明)。
        @discardableResult
        static func runCapabilityProbe(app: URL) throws -> (verdict: String?, lines: [String]) {
            guard let probeSrc = locateWxprobe() else {
                return (nil, ["ℹ︎ wxprobe 探针件不在搜索路径——跳过能力探针（决定性判读仍以装后 marker 为准）"])
            }
            let main = mainExecURL(app)
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("wxkeep-probe-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmp) }
            let probeCopy = tmp.appendingPathComponent("wxprobe")
            try FileManager.default.copyItem(at: probeSrc, to: probeCopy)

            // 提取微信主程序 entitlements（DER 输出回落 --entitlements :-）
            var entOut = Shell.run("/usr/bin/codesign",
                                   ["-d", "--entitlements", ":-", main.path])
            var csXml: String?
            if entOut.status == 0, entOut.stdout.contains("<") {
                csXml = csOnlyEntitlements(entOut.stdout)
            }
            if let csXml {
                let plist = tmp.appendingPathComponent("ent.plist")
                try csXml.write(to: plist, atomically: true, encoding: .utf8)
                _ = Shell.run("/usr/bin/codesign",
                              ["-f", "-s", "-", "--entitlements", plist.path, probeCopy.path])
            } else {
                _ = Shell.run("/usr/bin/codesign", ["-f", "-s", "-", probeCopy.path])
            }
            let r = Shell.run(probeCopy.path, [])
            guard r.status == 0 else {
                return (nil, ["ℹ︎ 探针运行异常（exit \(r.status)）——能力未知，决定性判读以装后 marker 为准"])
            }
            let parsed = parseProbeOutput(r.stdout)
            let verdict = probeVerdict(mprotect: parsed.mprotect, remap: parsed.remap)
            var lines = [
                "  mprotect 直写: \(parsed.mprotect.map { $0 == 0 ? "允许(0)" : "拒绝(errno \($0))" } ?? "缺项")",
                "  vm_remap COW:  \(parsed.remap.map { $0 == 0 ? "允许(0)" : "拒绝(kr \($0))" } ?? "缺项")",
                "  MAP_JIT 写相:  \(parsed.jit.map { $0 == 0 ? "允许(诊断面——不构成可武装)" : "拒绝" } ?? "缺项")",
            ]
            switch verdict {
            case "blocked":
                lines.append("  ⇒ 判定: 本机策略禁止进程内写化签名代码页——runtime 无法武装"
                    + "（frida#3752 同根因；T4/T5 机械终审复确认）")
            case "writable":
                lines.append("  ⇒ 判定: 存在可写化路径——runtime 可尝试武装")
            default:
                lines.append("  ⇒ 判定: 探针输出不完整——能力未知")
            }
            return (verdict, lines)
        }

        /// V3-M2 克隆实验开关（docs/V3-CHARTER.md M2）：clone_message 键的
        /// CLI 面。M2-R5=配置通道+hook 捕获+写点捕获+msgid↔content 配对+
        /// marker 证据；插入调用在认证值+容器合同（M4/R9）落地前恒惰性——机制
        /// 真实驱动且可证惰性（clmiss= 即证据位），实验开启对消息链零作用面。
        struct RuntimeClone: ParsableCommand {
            static var _commandName: String { "clone" }
            static let configuration = CommandConfiguration(
                abstract: "V3 clone experiment switch (default off; capture/pair/read-chain wired, insert activation pending M4 auth+container)")
            @OptionGroup var options: Options

            enum Action: String, ExpressibleByArgument { case status, on, off }
            @Option(help: "status (default) / on / off")
            var action: Action = .status

            mutating func run() throws {
                switch action {
                case .status:
                    let cfg = RuntimeConfig.effectiveConfigDict()
                    let on = (cfg?["clone_message"] as? Bool) ?? false
                    print("clone_message: \(on ? "on（实验：XML 捕获 + 写点 content 捕获 + msgid↔content 配对）" : "off（默认）")")
                    if let marker = RuntimeConfig.readMarkerText() {
                        func digits(_ key: String) -> Int? {
                            guard let r = marker.range(of: "\(key)=") else { return nil }
                            let d = marker[r.upperBound...].prefix(while: \.isNumber)
                            return d.isEmpty ? nil : Int(d)
                        }
                        if let cap = digits("clone"), let miss = digits("clmiss"),
                           cap > 0 || miss > 0 {
                            var line = "hook 证据:       clone=\(cap)（捕获派发） clmiss=\(miss)（插入未激活——机制在跑且惰性的证明）"
                            if let rows = digits("clrow"), rows > 0 {
                                line += " clrow=\(rows)（写点挂点事件）"
                            }
                            if let pairs = digits("clpair"), pairs > 0 {
                                line += " clpair=\(pairs)（msgid↔content 配对完整记录）"
                            }
                            if let svc = digits("clsvc"), svc > 0 {
                                line += " clsvc=\(svc)（R6 服务身份门命中——consumer this 钥匙实证）"
                            }
                            print(line)
                            // R6 读路径证据（111 轮）：clkey/clhit/clmissq/clget/clinner
                            let rd = [("clkey", "key 快照"), ("clhit", "重查命中"),
                                      ("clmissq", "重查未中"), ("clget", "取到消息对象"),
                                      ("clinner", "行集合在位")]
                                .compactMap { key, label -> String? in
                                    guard let v = digits(key), v > 0 else { return nil }
                                    return "\(key)=\(v)（\(label)）"
                                }
                            if !rd.isEmpty {
                                print("读路径证据:      " + rd.joined(separator: " ") + "（R6 异步重查接线）")
                            }
                            // M4 插入链证据（R8）：clpub=publisher 形态探针
                            //（bootlog r8pub 行携带 subvt/msgvt 偏移——认证值
                            // 派生输入）；clpubm=认证门命中（pub_vt 行在位
                            // 时的判定计数）；clins=插入调用（认证+容器合同
                            // 前恒 0）。
                            let ins = [("clpub", "publisher 探针"), ("clpubm", "认证门命中"),
                                       ("clins", "插入调用")]
                                .compactMap { key, label -> String? in
                                    guard let v = digits(key), v > 0 else { return nil }
                                    return "\(key)=\(v)（\(label)）"
                                }
                            if !ins.isEmpty {
                                print("插入链证据:      " + ins.joined(separator: " ")
                                      + "（M4；bootlog r8pub/r9pub 行=认证值+容器候选派生输入：微信容器 tmp/wxkeep-boot.log）")
                            }
                            // clpub=0 三义性消歧（113 轮体检）：读链已通（clget>0）
                            // 而探针零计数 = 插入表未武装或 [svc+8] 链断——
                            // 引导查 bootlog 的 clone-ins 武装行，不留死胡同。
                            if let get = digits("clget"), get > 0,
               (digits("clpub") ?? 0) == 0 {
                                print("                 ℹ︎ clget>0 而 clpub=0——插入表未武装（clone-ins 身份门失配）"
                                      + "或 svc 订阅者链断；查微信容器 tmp/wxkeep-boot.log 的 clone-ins 行")
                            }
                        }
                    }
                    // 体检第六轮 P3：未装 runtime 组件时实验状态宣称会变死胡同
                    //——组件面如实提示（与 .on 分支同款指引）。
                    if !RuntimeCommand.runtimeInjected(app: options.app) {
                        print("ℹ︎ runtime 组件未安装——上述接线以 `wxkeep runtime install` 装机后才在微信内生效")
                    }
                    print("实验状态:        M2-R6+读路径接线+M4 插入表（捕获/写点/配对/服务身份/异步重查/插入 ABI 全在位）；")
                    print("                 插入激活剩两步：publisher 认证值（clpub 证据派生）+ 容器合同（R9 RE）——")
                    print("                 两者落地前克隆不产生任何消息副作用（探针-only，clins= 恒 0）。")
                    print("                 推荐组合：keep_message 保持缺省开（真共存实验需显式关 keep 后单独开 clone）。")
                case .on:
                    let written = try RuntimeConfig.writeCloneMessage(true)
                    print("✓ clone_message = on（捕获/写点/配对/读链重查/M4 探针——插入未激活，无消息副作用）")
                    written.forEach { print("  \($0.path)") }
                    if RuntimeCommand.runtimeInjected(app: options.app) {
                        // 版本门（141 轮）：在役 dylib 版本读回比对——旧件
                        //（≤141 轮前）keyctor 链有真机崩溃史（140 续③），
                        // 开 clone 前必须重装到当前版。**无自标识串 = pre-141
                        // 旧件本体**（版本串 141 轮才引入——恰是最危险的
                        // 人群），与错版同告警。
                        switch RuntimeCommand.installedDylibVersion(app: options.app) {
                        case .some(let inst) where inst == WxkeepVersion.current:
                            print("  （dylib \(inst) 在役 ✓；≤30s 热生效；R6 证据步 clsvc= 需重启微信后撤回一次可见）")
                        case .some(let inst):
                            print("  ⚠️ 在役 dylib 自标识 \(inst) ≠ 本 CLI \(WxkeepVersion.current)——"
                                  + "先 `wxkeep runtime remove && wxkeep runtime install` 重装再开实验："
                                  + "旧件 keyctor 链在异步重查时有真机崩溃风险（140 续③）")
                        case .none:
                            print("  ⚠️ 在役 dylib 无版本自标识（141 轮前旧件）——"
                                  + "先 `wxkeep runtime remove && wxkeep runtime install` 重装再开实验："
                                  + "旧件 keyctor 链在异步重查时有真机崩溃风险（140 续③）")
                        }
                    } else {
                        print("  ℹ︎ runtime 组件未安装——配置已保存，`wxkeep runtime install` 并启动微信后生效")
                    }
                case .off:
                    let written = try RuntimeConfig.writeCloneMessage(false)
                    print("✓ clone_message = off")
                    written.forEach { print("  \($0.path)") }
                }
            }
        }

        struct RuntimeProbe: ParsableCommand {
            static var _commandName: String { "probe" }
            static let configuration = CommandConfiguration(
                abstract: "Probe whether in-process code-page writes are possible on this OS (runtime go/no-go)")
            @OptionGroup var options: Options
            mutating func run() throws {
                try WeChatApp.validate(options.app)
                print("== runtime 能力探针（微信同款 CS entitlements 重签后实测）==")
                let (verdict, lines) = try RuntimeCommand.runCapabilityProbe(app: options.app)
                for l in lines { print(l) }
                if verdict == "blocked" {
                    print("结论：runtime 无法武装（详见 RUNTIME-DESIGN 92 轮节）。"
                        + "复活唯一路线=安装期磁盘改入口（独立建设轮）。")
                    throw ExitCode(1)
                }
            }
        }

        struct RuntimeInstall: ParsableCommand {
            static var _commandName: String { "install" }
            static let configuration = CommandConfiguration(abstract: "Install the runtime dylib into WeChat (requires WeChat quit)")
            @OptionGroup var options: Options
            @Option(help: "Path of the built libwxkeep_runtime.dylib (default: search brew lib/ → exe dir → .build/release)")
            var dylib: String?
            @Flag(name: .long, help: "Install even when the capability probe says blocked (policy-change expectations)")
            var force: Bool = false
            mutating func run() throws {
                try WeChatApp.validate(options.app)
                if WeChatApp.isRunning(app: options.app) {
                    throw WeChatApp.AppError.running   // 143 B-P3-3：与 patch/restore 同档（⌘Q+等待指引+自查命令）
                }
                // 能力探针（93 轮）：blocked = 进程内武装不可能（T4/T5 机械
                // 定案）。94 轮 T6 起 blocked 不再拦 install——入口补丁
                // （磁盘预置跳板+dylib 数据写 SLOT）是被批准的武装路线；
                // 仅当「探针 blocked 且入口补丁也不可用」时才默认中止。
                let (verdict, probeLines) = try RuntimeCommand.runCapabilityProbe(app: options.app)
                for l in probeLines { print(l) }
                if verdict == "blocked" {
                    // 措辞后置到 entrySlotOK 判定（110 轮修）：blocked 即宣布
                    // 「走 T6 路线」，而入口补丁不可用时几十行后又中止——同一
                    // 输出自相矛盾。这里只陈述事实。
                    print("ℹ︎ 进程内武装不可用——将尝试入口补丁路线（T6，需 arm64 hooks 行）")
                }
                let fm = FileManager.default
                guard let dylib = resolveDylibPath(explicit: dylib) else {
                    throw ValidationError(
                        "runtime dylib 未找到。搜索序：--dylib 显式路径 → $WXKEEP_RUNTIME_DYLIB → "
                        + "brew lib/ → 可执行文件同目录 → .build/release/。"
                        + "brew 用户升级到 ≥0.2.0 后自带；源码用户先 swift build -c release")
                }
                print("dylib 来源: \(dylib)")
                // 版本门（141 轮）：装进去的 dylib 必须带与本 CLI 同版的自
                // 标识串——缺串（门加入前的旧构建）或错版（.build/brew 残留
                // 旧件）都拒装。错位 dylib 装面=加固不生效且难察觉（138 轮
                // brew 0.2.17=pre-136 实弹），收口为装前硬门。alwaysMapped
                //（mmap 零拷贝——340MB fat 件的既有全量读纪律，136 续②）。
                guard let dylibData = try? Data(contentsOf: URL(fileURLWithPath: dylib),
                                                options: .alwaysMapped),
                      !dylibData.isEmpty else {
                    throw ValidationError("runtime dylib 不可读：\(dylib)")
                }
                let tag = dylibVersionTag(of: dylibData)
                guard let v = tag, v == WxkeepVersion.current else {
                    throw ValidationError(
                        "runtime dylib 版本错位（找到 \(tag.map { "自标识 \($0)" } ?? "无自标识串")，"
                        + "本 CLI 是 \(WxkeepVersion.current)）——先重建/升级 dylib 再装："
                        + "源码用户 `swift build -c release`；brew 用户 `brew upgrade wxkeep`。"
                        + "拒装原因：错位 dylib 缺当前版本的加固与修复"
                        + "（141 轮 keyctor 移除=崩溃面修复，旧件在 clone_message=on 时有真机崩溃风险）")
                }
                print("dylib 版本: \(v) ✓")

                // T6 入口补丁可行性预检（只读，重排于任何写之前）：blocked 门
                // 必须在主程序 LC 注入之前裁决——否则「blocked 且入口补丁不可
                // 用」的默认中止会发生在 LC 已写入之后，留下「有 LC 无 dylib」
                // 的必崩混合态（回滚缺失 = 启动即 dyld Library not loaded）。
                let wechatDylibURL = WeChatApp.binaryURL(app: options.app, relative: "Contents/Resources/wechat.dylib")
                let build = try WeChatApp.buildNumber(app: options.app)
                var entrySlotPlan: EntrySlot.Plan?
                var entrySlotIdempotent = false
                var entrySlotHookOff: UInt64 = 0
                // V3-M2 克隆第二挂点（seam B，105 轮定案）：行带 clone_* 字段
                // 时与主 hook 同装——第二 SLOT（slotIndex 1）、独立 expected 门。
                // 行不带 = 单点安装（旧行向后兼容，零行为差）。
                var cloneSlotPlan: EntrySlot.Plan?
                var cloneSlotIdempotent = false
                var cloneSlotHookOff: UInt64 = 0
                // R14 第三挂点（consumer_main 直挂）：与克隆点同级的独立失败面
                var cmSlotPlan: EntrySlot.Plan?
                var cmSlotIdempotent = false
                var cmSlotHookOff: UInt64 = 0
                // R15 第四挂点（lookup 直挂）：rd 组在即装
                var luSlotPlan: EntrySlot.Plan?
                var luSlotIdempotent = false
                var luSlotHookOff: UInt64 = 0
                do {
                    if let row = RuntimeConfig.knownHooks.first(where: {
                        $0.build == build && $0.arch == "arm64" }) {
                        guard let hookOff = Wxkeep.strictHexVA(row.hook_off) else {
                            throw ValidationError("hooks 行 hook_off 非法: \(row.hook_off)（build \(row.build)）")
                        }
                        entrySlotHookOff = hookOff
                        // 单实例复用（136 轮评审 P3）：四挂点预检此前各自构造
                        // MachImage——对 340MB 级 wechat.dylib 合计 ≥9 次全量读
                        //（主/克隆/lu/cm 的 detect+plan）。装载一次注入复用，
                        // 同一文件同一快照，语义等价纯性能。
                        let slotImage = try MachImage(file: wechatDylibURL, arch: .arm64)
                        if EntrySlot.detectPatched(image: slotImage, hookOff: hookOff) != nil {
                            // 幂等：入口补丁已在位（重复 install）——无需重写
                            entrySlotIdempotent = true
                        } else {
                            entrySlotPlan = try EntrySlot.planArm64(
                                image: slotImage, hookOff: hookOff,
                                expectedHex: row.expected)
                        }
                        if let cOffHex = row.clone_hook_off, let cExp = row.clone_expected {
                            // 克隆第二挂点独立失败面（111 轮修）：主 slot 计划
                            // 成功而 clone 计划失败（写点字节漂移/尾部填充不足）
                            // 时，此前吞进同一个 catch——输出「按未补丁路径诊断」
                            // 与随后照写主 slot 自相矛盾，且 clone 挂点静默缺失
                            //（M2 实验证据 clsvc/clrow 无源）。分报：主 hook 不
                            // 受影响，克隆入口补丁未装 + 补装动作。
                            do {
                                guard let cOff = Wxkeep.strictHexVA(cOffHex) else {
                                    throw ValidationError("hooks 行 clone_hook_off 非法: \(cOffHex)（build \(row.build)）")
                                }
                                cloneSlotHookOff = cOff
                                if EntrySlot.detectPatched(image: slotImage, hookOff: cOff) != nil {
                                    cloneSlotIdempotent = true
                                } else {
                                    cloneSlotPlan = try EntrySlot.planArm64(
                                        image: slotImage, hookOff: cOff,
                                        expectedHex: cExp, slotIndex: 1)
                                }
                            } catch {
                                print("ℹ︎ clone 挂点: \(error)")
                                print("   克隆实验入口补丁未装（主 hook 不受影响；clsvc/clrow 证据将无源）——"
                                      + "`wxkeep runtime remove` 后重装可补装双点（已注入态直接重跑 install 会被已装预检拒绝）")
                                cloneSlotPlan = nil
                                cloneSlotIdempotent = false
                                cloneSlotHookOff = 0
                            }
                        }
                        // R15 第四挂点（lookup 直挂 0x32edaec 共用汇点）：
                        // 复用 rd 组的 lookup 偏移+头锚，slotIndex 3。
                        // 独立失败面同克隆/cm 纪律（123 轮体检 P2：此前无内层
                        // catch——lu 计划失败会逃到外层，连带跳过 cm 块规划
                        // 且「按未补丁路径诊断」与主/克隆跳板照写自相矛盾）。
                        if let lHead = row.clone_rd_lookup_head,
                           let lOffHex = row.clone_rd_lookup,
                           let lOff = Wxkeep.strictHexVA(lOffHex) {
                            do {
                                luSlotHookOff = lOff
                                if EntrySlot.detectPatched(image: slotImage, hookOff: lOff) != nil {
                                    luSlotIdempotent = true
                                } else {
                                    luSlotPlan = try EntrySlot.planArm64(
                                        image: slotImage, hookOff: lOff,
                                        expectedHex: lHead, slotIndex: 3)
                                }
                            } catch {
                                print("ℹ︎ lu 挂点: \(error)")
                                print("   lookup 入口补丁未装（主 hook/克隆挂点不受影响；lu_seq/px0 证据将无源）——"
                                      + "`wxkeep runtime remove` 后重装可补装（已注入态直接重跑 install 会被已装预检拒绝）")
                                luSlotPlan = nil
                                luSlotIdempotent = false
                                luSlotHookOff = 0
                            }
                        }
                        // R14 第三挂点（consumer_main 直挂）：slotIndex 2，独立
                        // 失败面同克隆纪律（cm 缺席=px0/r8pub/r9pub 证据无源）。
                        if let mOffHex = row.clone_cm_hook_off, let mExp = row.clone_cm_expected {
                            do {
                                guard let mOff = Wxkeep.strictHexVA(mOffHex) else {
                                    throw ValidationError("hooks 行 clone_cm_hook_off 非法: \(mOffHex)（build \(row.build)）")
                                }
                                cmSlotHookOff = mOff
                                if EntrySlot.detectPatched(image: slotImage, hookOff: mOff) != nil {
                                    cmSlotIdempotent = true
                                } else {
                                    cmSlotPlan = try EntrySlot.planArm64(
                                        image: slotImage, hookOff: mOff,
                                        expectedHex: mExp, slotIndex: 2)
                                }
                            } catch {
                                print("ℹ︎ cm 挂点: \(error)")
                                print("   consumer_main 入口补丁未装（主 hook/克隆挂点不受影响；px0/r8pub/r9pub 证据将无源）——"
                                      + "`wxkeep runtime remove` 后重装可补装（已注入态直接重跑 install 会被已装预检拒绝）")
                                cmSlotPlan = nil
                                cmSlotIdempotent = false
                                cmSlotHookOff = 0
                            }
                        }
                    } else {
                        // 123 轮体检 P1：此前该提示落在 if-let 块内——有行构建
                        // 每次 install 都误报「无 arm64 hooks 行」，无行构建反而
                        // 静默。移到 else 分支恢复本义。
                        print("ℹ︎ entry-slot: 当前构建无 arm64 hooks 行——入口补丁跳过")
                    }
                } catch {
                    print("ℹ︎ entry-slot: \(error)——dylib 将按未补丁路径诊断")
                }
                let entrySlotOK = entrySlotIdempotent || entrySlotPlan != nil
                if verdict == "blocked" && entrySlotOK {
                    print("ℹ︎ 入口补丁在位/可装——T6 路线成立（dylib 启动时数据写 SLOT 武装）")
                }
                if verdict == "blocked" && !entrySlotOK && !force {
                    throw ValidationError(
                        "能力探针 blocked 且入口补丁不可用——本机无武装通道，装上也无法武装。\n"
                        + "确认仍要安装（策略变化预期）：加 --force。")
                }

                let main = RuntimeCommand.mainExecURL(options.app)
                // 已装检查前置于备份：重复 install 不该白造一个 340MB 级备份
                // （备份轮换 keep=3，无谓备份会挤掉真正有用的历史点）。
                if let mainData = try? Data(contentsOf: main, options: .alwaysMapped),
                   MachOInjector.isInjectedAnySlice(data: mainData, path: lcPath) {
                    throw ValidationError(
                        "runtime 已注入（LC_LOAD_DYLIB 在场）。无需重复安装；"
                        + "如需重装先跑 `wxkeep runtime remove`。")
                }
                // WAL：runtime install 是「LC+跳板+dylib+重签」四步变更，
                // SIGKILL/断电窗的半套态（catch 型回滚覆盖不到）由 journal
                // 残留让 doctor 分辨「中断事故」并给精确收口指引。
                // 旧账保全 + 跨 app 警示（136 轮评审 P3，与 patch/restore 的
                // 124/135 修对齐）：单槽 journal 的 begin 会静默覆盖另一 app
                // 的未收口记录；备份段（下方两处 Backup.make）失败时尚未写
                // 任何目标字节——旧记录原样写回，无旧账才 complete。
                let journalAtStart = PatchJournal.pending()
                if let prev = journalAtStart.record, prev.app != options.app.path {
                    print("⚠️ 另一 app 有未收口事务（\(prev.app)，\(prev.kind.rawValue) @ \(prev.startedAt)）"
                          + "——本次事务将覆盖其 journal；如需保全其证据，先对该 app 跑 doctor/restore")
                }
                try PatchJournal.begin(kind: .runtimeInstall, build: build, variant: nil,
                                       app: options.app.path)
                // 146 轮 R-3：零字节写前失败 / 完全回滚成功的事务**就地收口**
                //（旧账保全，与 patch/restore 路径的 isPreWriteFailure 同纪律）。
                // journal 留 pending 会让 doctor 开「restore 收口」处方——对
                // Apple 原始签名的 bundle 重签 = 无谓降级 ad-hoc；回滚失败的
                // 半套态**不收口**（journal 引导 doctor 指引仍在）。
                func closeJournalIfClean() {
                    if let prev = journalAtStart.record, journalAtStart.exists {
                        PatchJournal.restore(record: prev)
                    } else {
                        PatchJournal.complete()
                    }
                }
                var backup: URL!
                var wechatDylibBackup: URL?
                do {
                    // —— 备份段（零目标字节写入；失败=写前失败）——
                    backup = try Backup.make(binary: main)
                    print("backup: \(backup.lastPathComponent)")
                    // 入口补丁将改写 wechat.dylib（340MB 级资源文件）——同样先备份
                    // + 原子写（撕裂写/无备份 = 修不好也回不去；主可执行同款防线）。
                    if entrySlotPlan != nil || cloneSlotPlan != nil || cmSlotPlan != nil || luSlotPlan != nil {
                        wechatDylibBackup = try Backup.make(binary: wechatDylibURL)
                        print("backup: \(wechatDylibBackup!.lastPathComponent)")
                    }
                } catch {
                    if let prev = journalAtStart.record, journalAtStart.exists {
                        PatchJournal.restore(record: prev)
                    } else {
                        PatchJournal.complete()
                    }
                    throw error
                }

                var data: Data
                do {
                    data = try Data(contentsOf: main)
                } catch {
                    closeJournalIfClean()   // R-3：读失败=零字节写前失败
                    throw error
                }
                do {
                    try MachOInjector.insertLoadDylib(data: &data, dylibInstallPath: lcPath)
                    // 主可执行整体覆写走原子替换 + 权限保留（SafeWrite）：撕裂
                    // 写 = 微信无法启动；.atomic 替换文件的默认 0644 同样如此。
                    try SafeWrite.overwrite(data, to: main)
                } catch {
                    Wxkeep.printPermissionHintIfTCC(error)
                    // R-3：注入失败/原子替换失败=零目标字节。150 轮起此前提
                    // 由 SafeWrite 排序保证（权限先于 rename——旧默认分支
                    // rename 后 chmod 抛错时 main 已被替换，本臂收口 journal
                    // = 证据自毁）。
                    closeJournalIfClean()
                    throw error
                }
                // 写盘后重读验证（2026-09-18 事故防线：LC 必须真的在场，
                // 否则 dylib 装了也永远不加载——静默失效比失败更危险）
                let verifyData = try Data(contentsOf: main)
                guard MachOInjector.isInjectedAnySlice(data: verifyData, path: lcPath) else {
                    // 回滚结果如实分报：说「已回滚」而实际没滚 = 把用户留在
                    // 坏态还断了求助线索。
                    let restored = (try? SafeWrite.overwrite(Data(contentsOf: backup), to: main)) != nil
                    if restored { closeJournalIfClean() }   // R-3：完全回滚=事务终态
                    throw ValidationError(restored
                        ? "LC_LOAD_DYLIB 写入未生效（已回滚备份）——请汇报此问题"
                        : "LC_LOAD_DYLIB 写入未生效且回滚失败——请手工恢复: \(backup.path) → \(main.path)")
                }

                let dest = RuntimeCommand.frameworkDylibURL(options.app)
                // T6（94 轮）：安装期入口补丁——wechat.dylib hook 目标函数入口
                // 预置「adrp x16,SLOT; ldr; br」+ __DATA 段尾 SLOT。macOS 27
                // 进程内写化被策略封死后的唯一武装通道（dylib 启动时数据写
                // SLOT）。计划已在写前预检（blocked 门依赖其结果）；此处仅落盘。
                var entrySlotWritten = false
                if entrySlotPlan != nil || cloneSlotPlan != nil || cmSlotPlan != nil || luSlotPlan != nil {
                    do {
                        var data = try Data(contentsOf: wechatDylibURL)
                        if let plan = entrySlotPlan {
                            data.replaceSubrange(plan.entryFileOffset..<plan.entryFileOffset+12, with: plan.patch12)
                        }
                        // 克隆第二挂点与主 hook 一次落盘（同一原子写；SLOT 槽位
                        // 1 与槽位 0 同区不相交——planArm64 slotIndex 保证）
                        if let cplan = cloneSlotPlan {
                            data.replaceSubrange(cplan.entryFileOffset..<cplan.entryFileOffset+12, with: cplan.patch12)
                        }
                        // R14 第三挂点同帧原子落盘（槽位 2）
                        if let mplan = cmSlotPlan {
                            data.replaceSubrange(mplan.entryFileOffset..<mplan.entryFileOffset+12, with: mplan.patch12)
                        }
                        // R15 第四挂点同帧原子落盘（槽位 3）
                        if let lplan = luSlotPlan {
                            data.replaceSubrange(lplan.entryFileOffset..<lplan.entryFileOffset+12, with: lplan.patch12)
                        }
                        try SafeWrite.overwrite(data, to: wechatDylibURL)
                        entrySlotWritten = true
                        if let plan = entrySlotPlan {
                            print(String(format: "entry-slot: arm64 入口 0x%llx ← 跳板（SLOT 0x%llx @文件 0x%x）",
                                         plan.entryVA, plan.slotVA, plan.slotFileOffset))
                        } else {
                            print(String(format: "entry-slot: arm64 入口 0x%llx 跳板已在位（幂等）", entrySlotHookOff))
                        }
                        if let cplan = cloneSlotPlan {
                            print(String(format: "entry-slot: 克隆写点 0x%llx ← 跳板（SLOT 0x%llx @文件 0x%x）",
                                         cplan.entryVA, cplan.slotVA, cplan.slotFileOffset))
                        } else if cloneSlotIdempotent {
                            print(String(format: "entry-slot: 克隆写点 0x%llx 已在位（幂等）", cloneSlotHookOff))
                        }
                        if let mplan = cmSlotPlan {
                            print(String(format: "entry-slot: consumer_main 0x%llx ← 跳板（SLOT 0x%llx @文件 0x%x）",
                                         mplan.entryVA, mplan.slotVA, mplan.slotFileOffset))
                        } else if cmSlotIdempotent {
                            print(String(format: "entry-slot: consumer_main 0x%llx 已在位（幂等）", cmSlotHookOff))
                        }
                        if let lplan = luSlotPlan {
                            print(String(format: "entry-slot: lookup 0x%llx ← 跳板（SLOT 0x%llx @文件 0x%x）",
                                         lplan.entryVA, lplan.slotVA, lplan.slotFileOffset))
                        } else if luSlotIdempotent {
                            print(String(format: "entry-slot: lookup 0x%llx 已在位（幂等）", luSlotHookOff))
                        }
                    } catch {
                        print("ℹ︎ entry-slot: \(error)——dylib 将按未补丁路径诊断")
                        if verdict == "blocked" && !force {
                            // blocked 机的唯一武装通道写失败：继续装 = 永不武装
                            // 的死重——回滚主程序 LC 后中止（保持无混合态原则）。
                            // 回滚结果如实分报（100 轮原则）：说「已回滚」而实际
                            // 没滚 = 把用户留在「有 LC 无 dylib」必崩态还断线索。
                            let restored = (try? SafeWrite.overwrite(Data(contentsOf: backup), to: main)) != nil
                            if restored { closeJournalIfClean() }   // R-3：完全回滚=事务终态
                            throw ValidationError(restored
                                ? "入口补丁写入失败且本机无进程内武装通道——已回滚主程序，未安装。"
                                : "入口补丁写入失败且回滚失败——请手工恢复: \(backup.path) → \(main.path)（恢复前勿启动微信）")
                        }
                    }
                }
                do {
                    try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
                    try fm.copyItem(at: URL(fileURLWithPath: dylib), to: dest)
                    // 子组件先签：主程序 codesign 的验证会检查 bundle 内 dylib 的签名状态
                    _ = Shell.run("/usr/bin/codesign", ["--force", "--sign", "-", dest.path])
                    // T6（94 轮）：入口补丁改写了 wechat.dylib——必须进
                    // patchedBinaries 让重签覆盖（codeSigningCandidates 对
                    // /Resources/ 下的可执行文件不主动签名；漏掉 = 内核
                    // "Invalid Page" CS 击杀——95 轮副本实测三连崩根因）。
                    // 145 轮：长操作预告（capture 全 bundle 逐对象 codesign -d
                    // 可静默数十秒——patch/restore 的 "------ Resign ------" 头
                    // 先例推广到 runtime install/remove）。
                    print("------ Resign（capture 全 bundle 代码对象，最长数十秒）------")
                    try Resigner.resign(app: options.app,
                                        patchedBinaries: ["Contents/MacOS/WeChat",
                                                          "Contents/Frameworks/wxkeep_runtime.dylib",
                                                          "Contents/Resources/wechat.dylib"])
                } catch {
                    // LC 已注入但 dylib 拷贝/重签失败 = 下次启动 dyld 找不到库必崩的
                    // 混合态——回滚主程序 + 清掉已拷入的 dylib + 还原入口跳板，
                    // 保持原子性（跳板残留 + SLOT 空 = parse 一进即崩，与 LC 混
                    // 合态同级）。回滚结果如实分报（100 轮原则；与上方两个兄弟
                    // 失败分支同款——静默 try? 会把「回滚失败」留成无线索的必崩态）。
                    Wxkeep.printPermissionHintIfTCC(error)
                    let mainRestored = (try? SafeWrite.overwrite(Data(contentsOf: backup), to: main)) != nil
                    if !mainRestored {
                        print("⚠️ 主程序回滚失败——请手工恢复: \(backup.path) → \(main.path)（恢复前勿启动微信）")
                    }
                    let dylibRemoved = (try? fm.removeItem(at: dest)) != nil
                    var trampolineRestored = true
                    if entrySlotWritten, let dylibBackup = wechatDylibBackup {
                        do {
                            try SafeWrite.overwrite(Data(contentsOf: dylibBackup), to: wechatDylibURL)
                        } catch {
                            trampolineRestored = false
                            print("⚠️ wechat.dylib 入口跳板回滚失败: \(error.localizedDescription)"
                                  + "——请手工恢复: \(dylibBackup.path) → \(wechatDylibURL.path)")
                        }
                    }
                    // R-3：完全回滚成功 = 回到装前终态，journal 就地收口（免
                    // doctor 假 INTERRUPTED → Apple 原签 bundle 被处方重签降级）。
                    // 任一回滚失败 = 半套态，journal 留 pending 引导 doctor。
                    if mainRestored && dylibRemoved && trampolineRestored { closeJournalIfClean() }
                    throw error
                }
                print("✓ runtime 已注入（微信下次启动时加载）")
                // hooks 地址表随装写入 runtime.json（新构建 day-0 数据通道，
                // 详见 RuntimeConfig 注释）；tip_text/rewrite_self 不在管理面，
                // 用户手写的值原样保留。
                // 146 轮 P1-5：写失败**先于** journal.complete 处理——本构建
                // 不在内置兜底表时（arm64 T6 入口补丁路线），跳板已在盘上而
                // dylib 按 UUID 匹配不到行 → SLOT 恒不填 → 首次 parse 即崩
                //（dylib bootlog「盘上入口补丁在场而 SLOT 未填」的矛盾态）。
                // 此时整装回滚（主程序还原 + 入口跳板还原 + dylib 移除），
                // 与上方 LC 失败臂同一回滚面；完全回滚成功则 journal 就地收
                // 口（R-3 纪律），任一回滚失败留 pending 引导 doctor。内置表
                // 覆盖的构建（270099 x64）保持警告+处方不回滚（inline 路线不
                // 依赖外部表，装上仍可用）。
                var hooksRows = 0
                var hooksBuilds: [String] = []
                var hooksError: Error?
                do {
                    let rows = try RuntimeConfig.mergeKnownHooks()
                    hooksRows = rows.count
                    for r in rows where !hooksBuilds.contains(r.build) { hooksBuilds.append(r.build) }
                } catch {
                    hooksError = error
                }
                if let hooksError {
                    // 148 轮复核修正（146 P1-5 的死代码面）：内置兜底表的真实
                    // 主体是 **dylib 里的 kBuiltins**——只有 270099 x64 一行
                    //（runtime.m:184，is_arm64=0）。CLI 的 knownHooks 是全家族表
                    //（编译进本 CLI，行数随 day-0 增量增长），拿它判「内置可救」会让一切非 270099-x64 安装
                    //（所有 arm64 入口跳板路线 + 非 270099 x64 LC 路线）在
                    // hooks 写失败时走进「仍可武装」假臂：dylib 按 UUID 匹配
                    // 不到行 → SLOT 恒空 → 首次 parse 即崩，恰是本门要防的态。
                    // 真实可救 = 本构建 270099 且本次没写任何入口跳板（x64
                    // LC-inline 路线）。
                    let builtinCanServe = (build == "270099")
                        && entrySlotPlan == nil && cloneSlotPlan == nil
                        && cmSlotPlan == nil && luSlotPlan == nil
                    if !builtinCanServe {
                        print("  ⚠️ runtime.json hooks 写入失败：\(hooksError.localizedDescription)")
                        print("     本构建（\(build)）不在 dylib 内置兜底表（仅 270099 x64）——跳板在盘而 dylib 无行可匹配 = parse 必崩态，整装回滚。")
                        Wxkeep.printPermissionHintIfTCC(hooksError)
                        let mainRestored = (try? SafeWrite.overwrite(Data(contentsOf: backup), to: main)) != nil
                        if !mainRestored {
                            print("⚠️ 主程序回滚失败——请手工恢复: \(backup.path) → \(main.path)（恢复前勿启动微信）")
                        }
                        let dylibRemoved = (try? fm.removeItem(at: dest)) != nil
                        var trampolineRestored = true
                        if entrySlotWritten, let dylibBackup = wechatDylibBackup {
                            do {
                                try SafeWrite.overwrite(Data(contentsOf: dylibBackup), to: wechatDylibURL)
                            } catch {
                                trampolineRestored = false
                                print("⚠️ wechat.dylib 入口跳板回滚失败: \(error.localizedDescription)"
                                      + "——请手工恢复: \(dylibBackup.path) → \(wechatDylibURL.path)")
                            }
                        }
                        // R-3 同纪律：完全回滚成功 = 回到装前终态，journal 收口
                        //（免 doctor 假 INTERRUPTED 处方）；任一失败留 pending。
                        if mainRestored && dylibRemoved && trampolineRestored { closeJournalIfClean() }
                        throw hooksError
                    }
                    print("  ⚠️ runtime.json hooks 写入失败: \(hooksError.localizedDescription)")
                    print("     内置地址表含本构建（\(build)）——hook 仍可武装；重跑 `wxkeep runtime hooks` 补写外部表")
                }
                PatchJournal.complete()   // 四步事务（LC+跳板+dylib+重签）确认成功
                // 清掉上一次安装期的 marker：它是 dylib 启动回写的历史证据，
                // 留着会让 `runtime status` 在本次安装尚未启动微信时展示上一
                // 代的「已加载/已武装/fires」快照——新装周期从「无记录」起算。
                // 全候选位清（含沙盒回落位，77 续对偶修复）。
                RuntimeConfig.removeAllMarkers()
                print("  hooks: \(hooksRows) 行（runtime.json，构建 \(hooksBuilds.joined(separator: "/"))）")
                print("  文案: `wxkeep runtime tip '\"⚠️\" 撤回了一条消息'`（自动双位原子写入；")
                print("         手编 runtime.json 需同时改双份且必须是 plist 格式——命令免踩这些坑）")
                print("  验证: 启动微信后运行 wxkeep runtime status")
                print("  移除: wxkeep runtime remove")
            }
        }

            struct RuntimeRemove: ParsableCommand {
            static var _commandName: String { "remove" }
            static let configuration = CommandConfiguration(abstract: "Remove the runtime dylib and its load command")
            @OptionGroup var options: Options
            mutating func run() throws {
                try WeChatApp.validate(options.app)
                if WeChatApp.isRunning(app: options.app) {
                    throw WeChatApp.AppError.running   // 143 B-P3-3：与 patch/restore 同档（⌘Q+等待指引+自查命令）
                }
                let main = RuntimeCommand.mainExecURL(options.app)
                let build = try WeChatApp.buildNumber(app: options.app)
                // journal 残留在场 → 成功路径强制重签（同 patch/restore 的洗白链
                // 防线；孤儿路径字节未动也重签——幂等无害）。
                // 旧账保全 + 跨 app 警示（136 轮评审 P3，与 install 侧同修）：
                // begin 覆盖另一 app 的未收口记录前如实提示；备份段失败
                // （写前）恢复旧记录。
                let journalAtStart = PatchJournal.pending()
                let journalPendingAtStart = journalAtStart.exists
                if let prev = journalAtStart.record, prev.app != options.app.path {
                    print("⚠️ 另一 app 有未收口事务（\(prev.app)，\(prev.kind.rawValue) @ \(prev.startedAt)）"
                          + "——本次事务将覆盖其 journal；如需保全其证据，先对该 app 跑 doctor/restore")
                }
                // LC 在场性预检：孤儿清理路径（LC 缺失）主程序一字节不动——
                // 不再白造主程序备份（备份轮换 keep=3，无谓备份会挤掉有用的
                // 历史点）。
                let mainData = try Data(contentsOf: main, options: .alwaysMapped)
                let injectedAtStart = MachOInjector.isInjectedAnySlice(data: mainData, path: lcPath)
                try PatchJournal.begin(kind: .runtimeRemove, build: build, variant: nil,
                                       app: options.app.path)
                var backup: URL?
                do {
                    // —— 备份段（零目标字节写入；失败=写前失败）——
                    if injectedAtStart { backup = try Backup.make(binary: main) }
                } catch {
                    if let prev = journalAtStart.record, journalAtStart.exists {
                        PatchJournal.restore(record: prev)
                    } else {
                        PatchJournal.complete()
                    }
                    throw error
                }
                var data = mainData
                var lcWasPresent = injectedAtStart
                if injectedAtStart {
                    do {
                        try MachOInjector.removeLoadDylib(data: &data, dylibInstallPath: lcPath)
                    } catch MachOInjector.InjectorError.loadCommandNotFound {
                        // LC 本就不在场（预检与遍历两读间的极窄竞窗）：
                        // 主程序一字节不动，仍走清理路径。
                        lcWasPresent = false
                    }
                    if lcWasPresent {
                        // 内存态先验证：LC 真的没了才落盘（原子替换 + 权限保留）
                        // 148 轮复核（P3，R-3 对齐）：两臂都是**零目标字节**失败
                        //（数据只在内存 / 原子替换未发生）——journal 收口，免
                        // doctor 报假「INTERRUPTED RUNTIME REMOVE」开重签处方
                        //（对 Apple 原签 bundle 降级 ad-hoc）。与上方备份臂、
                        // install 同名零字节臂同纪律。
                        guard !MachOInjector.isInjectedAnySlice(data: data, path: lcPath) else {
                            if let prev = journalAtStart.record, journalAtStart.exists {
                                PatchJournal.restore(record: prev)
                            } else {
                                PatchJournal.complete()
                            }
                            throw ValidationError("LC_LOAD_DYLIB 移除未生效（遍历校验失败）——已中止，dylib 保留")
                        }
                        do {
                            try SafeWrite.overwrite(data, to: main)
                        } catch {
                            Wxkeep.printPermissionHintIfTCC(error)
                            if let prev = journalAtStart.record, journalAtStart.exists {
                                PatchJournal.restore(record: prev)
                            } else {
                                PatchJournal.complete()
                            }
                            throw error
                        }
                    }
                }
                if lcWasPresent, let backup {
                    // 落盘后重读验证（2026-09-18 事故防线：LC 未清零时删除 dylib
                    // 文件 = 下次启动必崩。失败即回滚备份，dylib 文件原样保留）
                    let verifyData = try Data(contentsOf: main)
                    guard !MachOInjector.isInjectedAnySlice(data: verifyData, path: lcPath) else {
                        let restored = (try? SafeWrite.overwrite(Data(contentsOf: backup), to: main)) != nil
                        throw ValidationError(restored
                            ? "LC_LOAD_DYLIB 移除写盘未生效（已回滚备份）——请汇报此问题"
                            : "LC_LOAD_DYLIB 移除写盘未生效且回滚失败——请手工恢复: \(backup.path) → \(main.path)")
                    }
                }
                // T6（94 轮）：还原入口补丁（arm64 hooks 行存在且补丁在位时，
                // 把 expected 前 12B 写回入口）。**必须在最终重签之前执行**：
                // 重签后再改写 wechat.dylib = 留下无效签名 → 内核 CS 击杀
                // （95 轮三连崩同机制）；且还原失败信息要在删除 runtime dylib
                // 之前给出（跳板残留 + dylib 已删 = parse 一进即崩的混合态）。
                var entryRestored = false
                var resignTargets = ["Contents/MacOS/WeChat"]
                do {
                    let dylibURL = WeChatApp.binaryURL(app: options.app, relative: "Contents/Resources/wechat.dylib")
                    if let row = RuntimeConfig.knownHooks.first(where: {
                        $0.build == build && $0.arch == "arm64" }) {
                        // 124 轮体检 P2 重构：四槽**独立探测、同帧合并还原**。
                        // 旧结构把 clone/lu/cm 副槽还原嵌套在主 hook 检测门内
                        // ——hooks 行偏移跨工具版本漂移（降级/换锚）后主门不进
                        // = 副槽跳板漏还原，而 LC 已删 + SLOT 恒零 = 撤回解析
                        // 即崩的必崩态。独立探测后任何在位槽位都被还原。
                        let image = try MachImage(file: dylibURL, arch: .arm64)
                        var pending: [(off: UInt64, exp: Data, label: String)] = []
                        func siteExpected(_ hex: String, _ label: String) -> Data? {
                            guard let d = Data(hex: String(hex.prefix(24))), d.count >= 12 else {
                                print("⚠️ entry-slot: hooks 行 \(label) 字节不足（build \(row.build)）——该槽跳过还原")
                                return nil
                            }
                            return d.prefix(12)
                        }
                        if let hookOff = Wxkeep.strictHexVA(row.hook_off) {
                            if EntrySlot.detectPatched(image: image, hookOff: hookOff) != nil,
                               let exp = siteExpected(row.expected, "expected") {
                                pending.append((hookOff, exp, "入口"))
                            } else if EntrySlot.detectPatched(image: image, hookOff: hookOff) == nil {
                                print("ℹ︎ entry-slot: 主入口未检出补丁态（偏移漂移/非本工具装）——副槽仍独立探测")
                            }
                        } else {
                            print("⚠️ entry-slot: hooks 行 hook_off 非法（build \(row.build)）——无法核对主入口，副槽仍独立探测")
                        }
                        if let cOffHex = row.clone_hook_off, let cOff = Wxkeep.strictHexVA(cOffHex),
                           EntrySlot.detectPatched(image: image, hookOff: cOff) != nil,
                           let exp = siteExpected(row.clone_expected ?? "", "clone_expected") {
                            pending.append((cOff, exp, "克隆写点"))
                        }
                        if let lOffHex = row.clone_rd_lookup, let lOff = Wxkeep.strictHexVA(lOffHex),
                           EntrySlot.detectPatched(image: image, hookOff: lOff) != nil,
                           let exp = siteExpected(row.clone_rd_lookup_head ?? "", "clone_rd_lookup_head") {
                            pending.append((lOff, exp, "lookup"))
                        }
                        if let mOffHex = row.clone_cm_hook_off, let mOff = Wxkeep.strictHexVA(mOffHex),
                           EntrySlot.detectPatched(image: image, hookOff: mOff) != nil,
                           let exp = siteExpected(row.clone_cm_expected ?? "", "clone_cm_expected") {
                            pending.append((mOff, exp, "consumer_main"))
                        }
                        if pending.isEmpty {
                            print("ℹ︎ entry-slot: 入口补丁不在位（无需还原）")
                        } else {
                            // 已补丁态不能用 planArm64（pristine 门会拒）——直接按
                            // 切片偏移还原 expected 前 12B。全部槽位**一次**原子
                            // 落盘（108 轮合并写纪律：两次 SafeWrite 的中间窗
                            // 「部分还原+未重签」= 95 轮 CS 击杀态）。
                            let dylibBackup = try Backup.make(binary: dylibURL)
                            var data = try Data(contentsOf: dylibURL)
                            for site in pending {
                                guard let rel = image.sliceRelativeOffset(va: site.off) else {
                                    throw ValidationError("\(site.label) hook_off 0x\(String(site.off, radix: 16)) 无法换算为文件偏移")
                                }
                                let fatOff = image.sliceOffset + rel
                                data.replaceSubrange(fatOff..<fatOff+12, with: site.exp)
                            }
                            try SafeWrite.overwrite(data, to: dylibURL)
                            entryRestored = true
                            resignTargets.append("Contents/Resources/wechat.dylib")
                            for site in pending {
                                print(String(format: "entry-slot: 已还原%@ 0x%llx（期望字节写回，备份 %@）",
                                             site.label, site.off, dylibBackup.lastPathComponent))
                            }
                        }
                    }
                    // 135 轮体检 P2 兜底：hooks 行缺失（工具降级）或行内偏移
                    // 漂移（数据修正轮）时，上面的行驱动还原探不到自家跳板
                    // ——静默继续删 dylib = 留「跳板 + 空 SLOT = 撤回解析即崩」
                    // 必崩态（与 100 轮修复的失败路径同威胁模型）。全扫发现
                    // 未被覆盖的跳板即抛错：catch 走主程序回滚，整事务以
                    // 失败收场（保安装态）而不是留崩溃。LC-only 安装（无跳板）
                    // 扫描零命中，正常清理路径不受影响。
                    // 142 P2：兜底扫描 fail-closed——try? 把扫描自身错误
                    // （镜像不可读/MachImage 构造失败）吞成「无未覆盖跳板」，
                    // 无行路径上它是最后防线，失败必须中止而非放行删除
                    let uncovered: [(hookVA: UInt64, slotVA: UInt64)]
                    do { uncovered = try EntrySlot.scanTrampolines(file: dylibURL) }
                    catch {
                        throw ValidationError(
                            "跳板兜底扫描失败（\(error.localizedDescription)）——无法证明无残留跳板，已中止 remove；"
                            + "修复 dylib 可读性后重试，或从备份手工还原 wechat.dylib 入口字节")
                    }
                    if !uncovered.isEmpty {
                        throw ValidationError(
                            "检测到 \(uncovered.count) 个未还原的入口跳板（hooks 行缺失或偏移漂移）: "
                            + uncovered.map { String(format: "0x%llx", $0.hookVA) }.joined(separator: ", ")
                            + "——已中止。升级 wxkeep（含本构建 hooks 行）后重试 `wxkeep runtime remove`，"
                            + "或从备份手工还原 wechat.dylib 入口字节。")
                    }
                } catch {
                    // 进此分支 ⟹ 跳板在位而还原链失败。此刻主程序 LC 移除已
                    // 落盘（lcWasPresent 路径）——「LC 已移除 + 跳板残留」=
                    // parse 一进即崩的必崩混合态（dylib 不加载 → SLOT 恒零 →
                    // br x16 跳 0）。原实现只打警告然后照删 dylib = 把必崩态
                    // 留给下次启动（100 轮「remove 重签」修复的失败路径残余）。
                    // 收敛动作：回滚主程序到 remove 前态（完整安装态，dylib
                    // 保留），整事务以失败收场而不是留崩溃。
                    if lcWasPresent, let backup {
                        let restored = (try? SafeWrite.overwrite(Data(contentsOf: backup), to: main)) != nil
                        if restored {
                            // 150 轮 P2（135 兜底臂的尸体态收口）：doctor 按
                            // mixedLC 送来的 interrupted-install 尸体（LC 在场 +
                            // runtime dylib 缺失——install 死在拷贝步之前）在
                            // 此回滚后仍是必崩态：dyld 找不到 LC 指向的 dylib，
                            // 启动即 abort。旧文案在此谎称「微信可正常启动」
                            // 且处方「重试 remove」对跳板还原失败类 100% 复现
                            // 同败（同一 hooks 行缺口）。按 dylib 在场性分报：
                            // 常规安装态回滚 = 可启动（旧语义保持）；尸体态
                            // = 如实告知必崩 + 只给能收敛的手工出路。
                            let dylibPresent = FileManager.default.fileExists(
                                atPath: RuntimeCommand.frameworkDylibURL(options.app).path)
                            PatchJournal.complete()   // 无自动可收口事务——状态确定，证据按字节态由 doctor 判读
                            if dylibPresent {
                                throw ValidationError(
                                    "entry-slot 还原失败（\(error.localizedDescription)）——主程序已回滚，runtime 保持安装态。\n"
                                    + "微信可正常启动；排查后重试 `wxkeep runtime remove`。")
                            }
                            throw ValidationError(
                                "entry-slot 还原失败（\(error.localizedDescription)）——主程序已回滚（LC 在场），"
                                + "但 runtime dylib 不在场（中断安装的尸体态）：dyld 启动即崩，微信当前不可启动。\n"
                                + "出路：把 Contents/Resources/ 下 wxkeep-bak-*（安装期 pristine 备份）整份复制回 "
                                + "wechat.dylib——**必须选与本代微信构建同源的备份**（`codesign -dvv` 核对 "
                                + "Version/CFBundleVersion，或比对文件尺寸；多代机器上「最老」备份可能属于"
                                + "升级前的旧代，跨代体与主程序不匹配会引入新问题）。复制后再重跑 "
                                + "`wxkeep runtime remove`——跳板随 pristine 体消失，"
                                + "remove 将走干净路径收敛（LC 移除 + 重签）。或重装官方微信换回纯净体。")
                        }
                        print("⚠️ 主程序回滚失败——手工恢复: \(backup.path) → \(main.path)")
                        print("   恢复前勿启动微信（LC 已移除而入口跳板残留 = 撤回解析即崩）。")
                        throw error
                    }
                    // 孤儿路径（LC 本不在场）：主程序一字节未动；跳板+空 SLOT
                    // 同样是崩态（与 runtime dylib 文件无关）——指引导人工还原
                    // 入口字节后重试。149 轮（lane1 P2）：零字节臂 journal 就地
                    // 收口（R-3 同纪律）——此前残留 pending 会让 doctor 按
                    // 「INTERRUPTED RUNTIME REMOVE」开「重跑 remove（幂等）」
                    // 处方，而该态重跑在跳板还原前 100% 复现同败（预检
                    // injectedAtStart=false 直接撞同一跳板门）= 机器处方死循环；
                    // 真正出路（备份手工还原入口字节）只在错误文案里。
                    if let prev = journalAtStart.record, journalAtStart.exists {
                        PatchJournal.restore(record: prev)
                    } else {
                        PatchJournal.complete()
                    }
                    print("⚠️ entry-slot 还原失败且 LC 本不在场（历史半装态）：\(error)")
                    print("   入口跳板残留 = 启动后撤回解析即崩——从备份还原 wechat.dylib 入口字节：")
                    print("   ls ~/Library/Application\\ Support/wxkeep/backups/ 或 Contents/Resources/ 下 wxkeep-bak-*")
                    print("   （151 轮 F-3：多代机器上选备份须与本代微信构建同源——「最老」可能属于升级前的旧代。）")
                    throw error
                }
                let dylib = RuntimeCommand.frameworkDylibURL(options.app)
                var dylibRemoved = true
                if FileManager.default.fileExists(atPath: dylib.path) {
                    do {
                        try FileManager.default.removeItem(at: dylib)
                    } catch {
                        // 如实分报（110 轮修）：说「已清理」而文件还在 = 把残留态藏
                        // 起来——LC 已移除所以它不再被加载（无害），但下次 install
                        // 前的「已注入」预检语义与磁盘事实一致靠这次清理。
                        dylibRemoved = false
                        print("⚠️ runtime dylib 删除失败：\(error.localizedDescription)"
                              + "——请手工删除 \(dylib.path)")
                    }
                }
                // 123 轮体检 P2-2：journal 残留清理流（install 死在 dylib 拷贝前）
                // 本无 dylib 可删——此前 removeItem 对不存在文件抛错被误报成
                // 「删除失败，请手工删除」，用户被指去删一个不存在的文件。
                // marker 一并清掉：它声称「runtime 已加载」——组件移除后留着
                // 是过期证据（doctor 侧已按 dylib 在位性忽略它，但 runtime
                // status 与后续 install 前的观察都会被它污染）。全候选位清
                // （含沙盒回落位，77 续对偶修复）。
                RuntimeConfig.removeAllMarkers()
                // 123 轮体检 P2-1：journal 残留单独成立的孤儿路径（主程序一字
                // 节未动）此前无条件重签——原始 Apple 签名的微信被改成 ad-hoc。
                // 洗白链真正要兜的是「上次事务字节已动而死在重签前」——那态
                // 的签名必已失效，先 `codesign --verify --strict`（doctor 同源
                // 实算）再决定；字节已动的两条路径（LC/入口）仍无条件重签。
                let orphanNeedsResign = journalPendingAtStart
                    && Shell.run("/usr/bin/codesign", ["--verify", "--strict", options.app.path]).status != 0
                if lcWasPresent || entryRestored || orphanNeedsResign {
                    print("------ Resign（capture 全 bundle 代码对象，最长数十秒）------")
                    try Resigner.resign(app: options.app, patchedBinaries: resignTargets)
                    PatchJournal.markResigned()
                }
                if lcWasPresent {
                    print("✓ runtime 已移除\(backup.map { "（备份: \($0.lastPathComponent)）" } ?? "")"
                          + (dylibRemoved ? "" : "（dylib 文件残留，见上）"))
                } else {
                    print(dylibRemoved
                          ? "✓ LC 未注入，孤儿 dylib 已清理（主程序未改动）"
                          : "✓ LC 未注入（dylib 删除失败——见上方指引，主程序未改动）")
                }
                PatchJournal.complete()   // 移除事务确认成功
            }
        }
    }

    struct PrivacyGuardCommand: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Minimize WeChat telemetry/diagnostic reporting (preferences layer)")
        static var _commandName: String { "privacy-guard" }

        enum Action: String, ExpressibleByArgument { case status, off }

        @OptionGroup var options: Options
        @Option(help: "off = 最小化遥测/诊断上报（缺省）/ status = 查看状态（本命令无恢复方向——上报键原本默认开）")
        var action: Action?

        /// 146 轮：`wxkeep privacy-guard status` 子命令式简写（同 update-guard）。
        @Argument(help: "同 --action：status / off（省掉 --action 的简写）")
        var actionPositional: Action?

        mutating func run() throws {
            let action = try Wxkeep.resolveAction(
                flag: action, positional: actionPositional, default: .off)
            switch action {
            case .status:
                let statuses = PrivacyGuard.read()
                print(PrivacyGuard.render(statuses))
                // 146 轮 C-03：unreadable-sentinel 分支（143 轮 B-P2-9 在
                // update-guard 修过的同型漏网）——sudo+ssh 下全部键读为
                // <unreadable> 时被汇总成「未开启」误导用户去重跑写侧
                //（写侧同样会失败，死循环）。点名语境给正确出口。
                if !PrivacyGuard.allGuarded,
                   statuses.contains(where: { $0.value == "<unreadable>" }) {
                    print("隐私加固：不可读（sudo/ssh 语境——偏好域属真实用户，root 读不到）")
                    print("  在真实用户会话的终端（不经 sudo/ssh）重跑本命令查看；doctor 的人话行同口径")
                } else {
                    print(PrivacyGuard.allGuarded ? "隐私加固：已开启" : "隐私加固：未开启")
                }
            case .off:
                // 149 轮：守卫扩面到偏好域属主（主微信，与 update-guard 同门）。
                if let owner = Wxkeep.UpdateGuardCommand.preferenceOwnerRunning(options.app) {
                    throw ValidationError(
                        owner == options.app
                        ? "WeChat 正在运行（偏好写入会被 cfprefd 丢弃）。退出后重试，或随 patch/update-guard 一同执行。"
                        : "主微信正在运行（\(owner.path)）——偏好域 com.tencent.xinWeChat 属主微信，"
                          + "写入会被 cfprefd 丢弃。退出主微信后重试。")
                }
                let ok = PrivacyGuard.disable()
                print(PrivacyGuard.render(PrivacyGuard.read()))
                if ok {
                    print("✓ 遥测/诊断上报已最小化")
                } else if geteuid() == 0 && UpdateGuard.consoleUserDelegation() == nil {
                    // 148 轮复核（P3）：对齐 update-guard 兄弟分支的双条件——
                    // 只看 euid==0 会把「sudo 但委托正常、写入被 cfprefd 丢弃
                    //（微信残留 helper 进程）」误诊成 ssh 无会话态，处方两头
                    // 全错（用户就在真实会话里）。
                    print("✗ 未生效：sudo 语境下无法定位控制台用户（ssh 无 GUI 会话/登录窗口态）——"
                        + "请在真实用户会话的终端重试（微信偏好域归它所有）")
                    throw ExitCode(1)   // 141 轮 P1：✗ 配非零退出码（脚本判据面）
                } else {
                    print("✗ 未完全生效，请重试（微信须已退出——运行中的偏好写入会被 cfprefd 丢弃；"
                        + "⌘Q 后等 ~10s 让 helper 进程退场再试）")
                    throw ExitCode(1)
                }
            }
        }
    }

    /// 行为验证的优雅跳出：verify spec 绑定单一构建家族（stubs/zero_regions
    /// 是 270099 族的绝对 VA），不适用该家族的构建上「跳过」是正确语义而非
    /// 失败——补丁效果由 strict verify 字节级证明承担，报错只会把用户引向
    /// 错误的排障方向（269631 实测链：SIGSEGV→「未建模状态」/ arm64→
    /// 「请回报系统版本」）。统一 wording。
    static func printSpecSkip(_ reason: String) {
        print("ℹ︎ \(reason)——跳过行为验证")
        print("  行为验证是加成项：补丁效果由 strict verify 字节级证明承担")
        print("  （`wxkeep doctor` / `wxkeep patch --dry-run` 查看位点状态）。")
    }

    struct Verify: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Prove the patch's behavior by calling the patched function out-of-process")

        @OptionGroup var options: Options

        @Option(name: .shortAndLong, help: "Path to signatures.json (verify specs live there)")
        var signatures: String?

        mutating func run() throws {
            try WeChatApp.validate(options.app)
            let config = try Config.load(explicit: options.config)
            let build = try WeChatApp.buildNumber(app: options.app)

            // 3.x 主程序时代分支（87 轮）：objc3x 条目 = ObjC 方法入口裸
            // ret——位点本身可调用（4.x arm64 的 cbz 位点不可调用，只能探
            // 谓词输入）。行为验证 = 调用每个「已打补丁」的位点：裸 ret
            // 在位 ⇒ 调用即返回；下面的 gen3 spec 路径对 3.x 无意义（无
            // verify spec、无 cbz 形态），误入只会输出误导性 skip 文案。
            if let versionEntry = config.entry(build: build),
               !versionEntry.targets.filter({ $0.entries.contains {
                   $0.source?.contains("wxkeep:objc3x:") == true } }).isEmpty {
                return try Wxkeep.run3x(app: options.app, versionEntry: versionEntry)
            }

            // 4.x update 面调用级验证（91 轮）：update 条目全部是「立即返回」
            // 形态的函数入口（C3/C0035FD6/31C0C3…——XAppUpdateManager 方法
            // 入口裸 ret），与 3.x 同构可探。放在 revoke 之前：域独立、且
            // revoke 路径的 skip 早退不需要为此重构。
            if let versionEntry = config.entry(build: build) {
                let updateTargets = versionEntry.targets.filter { $0.identifier == "update" }
                if !updateTargets.isEmpty {
                    try Wxkeep.probeBareRet(app: options.app, targets: updateTargets,
                                            successLine: "✓ update 面行为验证: %d 个已应用位点全部返回")
                }
            }

            let signatures = try Signatures.load(explicit: self.signatures)

            // Find the revoke site: catalog first, recipes otherwise. The host
            // arch decides which slice gets verified — the worker executes
            // mapped code natively and cannot cross architectures. x64 probes
            // the patched isRevokemsg itself; arm64's patch is a branch flip
            // inside parse (no callable function), so the arm64 probe targets
            // the standalone predicate feeding that cbz (family integrity +
            // harness self-test — the patch effect itself is byte-proven).
            let hostArch = Verifier.ImageArch.host
            var spec: Verifier.VerifySpec
            var entries: [Config.PatchEntry]
            var targetVA: UInt64
            var binaryRelative: String?
            if hostArch == .arm64 {
                // 149 轮（lane3 P3）：spec 寄存约定解耦——变体命中按**数据**
                // 扫描（任一配方的 verify_variants 含本构建即用），未命中回落
                // gen3 legacy（270099 族）。此前硬编码 gen3 名下：未来世代把
                // spec 挪进自己配方名下（自然做法）时，gen3 无变体会静默回落
                // 错误家族的 legacy spec（worker 形态门兜底 exit 4，但存在窄窗）。
                let variantHit = signatures.recipes.values
                    .compactMap { $0.verifyVariants?.first(where: { $0.builds.contains(build) }) }
                    .first
                let armSpec: Verifier.VerifySpec
                if let hit = variantHit {
                    armSpec = Verifier.VerifySpec(stubs: hit.stubs, zeroRegions: hit.zeroRegions,
                                                  probes: hit.probes)
                } else if let legacy = signatures.recipes["revoke_arm64_gen3"]?.verify {
                    armSpec = legacy
                } else {
                    // 148 轮（P3）：spec 对该构建缺席 = 行为验证不适用（与下方
                    // 「位点形态不符」同语义）——优雅跳过，字节级 strict 证明
                    // 承担。旧路 ValidationError = exit 64 与拼错参数同码，
                    // 误导排障方向（147 CI 侧已按同口径处理无 spec 构建面）。
                    printSpecSkip("行为验证 spec 对构建 \(build) 缺席（arm64 家族绑定）——字节级 strict verify 承担补丁证明")
                    return
                }
                spec = armSpec
                var target = config.entry(build: build)?.targets.first { $0.identifier == "revoke" }
                if target == nil {
                    guard let synthesized = Engine.autoLocatedEntry(app: options.app, signatures: signatures),
                          let t = synthesized.targets.first(where: { $0.identifier == "revoke" })
                    else { throw ValidationError("no revoke site for build \(build)") }
                    target = t
                }
                guard let armEntry = target?.entries.first(where: { $0.arch == .arm64 }),
                      let cbzHex = armEntry.addr, let cbzVA = UInt64(cbzHex, radix: 16)
                else { throw ValidationError("no arm64 revoke entry for build \(build)") }
                entries = [armEntry]
                binaryRelative = target?.binary
                // 谓词 = cbz 位点 -4 处 BL 的目标（gen3 形态）。装机件是
                // fat 双架构——VA 必须经 MachImage 段表换算到 arm64 切片内，
                // 不能拿 fat 原始字节直接按 VA 索引。
                let armBinary = WeChatApp.binaryURL(app: options.app, relative: target?.binary)
                let image = try MachImage(file: armBinary, arch: .arm64)
                guard let pred = Verifier.ARM64.predicateVA(image: image, site: cbzVA) else {
                    // gen1/gen2 等老代位点形态与 gen3 spec 不符 = 不适用，
                    // 优雅跳过（worker 侧形态门是同一语义的第二道防线）。
                    printSpecSkip("此构建的 arm64 位点形态与 verify spec（revoke_arm64_gen3）不符：cbz 前无 BL 谓词")
                    return
                }
                targetVA = pred
            } else {
                guard let x64Recipe = signatures.recipes["revoke_x64"],
                      let x64Spec = x64Recipe.verifySpec(for: build) else {
                    // 148 轮（P3）：与 arm64 臂同款优雅跳过（exit 64 → skip）
                    printSpecSkip("行为验证 spec 对构建 \(build) 缺席（revoke_x64 家族绑定）——字节级 strict verify 承担补丁证明")
                    return
                }
                spec = x64Spec
                var target = config.entry(build: build)?.targets.first { $0.identifier == "revoke" }
                if target == nil {
                    guard let synthesized = Engine.autoLocatedEntry(app: options.app, signatures: signatures),
                          let t = synthesized.targets.first(where: { $0.identifier == "revoke" })
                    else { throw ValidationError("no revoke site for build \(build)") }
                    target = t
                }
                // 探针 VA 必须是 spec 描述的 isRevokemsg 位点：部分构建的
                // revoke 目标首个 x64 条目是 parse 入口 silent，按配方 asm
                // 选条目。无 asm 匹配 = 该构建不在 spec 的适用范围——优雅
                // 跳过（旧实现回落 entries.first 去探一个 spec 未描述的
                // 函数：结果无意义，崩溃误导排障）。
                guard let x64Entry = Verifier.selectX64ProbeEntry(
                          in: target?.entries ?? [], recipeAsm: x64Recipe.asm),
                      let addrHex = x64Entry.addr, let va = UInt64(addrHex, radix: 16)
                else {
                    printSpecSkip("此构建的 x64 条目与 verify spec 描述的函数（isRevokemsg, asm \(x64Recipe.asm)）不匹配")
                    return
                }
                entries = [x64Entry]
                targetVA = va
                binaryRelative = target?.binary
            }

            let binary = WeChatApp.binaryURL(app: options.app, relative: binaryRelative)
            let states = try Patcher.inspect(binary: binary, entries: entries, identifier: "revoke")
            let state = states.first?.state ?? .unknown
            print("site 0x\(String(targetVA, radix: 16, uppercase: true)) — on-disk state: \(state)")

            // Environment transparency: behavioral verification maps the image
            // executable and runs it. arm64 workers take the MAP_JIT route
            // (entitlement-free for non-hardened processes), so a refusal now
            // means this binary runs under hardened runtime without the JIT
            // entitlement. Probe the real capability (one worker spawn on a
            // ret-only blob) instead of inferring from boot-args, and say so
            // BEFORE running.
            if !Verifier.workerCanExecute(binary: URL(fileURLWithPath: ExecutablePath.current())) {
                print("ℹ︎ behavioral verification could not map executable memory on this machine "
                      + "(arm64 uses MAP_JIT; hardened runtime would need the JIT entitlement — "
                      + "`wxkeep doctor` has background). "
                      + "The byte-level strict verify "
                      + "remains the proof of the on-disk patch either way.")
            }

            let results: [Verifier.ProbeResult]
            do {
                results = try Verifier.run(binary: binary, targetVA: targetVA, spec: spec)
            } catch let e as Verifier.VerifyError {
                // spec 不适用（worker 形态/越界门 exit 4）：所有架构统一优雅
                // 跳过——spec 绑定单一构建家族，老构建上跳过是正确语义而非失败。
                if case .specNotApplicable = e {
                    printSpecSkip("verify spec 不适用于此镜像")
                    return
                }
                // arm64 行为验证是「家族完整性 + harness 自检」的加成项——
                // worker 在受限环境（新 macOS/硬化为 MAP_JIT 拒绝）崩溃不阻塞：
                // 补丁效果已由 strict verify 字节级证明（2026-10-02 ARM 真机
                // SIGBUS 实测；CI macos-15 全绿为环境差异）。字节异常仍如实抛出。
                if hostArch == .arm64, Verifier.arm64WorkerFailureIsBenign(e) {
                    print("ℹ︎ arm64 行为验证在此环境不可用（\(e)）")
                    print("  补丁效果已由 strict verify 字节级证明（on-disk state: \(state)）——")
                    print("  分支翻转生效即撤回路径不可达，防护不受影响。")
                    print("  协助定位请回报：sw_vers 输出与芯片型号。")
                    return
                }
                throw e
            }
            if hostArch == .arm64 {
                for r in results {
                    // 145 轮 P3：skip 行不再印成 =0（与真返回 0 不可分）
                    print("  revokemsg-predicate(\"\(r.text)\") = \(r.executed ? (r.returned ? "1" : "0") : "skip")")
                }
                if let failure = Verifier.verdictPredicate(results: results, spec: spec) {
                    // 146 轮 C-04：行为判定失败 ≠ 参数拼错（同走 exit 64 时脚本
                    // 无法区分「命令用错」与「验证不通过」）。EX_SOFTWARE(70) =
                    // 工具判定面失败；参数校验仍归 ArgumentParser 的 64。
                    throw ExitCode(70)
                }
                print(state == .pristine
                      ? "✓ predicate matches the family ground truth (harness + input path verified)。"
                        + "注意：本位点当前 pristine＝silent 防撤回补丁未打（keeptip 在役时这是正常态）——"
                        + "是否需要防护以 `wxkeep doctor` 的 patch[revoke] 行为准"
                      : "✓ predicate intact and family ground truth holds (the cbz flip is byte-proven "
                        + "by strict verify — branch unconditional ⇒ revoke path unreachable)")
            } else {
                for r in results {
                    // 145 轮 P3：skip 行不再印成 =0（与真返回 0 不可分）
                    print("  isRevokemsg(\"\(r.text)\") = \(r.executed ? (r.returned ? "1" : "0") : "skip")")
                }
                if Verifier.verdict(results: results, spec: spec, state: state) != nil {
                    // 146 轮 C-04 同门：见上（verdictPredicate 分支）。failure
                    // 细节已由 print 行在上方如实展示。
                    throw ExitCode(70)
                }
                print(state == .pristine
                      ? "✓ behavior matches the PRISTINE expectation (function classifies correctly)"
                      : "✓ behavior matches the PATCHED expectation (classification neutralized)")
            }
        }
    }

    /// 3.x 主程序时代的行为验证（87 轮）：objc3x 位点=ObjC 方法入口裸 ret。
    /// 只探 inspect==.patched 的位点（变体无关——未应用变体的位点保持
    /// pristine，真方法体带垃圾参数执行必崩，不可探）。判定语义：
    /// 裸 ret 在位 ⇒ 调用即返回（returned）；worker 信号退出 = 环境受限
    /// 或位点异常——裸 ret 位点不可能自己 crash，worker 信号退出按环境降级处理（strict verify
    /// 字节级证明兜底）。空 stubs/zero spec：方法体不执行，无导入可重定向。
    /// 3.x 主程序行为验证（87 轮）：objc3x 位点全部走统一裸 ret 探针。
    static func run3x(app: URL, versionEntry: Config.VersionEntry) throws {
        let targets = versionEntry.targets.filter { $0.entries.contains {
            $0.source?.contains("wxkeep:objc3x:") == true } }
        try probeBareRet(app: app, targets: targets,
                         successLine: "✓ 3.x 行为验证: %d 个已应用位点全部返回")
    }

    /// 「立即返回」位点形态白名单——调用即返回、不摸任何内存，垃圾参数
    /// 安全。白名单外（分支翻转/原字节还原/NOP 类条目）一律不探：NOP×6
    /// 位点是函数中段，调用会滑入后续代码（91 轮）。
    static let immediatelyReturningAsm: Set<String> = [
        "C3",                    // x64 bare ret
        "C0035FD6",              // arm64 ret
        "31C0C3",                // x64 xor eax,eax; ret
        "31C0C3909090909090",    // x64 xor eax,eax; ret + NOP 尾（4.x keeptip 同位点）
        "00008052C0035FD6",      // arm64 movz w0,#0; ret（4.x x64 silent 的 arm64 对位）
        "B801000000C3",          // x64 mov eax,1; ret（parse 入口 silent）
    ]

    /// 统一裸 ret 位点调用级探针（87 轮引入 3.x，91 轮泛化）：
    /// 只探 inspect==.patched 且 asm ∈ immediatelyReturningAsm 的条目；
    /// 空 stubs/zero spec（方法体不执行）；worker 信号退出=环境受限降级。
    static func probeBareRet(app: URL, targets: [Config.Target], successLine: String) throws {
        let grouped = Dictionary(grouping: targets,
                                 by: { $0.binary ?? "Contents/MacOS/WeChat" })
        var allOK = true
        var probedCount = 0
        for (relative, group) in grouped.sorted(by: { $0.key < $1.key }) {
            let binary = WeChatApp.binaryURL(app: app, relative: relative)
            let host = Verifier.ImageArch.host.rawValue
            let entries = group.flatMap(\.entries)
                .filter { $0.arch.rawValue == host && immediatelyReturningAsm.contains($0.asm) }
            guard !entries.isEmpty else {
                print("ℹ︎ \(relative): 本机架构（\(host)）无可调用位点条目——行为验证跳过（worker 原生执行不能跨架构）")
                continue
            }
            let inspections = try Patcher.inspect(
                binary: binary, entries: entries, identifier: "bare-ret-verify")
            let patched = zip(inspections, entries)
                .filter { $0.0.state == .patched }.map(\.1)
            guard !patched.isEmpty else {
                print("ℹ︎ \(relative): 该域无已应用的补丁位点（当前 pristine 或未 patch）——行为验证不适用，`wxkeep patch` 后再试")
                continue
            }
            // fat 装机件 → host thin 切片一次性提取（Verifier.run 每次调用
            // 都会 lipo，多位点共享一次提取）
            var thin = binary
            var tempThin: URL?
            let head = (try? Data(contentsOf: binary, options: .alwaysMapped).prefix(8)) ?? Data()
            if head.prefix(4).elementsEqual(Data([0xCA, 0xFE, 0xBA, 0xBE])) {
                let out = FileManager.default.temporaryDirectory
                    .appendingPathComponent("wxkeep-verify-br-\(UUID().uuidString).\(host)")
                let lipo = Shell.run("/usr/bin/lipo",
                                     ["-thin", host, binary.path, "-output", out.path],
                                     deadline: 120)
                guard lipo.status == 0 else {
                    throw ValidationError("lipo 提取 \(host) 切片失败: \(lipo.stderr)")
                }
                thin = out
                tempThin = out
            }
            defer { if let tempThin { try? FileManager.default.removeItem(at: tempThin) } }

            for entry in patched {
                guard let addrHex = entry.addr, let va = UInt64(addrHex, radix: 16) else {
                    throw ValidationError("位点 addr 反常: \(entry.addr ?? "nil")")
                }
                let stateLine = "site 0x\(String(va, radix: 16, uppercase: true)) (\(host))"
                // 空 stubs/zero + 单探针：位点=裸 ret，SSO 参数不被消费
                let spec = Verifier.VerifySpec(
                    stubs: [:], zeroRegions: [], probes: [["wxkeep", "1"]])
                print("\(stateLine) — on-disk state: patched, calling…")
                do {
                    let results = try Verifier.run(binary: thin, targetVA: va, spec: spec)
                    // 判定=probe 行在场（调用完成未崩），非 returned 布尔——
                    // 「立即返回」形态的返回值本身有 0/1 两种（movz w0,#0;ret
                    // 返 0），returned=false 不代表没到达 ret（91 轮实误）。
                    guard !results.isEmpty else {
                        throw ValidationError("\(stateLine): 探针未执行（worker 输出缺 probe 行）")
                    }
                    print("  ✓ patched entry called → returned（裸 ret 到达；"
                          + "调用级证据与 strict verify 字节级证明互证）")
                    probedCount += 1
                } catch let e as Verifier.VerifyError {
                    // 裸 ret 位点不可能自己 crash——worker 信号退出=映射/环境
                    // 受限（arm64 MAP_JIT 语义、硬化运行时等）。降级为提示：
                    // strict verify 字节级证明仍然有效。字节异常走通用路径。
                    print("ℹ︎ 行为验证在此环境不可用（\(e)）")
                    print("  位点字节已由 strict verify 证明为立即返回形态（on-disk state: patched）——")
                    print("  防护判定不受影响。协助定位请回报：sw_vers 输出与芯片型号。")
                    allOK = false
                }
            }
        }
        if probedCount > 0, allOK {
            print(successLine.replacingOccurrences(of: "%d", with: String(probedCount)))
        } else if probedCount > 0 {
            // 混合结局（部分探成、部分环境降级）给一行汇总——否则成功行与
            // 降级提示并存时没有可扫读的结论行。
            print("ℹ︎ 行为验证部分完成：\(probedCount) 个位点调用即返回，其余在本环境不可用"
                  + "（strict verify 字节级证明不受影响）")
        }
    }


    struct UpdateDataCmd: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "update-data",
            abstract: "Fetch the latest signed patch catalog (day-0 support for new builds, no CLI upgrade needed)")

        /// 145 轮（143 调研 #5 落地）：本地数据包安装——慢网/无网机器从
        /// 有网机器拿到四件套目录后本地装。签名门与远端路径同一套硬门
        /// （Ed25519 清单 + config 可解析预检），零新信任面。
        @Option(name: .long, help: "从本地目录安装数据包（含 config/signatures/manifest 四件套；慢网出路，代替网络拉取）")
        var file: String?

        mutating func run() throws {
            if let file {
                try UpdateData.runFromFile(file)
            } else {
                try UpdateData.run()
            }
        }
    }

    struct ManifestCmd: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "manifest",
            abstract: "Verify the signed data manifest (supply-chain check for config/signatures)")

        @Option(name: .shortAndLong, help: "Directory to verify (default: config search path)")
        var dir: String?

        mutating func run() throws {
            let target: URL
            if let dir {
                // 141 轮 P3：目录不存在如实报（原先落进 legacy 分支 = 与
                // 「pre-v0.1.3 旧数据」不可区分——拼错 --dir 被误读）
                let d = URL(fileURLWithPath: PathUtil.expandTilde(dir))
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: d.path, isDirectory: &isDir),
                      isDir.boolValue else {
                    throw ValidationError("目录不存在或不是目录：\(d.path)")
                }
                target = d
            } else if let found = Config.locatedDirectory() {
                target = found
            } else {
                target = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            }
            switch Manifest.verify(directory: target) {
            case .verified:
                print("manifest: ✓ verified (\(target.path))")
            case .legacy:
                // 143 轮 B-P3-7：「pre-v0.1.3」对用户无行动含义——换处方。
                print("manifest: — 无签名清单（\(target.path)，随包旧数据或开发副本）——"
                    + "brew 用户可 `wxkeep update-data` 获取带签名的最新数据四件套")
            case .invalid(let reason):
                print("manifest: ✗ INVALID — \(reason)")
                throw ExitCode(1)
            }
        }
    }

    struct DoctorCommand: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Read-only health check: build, SIP, AMFI watch-level notice, patch state")
        static var _commandName: String { "doctor" }

        @OptionGroup var options: Options

        @Flag(help: "Machine-readable output (single-verdict contract)")
        var json: Bool = false

        @Flag(help: "codesign 校验升级 --deep（340MB 全量校验，慢；默认快速态验主签名）")
        var deep: Bool = false

        mutating func run() throws {
            try WeChatApp.validate(options.app)
            let config = try Config.load(explicit: options.config)
            let report = Doctor.run(app: options.app, config: config, explicitConfigPath: options.config, deep: deep)
            if json {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let data = try encoder.encode(report)
                print(String(data: data, encoding: .utf8)!)
            } else {
                print(Doctor.render(report))
            }
            // 145 轮（143 调研 #2 落地）：非零退出码 = 「需立即处置」信号面，
            // 供脚本/GUI 无需解析文案即可判警。口径（有意收窄——普通状态值
            // 不算错，unprotected/partial 是事实不是故障）：
            //   journal != nil            残留未确认事务（可能半写，先收口；
            //                             外 app 克隆残留不计——机读位
            //                             journal_foreign，153 轮补进合同）
            //   signature_valid == false  启动必崩态（字节已改+陈旧签名）
            //   overall == mixed          半套态
            //   overall == unsupported_build  微信构建目录不识（数据待更新）
            //   manifest == "invalid:…"   随包数据被改（供应链门拒绝面）
            //   runtimeLcMixed            dyld 必崩混合态（LC 在场 dylib 缺，
            //                             146 轮 C-02；机读位 runtime_lc_mixed
            //                             ——151 轮补进 JSON 合同）
            // watch 级提示（amfiRisk=watch、auditState=stale、崩溃报告）按
            // 143 轮哲学不参与退出码。GUI 消费端已同轮改为「有 JSON 即信，
            // 退出码仅作诊断」——合同见 README doctor 节与 GUI 源码注释。
            // 146 轮 P1-10：判定抽为 Doctor.needsAttention 纯函数（合成
            // Report 全组合可测——CLI 子进程面签名夹具不可 codesign，纯函数
            // 面才是合同的完整覆盖）。
            if Doctor.needsAttention(report) {
                throw ExitCode(1)
            }
        }
    }
}
