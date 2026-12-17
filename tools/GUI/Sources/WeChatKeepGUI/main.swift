// WeChatKeepGUI — wxkeep 的菜单栏面板（零依赖，AppKit）。
//
// 职责刻意收窄：只做【只读状态展示 + 命令代备】。patch/restore 需 root，
// GUI 不做提权（那是特权助手要解决的独立课题），改为把 doctor 给出的
// next_command 一键复制 / 一键在终端执行——诚实且无攻击面。
//
// CLI 定位顺序（146 轮 P3：头注释同步现状——145 轮起已补 Apple Silicon
// brew 默认位，旧注释漏列）：环境变量 WXKEEP_GUI_CLI → 可执行文件同目录 →
// /opt/homebrew/bin/wxkeep（Apple Silicon brew 前缀）→ /usr/local/bin/wxkeep
// （Intel brew 位）。

import AppKit
import UserNotifications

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

/// overall → 人话（146 轮 P2：补 mixed / unsupported_build 两态映射——
/// 此前落 key 原文；口径对齐 CLI doctor 注释「overall == mixed 半套态 /
/// unsupported_build 微信构建目录不识（数据待更新）」WxkeepCLI.swift 同段）。
let overallText: [String: String] = [
    "protected": "✅ 已防护",
    "partial": "🟡 部分防护",
    "unprotected": "⛔️ 未防护",
    "mixed": "🟠 半套态（部分点位已打补丁——按下方处方处置）",
    "unsupported_build": "❔ 微信构建不识（数据待更新——先跑 wxkeep update-data）",
]

/// overall → 菜单栏图标（146 轮 P2：mixed/unsupported_build 显式映射，
/// 不再与 unprotected 共用默认 ⚠️）。
let overallIcons: [String: String] = [
    "protected": "🛡",
    "partial": "🧯",
    "unprotected": "⚠️",
    "mixed": "🧯",
    "unsupported_build": "❔",
]

/// 期望的 CLI 版本（146 轮 P2 G-05 版本握手）：与 Sources/wxkeep/
/// WxkeepCLI.swift 的 WxkeepVersion.current 同步 bump——GUI 随仓库发版，
/// 机器上的 CLI 落后（如 brew 仍在 0.2.17）时首行提示 brew upgrade。
let expectedCLIVersion = "0.2.20"

/// 146 轮 P2 G-02：子进程收口统一走 SafeRun——terminationHandler + 整体
/// 超时 + 超时强杀。此前 runDoctor 在串行队列内 readDataToEndOfFile
/// (deadline: 15s) 之后**裸 waitUntilExit**：doctor 子进程挂过 15s 时
/// readData 超时返回，waitUntilExit 永久阻塞队列——此后所有刷新永不执行
///（菜单永久停在旧值）。现保证 timeout 内必然返回，且超时路径 SIGTERM →
/// 2s 宽限 → SIGKILL 把进程收掉（管道 EOF → 读侧 handler 收尾），队列不死。
/// G-05 同轮：stderr 不再丢 /dev/null——readabilityHandler 进环形缓冲
///（只留最后 ~2KB），随 Outcome 上浮（UI 展示 + NSLog）。
enum SafeRun {
    struct Outcome {
        var stdout = Data()
        var stderrTail = ""
        var exitCode: Int32?
        var timedOut = false
        var launchError: String?
    }

    /// stderr 环形缓冲上限（只留尾巴，够判「挂在哪」）。
    static let stderrTailLimit = 2048
    /// stdout 累积上限：doctor JSON 远小于此；越限继续排空（防管道塞死）
    /// 但不再累积——防御性上限，防异常 CLI 刷爆内存。
    static let stdoutLimit = 8 * 1024 * 1024

    static func run(executableURL: URL, arguments: [String], timeout: TimeInterval) -> Outcome {
        var out = Outcome()
        let p = Process()
        p.executableURL = executableURL
        p.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe

        final class PipeBox {
            let lock = NSLock()
            var data = Data()
            var eof = false
        }
        let outBox = PipeBox()
        let errBox = PipeBox()

        // 读侧全异步（readabilityHandler 在后台队列回调）：进程退出/被杀 →
        // 管道 EOF（availableData 为空）→ handler 自行摘除。没有任何阻塞读，
        // 队列线程只等信号量——这是 G-02「队列不死」的关键。
        outPipe.fileHandleForReading.readabilityHandler = { fh in
            let d = fh.availableData
            if d.isEmpty {
                fh.readabilityHandler = nil
                outBox.lock.lock(); outBox.eof = true; outBox.lock.unlock()
                return
            }
            outBox.lock.lock()
            if outBox.data.count < stdoutLimit { outBox.data.append(d) }
            outBox.lock.unlock()
        }
        errPipe.fileHandleForReading.readabilityHandler = { fh in
            let d = fh.availableData
            if d.isEmpty {
                fh.readabilityHandler = nil
                errBox.lock.lock(); errBox.eof = true; errBox.lock.unlock()
                return
            }
            errBox.lock.lock()
            errBox.data.append(d)
            if errBox.data.count > stderrTailLimit {
                errBox.data = Data(errBox.data.suffix(stderrTailLimit))
            }
            errBox.lock.unlock()
        }

        let sem = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in sem.signal() }
        do { try p.run() } catch {
            // 启动失败（ENOENT 等）：摘 handler 防闭包悬挂，直接返回。
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            out.launchError = "\(error)"
            return out
        }
        out.timedOut = sem.wait(timeout: .now() + timeout) == .timedOut
        if out.timedOut {
            // 先 SIGTERM 给 doctor 自清理机会；2s 不退再 SIGKILL（kill 后
            // 进程必死，第二次 wait 只是兜底，理论不会再超时）。SIGKILL 走
            // POSIX kill(pid, sig)——Apple SDK 的 Process 只有 terminate()
            //（SIGTERM）/interrupt()（SIGINT），没有 kill() 成员。
            p.terminate()
            if sem.wait(timeout: .now() + 2) == .timedOut {
                kill(p.processIdentifier, SIGKILL)
                _ = sem.wait(timeout: .now() + 2)
            }
        }
        // terminationStatus 只在进程已退出时合法（sem 成功即 handler 已发；
        // 兜底再查 isRunning 防极端路径读垃圾值）。
        if !p.isRunning { out.exitCode = p.terminationStatus }
        // 进程已死 → EOF 已到/将至；短暂 join 读侧收齐最后一批字节（≤2s），
        // 不阻塞队列——超不了总期限的量级。
        let joinDeadline = Date().addingTimeInterval(2)
        while Date() < joinDeadline {
            outBox.lock.lock(); let outDone = outBox.eof; outBox.lock.unlock()
            errBox.lock.lock(); let errDone = errBox.eof; errBox.lock.unlock()
            if outDone && errDone { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        outBox.lock.lock(); out.stdout = outBox.data; outBox.lock.unlock()
        errBox.lock.lock()
        // lossy 解码：尾巴可能切在多字节 UTF-8 中间，不能因半个字丢整段。
        out.stderrTail = String(decoding: errBox.data, as: UTF8.self)
        errBox.lock.unlock()
        return out
    }
}

/// 146 轮 P2 G-05：与 CLI 的版本握手结果（启动时跑一次 `wxkeep --version`）。
enum CliVersionCheck {
    case unchecked
    case ok(found: String)
    /// CLI 落后于 GUI 期望版本（如 brew 还在 0.2.17、仓库已 0.2.20）。
    case behind(found: String)
    /// 全候选位都没有可执行的 wxkeep。
    case notFound
    /// --version 调用异常（启动失败/非零退出/输出不像版本号）。
    case unreadable(detail: String)
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    /// doctor 子进程挂死收口（146 轮 G-02：SafeRun 整体超时 + 强杀）。145 轮
    /// 用过 15s 的读期限；现放宽到 30s——doctor 内部跑 codesign/spctl/崩溃
    /// 扫描，慢盘冷缓存下 15s 偏紧；关键是「必然返回」，不再是裸 waitUntilExit。
    let doctorTimeout: TimeInterval = 30

    // MARK: CLI 定位

    /// CLI 绝对路径。146 轮复核补充：原 lazy var cliPath 首次访问发生在
    /// doctorQueue 后台线程，与主线程读回退提示存在竞态——现改为启动时
    ///（主线程）resolveCLI() 一次性定死。
    private(set) var cliPath = ""
    /// 146 轮 P2：WXKEEP_GUI_CLI 指定的路径不可执行时不再**静默回退**——
    /// 记提示进 UI（此前环境变量指错路径只会在菜单深处看到错误路径，用户
    /// 不知道自己设的变量没生效）。
    private(set) var cliEnvFallbackNote: String?
    /// 全候选位都找不到可执行 wxkeep 时的提示（连同候选序一起展示）。
    private(set) var cliMissingNote: String?

    /// 定位顺序（145 轮 P1 修 + 146 轮注释同步）：环境变量 → 可执行文件
    /// 同目录 → Apple Silicon brew 默认位（/opt/homebrew/bin，2020 后全部
    /// Mac 的 brew 前缀）→ Intel brew 位。此前缺 /opt/homebrew = 最常见
    /// 安装形态下 GUI 永远读不到 CLI。
    func resolveCLI() {
        let env = ProcessInfo.processInfo.environment["WXKEEP_GUI_CLI"]
        let beside = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
            .appendingPathComponent("wxkeep").path
        let candidates = [env, beside, "/opt/homebrew/bin/wxkeep", "/usr/local/bin/wxkeep"]
            .compactMap { $0 }
        for c in candidates {
            if FileManager.default.isExecutableFile(atPath: c) { cliPath = c; break }
            if c == env {
                cliEnvFallbackNote = "WXKEEP_GUI_CLI 指定的路径不可执行：\(env ?? "?")（已回退自动定位）"
            }
        }
        if cliPath.isEmpty {
            cliPath = candidates.last ?? "/usr/local/bin/wxkeep"
            cliMissingNote = "未找到可执行的 wxkeep（找过：\(candidates.joined(separator: " → "))）"
        }
    }

    // MARK: 状态

    enum Phase { case firstLoad, ready, failed }
    /// 首轮 doctor 前后与失败态的区分（146 轮 P2：首轮不空白菜单、失败有
    /// 独立图标且下一轮成功后复位）。
    private(set) var phase: Phase = .firstLoad
    var lastReport: DoctorReport?
    /// 最近一轮 doctor 的 stderr 尾巴（146 轮 G-05：失败时 UI 展示 + NSLog）。
    private(set) var lastStderrTail = ""
    /// 最近一轮 doctor 是否超时强杀（失败分支给专门文案，与普通失败区分）。
    private(set) var lastTimedOut = false
    /// 版本握手结果（启动时算一次；只在主线程写）。
    private(set) var cliVersionCheck: CliVersionCheck = .unchecked

    let doctorQueue = DispatchQueue(label: "wxkeep.gui.doctor", qos: .userInitiated)
    /// 148 轮复核：刷新合并化状态（主线程独占写——apply/refresh 均主线程）。
    var doctorInFlight = false
    var lastRefreshAt = Date.distantPast
    /// 148 轮复核（P3）：doctor 完成落在菜单展开期间时，不在 AppKit 展开
    /// 态里 removeAllItems（未定义行为，闪退/错乱风险）——记脏标记，菜单
    /// 关闭（menuDidClose）再重绘。
    var menuNeedsRebuildWhenClosed = false
    /// NSMenu 无公开 isVisible——用 delegate 开合回调自跟踪（主线程回调）。
    var menuIsVisible = false

    // MARK: 周期刷新 + 状态变化通知（145 轮登记项落地）

    /// 菜单不开也保持图标/状态新鲜：每 refreshInterval 后台跑一轮 doctor
    ///（与菜单展开路径共用 doctorInFlight/3s 去重——定时 tick 撞上手动
    /// 刷新不会双跑）。doctor 内部跑 codesign/spctl/崩溃扫描，15 分钟
    /// 一轮对电池与 CPU 都可忽略；比菜单态陈旧 15 分钟内是设计内窗口。
    static let refreshInterval: TimeInterval = 15 * 60
    /// 150 轮 P2：Timer.scheduledTimer 在 App Nap 下会被冻结推迟——accessory
    /// 应用菜单不开恰是本功能的目标场景（用户几小时不点图标），Nap 期间
    /// doctor 不轮询、UNNotification 不发，「自升级冲掉补丁」通知整体延迟
    /// 到 Nap 解除。NSBackgroundActivityScheduler 是系统为该场景设计的
    /// 调度器（与 power management 协商，Nap 下照常按间隔唤醒）。
    var activityScheduler: NSBackgroundActivityScheduler?

    /// 最近一次**成功** doctor 的 overall（通知变化检测的基准；失败轮不
    /// 参与比较——瞬态 doctor 失败不制造「状态变化」噪声）。
    var lastSuccessfulOverall: String?
    /// 通知授权结果（启动时请求一次；拒绝/异常 = 纯图标面，不重试打扰）。
    var notificationsEnabled = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem.button?.title = "🛡"
        resolveCLI()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        setupNotifications()
        let scheduler = NSBackgroundActivityScheduler(
            identifier: "wxkeep.gui.periodic-doctor")
        scheduler.interval = Self.refreshInterval
        scheduler.repeats = true
        scheduler.qualityOfService = .background
        scheduler.schedule { [weak self] completion in
            // 151 轮 P2（lane3）：调度器回调在系统私有**后台队列**执行（旧
            // Timer 恰在主 runloop——150 轮替换时丢掉了这层保证），而
            // dispatchDoctorRefresh 读写 doctorInFlight/lastRefreshAt
            // （上主线程独占写不变量）——tick 撞上菜单展开/启动首轮即数据
            // 竞态。先 hop 主队列再进合并门；completion 照旧即时回调。
            DispatchQueue.main.async { self?.dispatchDoctorRefresh() }
            completion(.finished)
        }
        activityScheduler = scheduler
        // 146 轮 P2：启动即渲染「检查中…」，首轮 doctor 前不再空白菜单。
        rebuildMenu(nil)
        // 150 轮 P3：首轮 doctor 进去重门（doctorInFlight 预置）——启动后
        // 40s 窗内用户点图标不再排第二轮串行 doctor（结果幂等，纯浪费
        // 一轮 codesign/spctl）。
        doctorInFlight = true
        lastRefreshAt = Date()
        doctorQueue.async { [weak self] in
            guard let self else { return }
            let vc = self.computeVersionCheck()   // G-05：启动握手一次
            let outcome = self.runDoctor()
            DispatchQueue.main.async {
                self.cliVersionCheck = vc
                self.doctorInFlight = false
                self.apply(outcome)
            }
        }
    }

    /// 状态变化系统通知（可选能力）：微信自升级把补丁冲掉（overall 翻成
    /// unsupported_build/mixed）是「图标变了但用户没在看菜单」的静默失守
    /// ——通知把失守变成主动推送。授权拒绝时一切照旧（图标面不受影响）；
    /// 裸进程（swift run，无 bundle id）UNUserNotificationCenter 会抛异常
    /// ——bundle 门先挡。
    func setupNotifications() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert]) { [weak self] granted, err in
            DispatchQueue.main.async {
                self?.notificationsEnabled = granted
                if let err { NSLog("wxkeep-gui 通知授权失败: \(err)") }
            }
        }
    }

    func postOverallChangeNotification(from old: String, to new: String, build: String) {
        let content = UNMutableNotificationContent()
        content.title = "WeChatKeep 防护状态变化"
        let oldText = overallText[old] ?? old
        let newText = overallText[new] ?? new
        content.body = "构建 \(build)：\(oldText) → \(newText)——点菜单栏图标查看处方"
        let request = UNNotificationRequest(identifier: UUID().uuidString,
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { err in
            if let err { NSLog("wxkeep-gui 通知投递失败: \(err)") }
        }
    }

    /// doctor 调度公共尾段（菜单展开/定时 tick 共用；去重门共用）。
    func dispatchDoctorRefresh() {
        if doctorInFlight { return }
        if Date().timeIntervalSince(lastRefreshAt) < 3 { return }
        doctorInFlight = true
        lastRefreshAt = Date()
        doctorQueue.async { [weak self] in
            guard let self else { return }
            let outcome = self.runDoctor()
            DispatchQueue.main.async {
                self.doctorInFlight = false
                self.apply(outcome)
            }
        }
    }

    /// 145 轮 P2：refresh 改后台队列 + 主线程回 UI——菜单展开回调里同步
    /// waitUntilExit 会让每次点图标 UI 冻结到 doctor 跑完（doctor 内部跑
    /// codesign/spctl/崩溃扫描，秒级）；先渲染 lastReport 旧值再异步刷新。
    /// 146 轮 G-02：子进程收口改 SafeRun——串行队列内最长阻塞 doctorTimeout
    /// 必然返回（超时强杀），不再可能被裸 waitUntilExit 永久卡死。
    /// 148 轮复核（P3）：合并化——在飞时不再排队（每次菜单展开都排一轮
    /// doctor，快速连点 = N 轮串行 codesign/spctl，菜单长时陈旧且无法取消）；
    /// 3s 内重复展开直接复用旧报告。
    @objc func refresh(_ sender: Any?) {
        rebuildMenu(lastReport)   // nil 时按 phase 渲染「检查中…」或失败态
        dispatchDoctorRefresh()
    }

    func runDoctor() -> SafeRun.Outcome {
        // 145 轮 doctor 退出码合同：非零 = 需处置信号面，报告本身仍有效——
        // 有 JSON 即信任，退出码只作状态图标诊断，不再吞报告。
        return SafeRun.run(executableURL: URL(fileURLWithPath: cliPath),
                           arguments: ["doctor", "--json"],
                           timeout: doctorTimeout)
    }

    /// 主线程应用一轮 doctor 结果：状态变量 + 重绘（所有共享状态只在主线程写）。
    func apply(_ o: SafeRun.Outcome) {
        lastStderrTail = o.stderrTail.trimmingCharacters(in: .whitespacesAndNewlines)
        lastTimedOut = o.timedOut
        // 146 轮 G-05：doctor stderr 不再 /dev/null——有输出即 NSLog 全量
        // 尾巴供 Console 检索；失败时 UI 同步展示。
        if !lastStderrTail.isEmpty {
            NSLog("wxkeep-gui doctor stderr: \(lastStderrTail)")
        }
        // 148 轮复核（P3）：菜单展开中不重绘（AppKit 未定义行为）——状态
        // 已更新，重绘推迟到 menuDidClose。
        let menuOpen = menuIsVisible
        if let r = DoctorReport(json: o.stdout) {
            // 状态变化通知：只在两个**成功**轮之间比较（失败轮不参与）。
            let prev = lastSuccessfulOverall
            lastSuccessfulOverall = r.overall
            if let prev, prev != r.overall {
                // 153 轮 lane③ F9：投递前实时查授权（notificationsEnabled 是
                // 启动时一次性快照——用户事后在系统设置补授权，重启 GUI 前
                // 状态变化通知静默失效）。getNotificationSettings 回调在
                // 后台队列，跳主队列后判发（投递本体线程安全，判发读
                // prev/r 在主线程快照内已定）。
                let from = prev, to = r.overall, build = r.build
                guard Bundle.main.bundleIdentifier != nil else { return }
                UNUserNotificationCenter.current().getNotificationSettings { s in
                    DispatchQueue.main.async {
                        self.notificationsEnabled = (s.authorizationStatus == .authorized)
                        guard self.notificationsEnabled else { return }
                        self.postOverallChangeNotification(from: from, to: to, build: build)
                    }
                }
            }
            lastReport = r
            phase = .ready
            if menuOpen { menuNeedsRebuildWhenClosed = true } else { rebuildMenu(r) }
        } else {
            lastReport = nil
            phase = .failed
            if menuOpen { menuNeedsRebuildWhenClosed = true } else { rebuildMenu(nil) }
        }
    }

    // MARK: 菜单绘制

    func rebuildMenu(_ report: DoctorReport?) {
        let menu = statusItem.menu!
        menu.removeAllItems()

        guard let r = report else {
            // 146 轮 P2（失败图标不复位）：失败态此前不设图标——上一轮的
            // 旧图标（可能是 🛡）原样挂着误导；现在失败给 ❌，下一轮成功
            // 走 ready 分支自然复位。
            // 148 轮复核（P3）：首轮「检查中…」给独立图标 ⏳——旧代码在
            // firstLoad 分支前就置 ❌，首次体检期间图标读作「失败」而菜单
            // 说「检查中」，与 146「失败要有独立图标」的本意自相矛盾。
            statusItem.button?.title = (phase == .firstLoad) ? "⏳" : "❌"

            if phase == .firstLoad {
                // 146 轮 P2（首轮空菜单）：启动到首轮 doctor 返回之间不再空白。
                menu.addItem(withTitle: "检查中…（wxkeep doctor --json）", action: nil, keyEquivalent: "").isEnabled = false
                menu.addItem(.separator())
                menu.addItem(withTitle: "刷新", action: #selector(refresh(_:)), keyEquivalent: "r").target = self
                menu.addItem(quitItem())
                return
            }

            // 失败态：普通失败 / 超时强杀分文案（146 轮 G-02 产物）。
            menu.addItem(withTitle: lastTimedOut
                ? "doctor 超时（\(Int(doctorTimeout))s）已强杀——CLI 可能挂死"
                : "无法读取 wxkeep（doctor --json 失败）", action: nil, keyEquivalent: "").isEnabled = false
            // 146 轮 G-05：stderr 尾巴上浮（压缩成单行防撑爆菜单，全量在 NSLog）。
            if !lastStderrTail.isEmpty {
                let oneLine = lastStderrTail
                    .replacingOccurrences(of: "\n", with: " ⏎ ")
                    .replacingOccurrences(of: "\t", with: " ")
                let clipped = oneLine.count > 160 ? String(oneLine.prefix(160)) + "…" : oneLine
                menu.addItem(withTitle: "CLI stderr：\(clipped)", action: nil, keyEquivalent: "").isEnabled = false
            }
            addCliIssueItems(to: menu)
            menu.addItem(withTitle: "CLI 路径：\(cliPath)", action: nil, keyEquivalent: "").isEnabled = false
            menu.addItem(withTitle: "微信不在 /Applications？请用终端：wxkeep doctor --app <路径>", action: nil, keyEquivalent: "").isEnabled = false
            menu.addItem(.separator())
            menu.addItem(withTitle: "重试", action: #selector(refresh(_:)), keyEquivalent: "r").target = self
            menu.addItem(quitItem())
            return
        }

        // 146 轮 G-05：版本握手结果置顶（落后/未找到/异常必上首行）。
        addCliIssueItems(to: menu)

        let state = overallText[r.overall] ?? r.overall
        let head = menu.addItem(withTitle: "构建 \(r.build) — \(state)\(r.running ? "（微信运行中）" : "")",
                                action: nil, keyEquivalent: "")
        head.isEnabled = false
        for (target, value) in r.patchStates {
            let mark = value == "patched" ? "●" : (value == "pristine" ? "○" : "◐")
            menu.addItem(withTitle: "    \(mark) \(target)：\(value)", action: nil, keyEquivalent: "").isEnabled = false
        }
        // 146 轮（verdicts.prefix(3) 截断）：verdicts 全量展示——doctor 的
        // verdict 行本就是按重要性排序的处置清单，截前三行会把 AMFI/权限
        // 提示藏掉；菜单滚动成本低，信息被吞的成本高。
        for v in r.verdicts {
            let item = menu.addItem(withTitle: "    · \(v)", action: nil, keyEquivalent: "")
            item.isEnabled = false
        }
        menu.addItem(.separator())
        if !r.nextCommand.isEmpty {
            // 146 轮（错字）：「复厂」→「恢复」。
            menu.addItem(withTitle: "📋 恢复建议命令：\(r.nextCommand)", action: nil, keyEquivalent: "").isEnabled = false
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
        statusItem.button?.title = overallIcons[r.overall] ?? "⚠️"
    }

    /// 146 轮 G-05：CLI 版本握手 / 定位回退的提示行（ready 与 failed 两个
    /// 分支共用，保证 CLI 有问题时无论 doctor 成败都可见）。
    func addCliIssueItems(to menu: NSMenu) {
        switch cliVersionCheck {
        case .behind(let found):
            menu.addItem(withTitle: "⚠️ CLI 版本不匹配：CLI \(found) < GUI 期望 \(expectedCLIVersion)——brew upgrade wxkeep",
                         action: nil, keyEquivalent: "").isEnabled = false
        case .notFound:
            menu.addItem(withTitle: "⚠️ 未找到 wxkeep CLI——brew install wxkeep",
                         action: nil, keyEquivalent: "").isEnabled = false
        case .unreadable(let detail):
            menu.addItem(withTitle: "⚠️ CLI 版本握手失败——brew upgrade wxkeep（\(detail)）",
                         action: nil, keyEquivalent: "").isEnabled = false
        case .ok, .unchecked:
            break
        }
        if let note = cliEnvFallbackNote {
            menu.addItem(withTitle: "⚠︎ \(note)", action: nil, keyEquivalent: "").isEnabled = false
        }
        if let note = cliMissingNote {
            menu.addItem(withTitle: "⚠︎ \(note)", action: nil, keyEquivalent: "").isEnabled = false
        }
    }

    func quitItem() -> NSMenuItem {
        let q = NSMenuItem(title: "退出 WeChatKeep", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        q.target = NSApp
        return q
    }

    // MARK: 版本握手

    /// 146 轮 P2 G-05：启动时与 CLI 握手一次——`wxkeep --version` 与
    /// expectedCLIVersion 比对。落后 → .behind（brew upgrade 提示）；找不到
    /// → .notFound；输出不像版本号/非零退出 → .unreadable（带细节）。
    /// 同样走 SafeRun（CLI 挂死时 --version 也不会拖垮队列）。
    func computeVersionCheck() -> CliVersionCheck {
        if cliMissingNote != nil { return .notFound }
        let o = SafeRun.run(executableURL: URL(fileURLWithPath: cliPath),
                            arguments: ["--version"], timeout: 10)
        if let err = o.launchError { return .unreadable(detail: err) }
        let s = String(data: o.stdout, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // ArgumentParser 的 version 行是裸版本串（如 "0.2.17"）；正则校验
        // 防把将来换了格式的输出误当版本比对。
        guard o.exitCode == 0, !o.timedOut,
              s.range(of: #"^\d+(\.\d+)+$"#, options: .regularExpression) != nil else {
            let code = o.exitCode.map { "exit \($0)" } ?? (o.timedOut ? "超时" : "无退出码")
            return .unreadable(detail: "\(code)，输出：\(s.prefix(60))")
        }
        return compareVersions(s, expectedCLIVersion) < 0 ? .behind(found: s) : .ok(found: s)
    }

    /// 点分数字版本比较：a<b → -1，相等 → 0，a>b → 1（段数不齐按 0 补）。
    func compareVersions(_ a: String, _ b: String) -> Int {
        let av = a.split(separator: ".").map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
        let bv = b.split(separator: ".").map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
        for i in 0..<max(av.count, bv.count) {
            let x = i < av.count ? av[i] : 0
            let y = i < bv.count ? bv[i] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }

    // MARK: 命令代备

    @objc func copyNext(_ sender: Any?) {
        guard let cmd = lastReport?.nextCommand else { return }
        NSPasteboard.general.clearContents()
        // 146 轮（「在终端执行」把错误吞掉同族）：复制失败不再吞——
        // setString false 时 NSLog + 弹窗，用户至少知道去手动复制。
        if !NSPasteboard.general.setString(cmd, forType: .string) {
            notifyFailure("复制失败", detail: "无法写入剪贴板，请手动复制：\n\(cmd)")
        }
    }

    @objc func runInTerminal(_ sender: Any?) {
        guard let cmd = lastReport?.nextCommand else { return }
        // 145 轮 P3：转义序——反斜杠先替换（AppleScript 字面量的转义字符），
        // 再替换双引号。只替引号会在处方含 `\` 时改变脚本语义。
        let escaped = cmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "tell application \"Terminal\"\nactivate\ndo script \"\(escaped)\"\nend tell"
        // 146 轮（错误被吞）：原 try? 构造 + 忽略 executeAndReturnError 的
        // err——AppleScript 权限被拒/构造失败时用户点了没反应，还以为命令
        // 已执行。现构造失败与执行失败都 NSLog + 弹窗并附手动命令。
        guard let appleScript = NSAppleScript(source: script) else {
            notifyFailure("无法打开终端", detail: "AppleScript 构造失败，请手动在终端执行：\n\(cmd)")
            return
        }
        var err: NSDictionary?
        appleScript.executeAndReturnError(&err)
        if let err {
            notifyFailure("在终端执行失败", detail: "\(err)\n请手动在终端执行：\n\(cmd)")
        }
    }

    func notifyFailure(_ title: String, detail: String) {
        NSLog("wxkeep-gui \(title): \(detail)")
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.alertStyle = .warning
        alert.runModal()
    }

    // 菜单展开前先渲染上次报告并异步刷新（145 轮 P2：不再阻塞 UI 线程）
    func menuWillOpen(_ menu: NSMenu) {
        menuIsVisible = true
        refresh(nil)
    }

    // 148 轮复核（P3）：doctor 完成落在展开期间的重绘推迟至此（展开态
    // removeAllItems 是 AppKit 未定义行为）。
    func menuDidClose(_ menu: NSMenu) {
        menuIsVisible = false
        if menuNeedsRebuildWhenClosed {
            menuNeedsRebuildWhenClosed = false
            rebuildMenu(lastReport)
        }
    }
}

/// 前台横幅：accessory/LSUIElement 应用系统默认不弹前台横幅——
/// willPresent 显式 .banner 让状态变化即时可见（后台投递走系统横幅，
/// 与本回调无关；两路都覆盖）。
extension AppDelegate: UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
