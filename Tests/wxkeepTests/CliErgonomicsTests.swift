import Foundation
import Testing
import ArgumentParser
@testable import wxkeep

/// 146 轮真机全命令矩阵的回归锁：用户最顺手的写法此前一执行就 exit 64。
/// 全部走 `parseAsRoot`（抛错不 exit），不触发 main 的进程退出。
struct CliErgonomicsTests {

    // MARK: C1 —— 选项置于子命令之前（`wxkeep --config X doctor`）

    /// 144 轮登记「--config 须置子命令后（ArgumentParser 全局选项不存在），
    /// 新手坑两次」——146 轮根命令挂同款选项组后，两种位置皆可。
    @Test func optionsAcceptedBeforeSubcommand() throws {
        // 147 轮 CI 修正：`-a` 的 transform 在解析期校验 .app 形态（CI runner
        // 无 /Applications/WeChat.app → parse 即抛）。--app 形态门用临时合成
        // 夹具过门（只验 Contents/Info.plist 在场）；未给 -a 的缺省断言保持
        // 常量比对（无 IO）。
        let fake = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-cli-erg-\(UUID().uuidString).app", isDirectory: true)
        try FileManager.default.createDirectory(
            at: fake.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try "{}".write(to: fake.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: fake) }

        let doctor = try Wxkeep.parseAsRoot(["--config", "/tmp/x.json", "doctor"])
        guard let cmd = doctor as? Wxkeep.DoctorCommand else {
            Issue.record("expected DoctorCommand, got \(doctor)")
            return
        }
        #expect(cmd.options.config == "/tmp/x.json")
        #expect(cmd.options.app.path == "/Applications/WeChat.app")   // 未给 --app = 缺省

        let patch = try Wxkeep.parseAsRoot(["-a", fake.path, "-c", "/tmp/y.json",
                                            "patch", "--dry-run", "--variant", "keeptip"])
        guard let patchCmd = patch as? Wxkeep.Patch else {
            Issue.record("expected Patch, got \(patch)")
            return
        }
        #expect(patchCmd.options.config == "/tmp/y.json")
        #expect(patchCmd.options.app.path == fake.standardizedFileURL.path)
        #expect(patchCmd.dryRun && patchCmd.variant == .keeptip)
    }

    /// 原有写法（选项在子命令之后）不受影响。
    @Test func optionsAfterSubcommandStillWork() throws {
        let doctor = try Wxkeep.parseAsRoot(["doctor", "--config", "/tmp/after.json", "--json"])
        guard let cmd = doctor as? Wxkeep.DoctorCommand else {
            Issue.record("expected DoctorCommand, got \(doctor)")
            return
        }
        #expect(cmd.options.config == "/tmp/after.json")
        #expect(cmd.json)
    }

    // MARK: C2 —— guard 的子命令式简写（`wxkeep update-guard status`）

    @Test func guardAcceptsPositionalAction() throws {
        let status = try Wxkeep.parseAsRoot(["update-guard", "status"])
        guard let ug = status as? Wxkeep.UpdateGuardCommand else {
            Issue.record("expected UpdateGuardCommand, got \(status)")
            return
        }
        #expect(ug.actionPositional == .status && ug.action == nil)

        let flag = try Wxkeep.parseAsRoot(["update-guard", "--action", "on"])
        guard let ugFlag = flag as? Wxkeep.UpdateGuardCommand else {
            Issue.record("expected UpdateGuardCommand, got \(flag)")
            return
        }
        #expect(ugFlag.action == .on && ugFlag.actionPositional == nil)

        let privacy = try Wxkeep.parseAsRoot(["privacy-guard", "status"])
        guard let pg = privacy as? Wxkeep.PrivacyGuardCommand else {
            Issue.record("expected PrivacyGuardCommand, got \(privacy)")
            return
        }
        #expect(pg.actionPositional == .status)
    }

    /// --action 与位置参数二选一：一致放行、不一致拒、都没给走缺省。
    @Test func resolveActionCombinesFlagAndPositional() throws {
        typealias A = Wxkeep.UpdateGuardCommand.Action
        // 逐例拆开（泛型 + 抛错 + 成员推断合在一个表达式里会让 type-check
        // 超时）。
        let positionalOnly = try Wxkeep.resolveAction(flag: A?.none, positional: A?.some(.status), default: A.off)
        #expect(positionalOnly == .status)
        let flagOnly = try Wxkeep.resolveAction(flag: A?.some(.on), positional: A?.none, default: A.off)
        #expect(flagOnly == .on)
        let bothAgree = try Wxkeep.resolveAction(flag: A?.some(.on), positional: A?.some(.on), default: A.off)
        #expect(bothAgree == .on)
        let noneGiven = try Wxkeep.resolveAction(flag: A?.none, positional: A?.none, default: A.off)
        #expect(noneGiven == .off)
        let mismatch = try? Wxkeep.resolveAction(flag: A?.some(.on), positional: A?.some(.status), default: A.off)
        #expect(mismatch == nil, "不一致二选一必须抛 ValidationError")
    }
}
