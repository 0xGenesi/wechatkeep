// WeChatKeepGUI — wxkeep 的菜单栏面板（零依赖，AppKit）。
//
// 职责刻意收窄：只做【只读状态展示 + 命令代备】。patch/restore 需 root，
// GUI 不做提权（那是特权助手要解决的独立课题），改为把 doctor 给出的
// next_command 一键复制 / 一键在终端执行——诚实且无攻击面。
//
// CLI 定位顺序：环境变量 WXKEEP_GUI_CLI → 可执行文件同目录 → /usr/local/bin/wxkeep。

import AppKit

struct DoctorReport {
    let build: String
    let overall: String
    let running: Bool
    let nextCommand: String
    let verdicts: [String]
    let patchStates: [(String, String)]

    init?(json: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let build = obj["build"] as? String,
              let overall = obj["overall"] as? String else { return nil }
        self.build = build
        self.overall = overall
        self.running = (obj["running"] as? Bool) ?? false
        self.nextCommand = (obj["next_command"] as? String) ?? ""
        self.verdicts = (obj["verdicts"] as? [String]) ?? []
        var states: [(String, String)] = []
        if let ps = obj["patch_states"] as? [String: String] {
            states = ps.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }
        }
        self.patchStates = states
    }
}

let overallText: [String: String] = [
    "protected": "✅ 已防护",
    "partial": "🟡 部分防护",
    "unprotected": "⛔️ 未防护",
]

/// 带期限的管道读（145 轮 P2）：doctor 挂死时不再永久阻塞——阻塞式
/// readDataToEndOfFile 放后台线程，限期轮询结果；期限到即返回已收字节
/// （可能为空）。GUI 侧不 kill 子进程（进程表留尾可由用户重试自愈）。
extension FileHandle {
    func readDataToEndOfFile(deadline: TimeInterval) -> Data {
        final class Box {
            let lock = NSLock()
            var data = Data()
            var done = false
        }
        let box = Box()
        let thread = Thread {
            let d = self.readDataToEndOfFile()
            box.lock.lock(); box.data = d; box.done = true; box.lock.unlock()
        }
        thread.name = "wxkeep-gui-doctor-read"
        thread.start()
        let until = Date().addingTimeInterval(deadline)
        while Date() < until {
            box.lock.lock(); let done = box.done; box.lock.unlock()
            if done { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        box.lock.lock(); defer { box.lock.unlock() }
        return box.data
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    /// CLI 定位顺序（145 轮 P1 修）：环境变量 → 可执行文件同目录 →
    /// Apple Silicon brew 默认位（/opt/homebrew/bin，2020 后全部 Mac 的
    /// brew 前缀）→ Intel brew 位。此前缺 /opt/homebrew = 最常见安装形态
    /// 下 GUI 永远读不到 CLI。
    var cliCandidates: [String] {
        var out: [String] = []
        if let p = ProcessInfo.processInfo.environment["WXKEEP_GUI_CLI"] { out.append(p) }
        let beside = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
            .appendingPathComponent("wxkeep").path
        out += [beside, "/opt/homebrew/bin/wxkeep", "/usr/local/bin/wxkeep"]
        return out
    }
    lazy var cliPath: String = {
        cliCandidates.first { FileManager.default.isExecutableFile(atPath: $0) }
            ?? cliCandidates.last!
    }()
    var lastReport: DoctorReport?
    let doctorQueue = DispatchQueue(label: "wxkeep.gui.doctor", qos: .userInitiated)
    /// doctor 子进程挂死收口（141 轮 CLI 侧同款教训对齐到 GUI：无超时的
    /// readDataToEndOfFile 会让菜单展开永久挂住）。
    let doctorTimeout: TimeInterval = 15

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem.button?.title = "🛡"
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        refresh(nil)
    }

    /// 145 轮 P2：refresh 改后台队列 + 主线程回 UI——菜单展开回调里同步
    /// waitUntilExit 会让每次点图标 UI 冻结到 doctor 跑完（doctor 内部跑
    /// codesign/spctl/崩溃扫描，秒级）；先渲染 lastReport 旧值再异步刷新。
    @objc func refresh(_ sender: Any?) {
        if let r = lastReport { rebuildMenu(r) }
        doctorQueue.async { [weak self] in
            guard let self else { return }
            let report = self.runDoctor()
            DispatchQueue.main.async {
                self.lastReport = report
                self.rebuildMenu(report)
            }
        }
    }

    func runDoctor() -> DoctorReport? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cliPath)
        p.arguments = ["doctor", "--json"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        // 有 JSON 即信任（145 轮 doctor 退出码合同：非零=需处置信号面，
        // 报告本身仍然有效——退出码只作状态图标诊断，不再吞报告）。
        let data = pipe.fileHandleForReading.readDataToEndOfFile(deadline: doctorTimeout)
        p.waitUntilExit()
        if data.isEmpty { return nil }
        return DoctorReport(json: data)
    }

    func rebuildMenu(_ report: DoctorReport?) {
        let menu = statusItem.menu!
        menu.removeAllItems()

        guard let r = report else {
            menu.addItem(withTitle: "无法读取 wxkeep（doctor --json 失败）", action: nil, keyEquivalent: "")
            menu.addItem(withTitle: "CLI 路径：\(cliPath)", action: nil, keyEquivalent: "")
            menu.addItem(withTitle: "微信不在 /Applications？请用终端：wxkeep doctor --app <路径>", action: nil, keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "重试", action: #selector(refresh(_:)), keyEquivalent: "r").target = self
            menu.addItem(quitItem())
            return
        }

        let state = overallText[r.overall] ?? r.overall
        let head = menu.addItem(withTitle: "构建 \(r.build) — \(state)\(r.running ? "（微信运行中）" : "")",
                                action: nil, keyEquivalent: "")
        head.isEnabled = false
        for (target, value) in r.patchStates {
            let mark = value == "patched" ? "●" : (value == "pristine" ? "○" : "◐")
            menu.addItem(withTitle: "    \(mark) \(target)：\(value)", action: nil, keyEquivalent: "").isEnabled = false
        }
        for v in r.verdicts.prefix(3) {
            let item = menu.addItem(withTitle: "    · \(v)", action: nil, keyEquivalent: "")
            item.isEnabled = false
        }
        menu.addItem(.separator())
        if !r.nextCommand.isEmpty {
            menu.addItem(withTitle: "📋 复厂建议命令：\(r.nextCommand)", action: nil, keyEquivalent: "").isEnabled = false
            let copy = menu.addItem(withTitle: "复制命令", action: #selector(copyNext(_:)), keyEquivalent: "c")
            copy.target = self
            if !r.running {
                let run = menu.addItem(withTitle: "在终端执行…", action: #selector(runInTerminal(_:)), keyEquivalent: "t")
                run.target = self
            }
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: "刷新", action: #selector(refresh(_:)), keyEquivalent: "r").target = self
        menu.addItem(quitItem())
        statusItem.button?.title = r.overall == "protected" ? "🛡" : (r.overall == "partial" ? "🧯" : "⚠️")
    }

    func quitItem() -> NSMenuItem {
        let q = NSMenuItem(title: "退出 WeChatKeep", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        q.target = NSApp
        return q
    }

    @objc func copyNext(_ sender: Any?) {
        guard let cmd = lastReport?.nextCommand else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
    }

    @objc func runInTerminal(_ sender: Any?) {
        guard let cmd = lastReport?.nextCommand else { return }
        // 145 轮 P3：转义序——反斜杠先替换（AppleScript 字面量的转义字符），
        // 再替换双引号。只替引号会在处方含 `\` 时改变脚本语义。
        let escaped = cmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "tell application \"Terminal\"\nactivate\ndo script \"\(escaped)\"\nend tell"
        if let appleScript = try? NSAppleScript(source: script) {
            var err: NSDictionary?
            appleScript.executeAndReturnError(&err)
        }
    }

    // 菜单展开前先渲染上次报告并异步刷新（145 轮 P2：不再阻塞 UI 线程）
    func menuWillOpen(_ menu: NSMenu) { refresh(nil) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
