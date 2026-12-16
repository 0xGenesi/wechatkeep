import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Blocks WeChat's updater at the preferences layer — zero binary changes.
///
/// The Sparkle channel is prefs-driven and the accidental-upgrade risk is
/// exactly these three switches:
///   SUEnableAutomaticChecks → no update checks at all, no prompts
///   SUAutomaticallyUpdate   → never download/install without asking
///   SUSendProfileInfo       → telemetry off as a bonus
/// Writes route to the app's sandboxed container domain via cfprefd.
///
/// 诚实边界（2026-09 实证复盘）：微信 4.1.13+ 的更新管理器会在**启动时把
/// SUEnableAutomaticChecks / SUAutomaticallyUpdate 改回 1**（zengtianli 定位
/// 脚本结论 + 本机观测：两键被改回、SULastCheckTime 持续刷新）。三键中只有
/// SUSendProfileInfo 存活。改写者在 4.1.15 已定位为回归的 XAppUpdateManager
/// + Sparkle 2.6.4 fork（docs/findings-269602-updater.md 2026-09-18 节）——
/// 269602 有 mmui 周期工人的字节级目标、270099 x64 有 XAppUpdateManager
/// 四方法条目（待真机行为验证）。因此本层只是 best-effort：
/// - 旧构建 / 未重写的构建：三键有效
/// - 4.1.13+：遥测键有效，更新开关会被改回（rewrittenByApp 可检出）
/// 二进制级目标随 `wxkeep patch` 附带；升级发生后重跑 `wxkeep doctor` 重新评估。
enum UpdateGuard {
    static let domain = "com.tencent.xinWeChat"
    static let keys: [(key: String, guardedValue: String, meaning: String)] = [
        ("SUEnableAutomaticChecks", "0", "不检查更新（无弹窗；4.1.13+ 会被微信改回）"),
        ("SUAutomaticallyUpdate", "0", "绝不自动安装（4.1.13+ 会被微信改回）"),
        ("SUSendProfileInfo", "0", "关闭更新遥测上报（实测存活）"),
    ]

    struct Status {
        let key: String
        let value: String
        let guarded: Bool
        let meaning: String
    }

    /// 142 P3 哨兵值：root 语境委托链不可用（ssh 无 GUI 会话/登录窗口态）
    /// 时读侧不再静默回落 root 自己的域——读 `<unset>` 会喂给 rewritten()
    /// 一个假「微信改回」告警。不可读 ≠ 失守。
    static let unreadableSentinel = "<unreadable>"

    static func read() -> [Status] {
        // 142 P3：root 且委托链不可用 → 全量不可读（不落 root 域）
        if geteuid() == 0, consoleUserDelegation() == nil {
            return keys.map { spec in
                Status(key: spec.key, value: unreadableSentinel,
                       guarded: false, meaning: spec.meaning)
            }
        }
        return keys.map { spec in
            // root 语境经 defaultsArgs 委托控制台用户读（与写侧同款）——
            // 否则 sudo status 读的是 root 自己的域，误报「未开启」。
            let args = defaultsArgs(["read", domain, spec.key])
            let result = Shell.run(args[0], Array(args.dropFirst()))
            let value = result.status == 0
                ? result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                : "<unset>"
            return Status(key: spec.key, value: value,
                          guarded: value == spec.guardedValue, meaning: spec.meaning)
        }
    }

    static var allGuarded: Bool { read().allSatisfy(\.guarded) }

    /// 上次成功写防护的标记（用户级数据目录，内容=时间戳）。
    static var markerURL: URL { Config.userDataURL.appendingPathComponent("update-guard.marker") }

    /// 「写过 0、现在读到 1」→ 微信已把更新开关改回（4.1.13+ 已知行为），
    /// 偏好层防护失守。从未写过（无标记）则不判定。纯函数便于测试。
    static func rewritten(_ statuses: [Status], markerExists: Bool) -> Bool {
        guard markerExists else { return false }
        // 142 P3：不可读态不判失守（假「微信改回」告警根除）
        if statuses.contains(where: { $0.value == unreadableSentinel }) { return false }
        // 145 轮 P3：键被删（<unset>）≠ 被改回 1——手动 defaults delete
        // 复位域时旧逻辑照样报「微信已改回」，显示值与 verdict 同屏矛盾。
        if statuses.contains(where: { $0.value == "<unset>" }) { return false }
        let toggles: Set<String> = ["SUEnableAutomaticChecks", "SUAutomaticallyUpdate"]
        return statuses.contains { toggles.contains($0.key) && !$0.guarded }
    }

    static var rewrittenByApp: Bool {
        rewritten(read(), markerExists: FileManager.default.fileExists(atPath: markerURL.path))
    }

    /// Applies all three guarded values. Idempotent.
    @discardableResult
    static func disable() -> Bool {
        let ok = apply(guarded: true)
        if ok {
            // 146 轮 P1-7：marker 写入此前 `try?` 直写——sudo patch 场景下
            // 目录缺失由 createDirectory 补，但新建目录/文件落 **root 属主**
            //（真机证据：update-guard.marker root 属主在场）→ 此后非 sudo
            // 的 marker 写静默失败，rewrittenByApp「微信改回」检测链静默
            // 死亡。走 ensureUserDataDir（含 chownToRealUser）+ 0600 与其它
            // userData 写事务同规；写失败显式告警（静默 try? 正是本条根因）。
            do {
                try Config.ensureUserDataDir(markerURL.deletingLastPathComponent())
                try SafeWrite.overwrite(
                    Data("\(Date().timeIntervalSince1970)".utf8), to: markerURL,
                    permissions: 0o600)
                RealUser.chownToRealUser(markerURL)
            } catch {
                Config.noteToStderr("⚠️ update-guard marker 写入失败（\(error.localizedDescription)）"
                    + "——「微信改回」检测将失明：\(markerURL.path)")
            }
        }
        return ok
    }

    /// Restores update checks (user asked for it explicitly).
    @discardableResult
    static func enable() -> Bool {
        // 用户明确要求恢复更新——改回检测标记一并清除（不再把后续的 1 判为「微信改回」）。
        // 152 轮 lane2 P3-8：remove 失败此前 `try?` 静默——存量机器（146 修复
        // 前 root 属主 marker + root 属主目录）删除必败，「微信改回」从此
        // 永久假警报且与用户刚做的选择同屏矛盾。显式告警（与 146 P1-7 的
        // disable 写失败告警对称）。
        do {
            try FileManager.default.removeItem(at: markerURL)
        } catch let e as NSError where e.domain == NSCocoaErrorDomain
            && e.code == CocoaError.Code.fileNoSuchFile.rawValue {
            // marker 本就不在：正常路径，不告警
        } catch {
            Config.noteToStderr("⚠️ update-guard marker 删除失败（\(error.localizedDescription)）"
                + "——「微信已把更新开关改回」检测将从此永久假警报；"
                + "请手工删除：\(markerURL.path)")
        }
        return apply(guarded: false)
    }

    /// Root context (sudo patch) writes to ROOT's prefs — cfprefd drops or
    /// misroutes them for the user-owned sandboxed domain. Delegate to the
    /// console user via launchctl asuser so the write lands in THEIR plist.
    /// 委托链不可用（console 为空/root/uid 不可解析——ssh 无 GUI 会话、登录
    /// 窗口态）返回 nil（111 轮修：写侧此前回落 root 直写 /var/root 域，
    /// 验证读同域读回「0」互相印证 →「✓ 已写入」而微信读的还是用户域）。
    static func consoleUserDelegation() -> (user: String, uid: String)? {   // 123 轮：CLI 侧 ssh/sudo 文案判别复用
        guard geteuid() == 0 else { return nil }
        let consoleUser = Shell.run("/usr/bin/stat", ["-f", "%Su", "/dev/console"]).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !consoleUser.isEmpty, consoleUser != "root",
              let uidNum = Int(Shell.run("/usr/bin/id", ["-u", consoleUser]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        return (consoleUser, String(uidNum))
    }

    private static func defaultsArgs(_ args: [String]) -> [String] {
        guard let dlg = consoleUserDelegation() else { return ["/usr/bin/defaults"] + args }
        return ["/bin/launchctl", "asuser", dlg.uid,
                "/usr/bin/sudo", "-u", dlg.user, "/usr/bin/defaults"] + args
    }

    private static func apply(guarded: Bool) -> Bool {
        // root 语境委托链不可用 → 如实失败（不写 root 域假成功）。
        if geteuid() == 0 && consoleUserDelegation() == nil { return false }
        // enable 只恢复两个更新开关（108 轮修）：SUSendProfileInfo 是遥测键，
        // 「恢复更新检查」的用户意图不含顺手打开遥测。
        let targets = guarded ? keys : keys.filter { $0.key != "SUSendProfileInfo" }
        for spec in targets {
            let value = guarded ? "false" : "true"   // defaults CLI 需要 true/false 字面量
            let args = defaultsArgs(["write", domain, spec.key, "-bool", value])
            _ = Shell.run(args[0], Array(args[1...]))
        }
        // 145 轮 P3（143 A-8 同型门补全）：root 下 killall 无属主过滤会把
        // -hup 打到全部已登录用户的 cfprefsd。委托语境按目标 uid 过滤，
        // 与 PrivacyGuard.disable 同款；普通用户直跑本就限自身属主。
        if geteuid() == 0, let dlg = consoleUserDelegation() {
            _ = Shell.run("/usr/bin/killall", ["-u", dlg.uid, "-hup", "cfprefsd"])
        } else {
            _ = Shell.run("/usr/bin/killall", ["-hup", "cfprefsd"])
        }
        // 按方向校验期望终态（108 轮修）：旧实现恒验 allGuarded（全 0）——
        // enable 成功写入后被报「未生效」，写被 cfprefd 丢弃（微信运行中）
        // 反被报成功，方向全反。
        let statuses = read()
        return guarded
            ? statuses.allSatisfy(\.guarded)
            : statuses.filter { $0.key != "SUSendProfileInfo" }.allSatisfy { $0.value == "1" }
    }

    static func render(_ statuses: [Status]) -> String {
        statuses.map { status in
            let mark = status.guarded ? "✓" : "✗"
            return "  [\(mark)] \(status.key) = \(status.value)  (\(status.meaning))"
        }.joined(separator: "\n")
    }
}
