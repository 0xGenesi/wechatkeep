import Foundation

/// 当前进程可执行文件的绝对路径解析（146 轮 P1-1）。
///
/// 此前 11 处直接 `URL(fileURLWithPath: CommandLine.arguments[0])`：PATH
/// 调用（brew 用户标准写法 `wxkeep …`）下 argv[0] 是裸名 `"wxkeep"`，
/// Foundation 相对 **cwd** 解析 → exe 侧候选变成 cwd 的 8 层祖先链（146
/// 轮 P0 A-1 的根因：祖先目录放无清单 config.json 即被装载）、brew 随包
/// 四件套对 PATH 调用永不可达、verify worker spawn 得到不存在的路径
/// exit 127 被 arm64 良性化 → 行为验证从未真正做过。
///
/// 解析序（层层回落）：
/// 1. `_NSGetExecutablePath` —— 内核记录的启动路径，PATH 调用下同样是
///    绝对路径（shell 解析 PATH 后 execve；sudo 亦然）；相对形态按 cwd 展开。
/// 2. argv[0] —— 绝对直接用；带 `/` 按 cwd 展开；裸名按 PATH 逐目录找
///    可执行 regular file。
/// 3. `Bundle.main.executableURL` 兜底。
///
/// 返回值统一解析符号链接：brew 的 /opt/homebrew/bin/wxkeep → Cellar 布局
///（config.json staged 在解析后的版本目录）。全部失败时返回 argv[0] 原样
///（与旧行为兼容——调用方按「文件不存在」自然报错）。
enum ExecutablePath {
    static func current() -> String {
        resolve(argv0: CommandLine.arguments.first,
                envPATH: ProcessInfo.processInfo.environment["PATH"],
                kernelPath: kernelExecutablePath())
    }

    /// `_NSGetExecutablePath` 的缓冲探边 + 读取（nil = 读取失败）。
    static func kernelExecutablePath() -> String? {
        var size: UInt32 = 4096
        for _ in 0..<2 {
            var buf = [CChar](repeating: 0, count: Int(size))
            let rc = _NSGetExecutablePath(&buf, &size)
            if rc == 0, let path = String(cString: buf, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
                return path
            }
            // rc != 0 = 缓冲不足，size 已被更新为所需大小；重试一轮。
            if size <= 4096 { break }
        }
        return nil
    }

    /// 纯判定（依赖注入便测；生产入口 `current()` 见上）。`kernelPath`
    /// 传 nil 可跳过内核路径分支，强制演练 argv[0]/PATH 逻辑（测试形态）。
    static func resolve(argv0: String?, envPATH: String?, kernelPath: String?,
                        fileExists: (String) -> Bool = FileManager.default.fileExists(atPath:),
                        executableRegularFile: (String) -> Bool = defaultExecutableCheck) -> String {
        // 1) _NSGetExecutablePath：内核态记录，覆盖一切启动形态。
        if let kernelPath, !kernelPath.isEmpty {
            return resolveSymlinks(absolutize(kernelPath))
        }
        // 2) argv[0]（绝对 / cwd 相对 / 裸名 PATH 查找）。
        if let argv0, !argv0.isEmpty {
            if argv0.hasPrefix("/") { return resolveSymlinks(argv0) }
            if argv0.contains("/") { return resolveSymlinks(absolutize(argv0)) }
            for raw in (envPATH ?? "").split(separator: ":", omittingEmptySubsequences: false) {
                var dir = String(raw)
                if dir.isEmpty { dir = "." }              // 空 PATH 项 = cwd（POSIX）
                if dir == "~" || dir.hasPrefix("~/") { dir = PathUtil.expandTilde(dir) }
                let candidate = dir + "/" + argv0
                if executableRegularFile(candidate) { return resolveSymlinks(candidate) }
            }
        }
        // 3) Bundle.main 兜底（极端启动器形态）。
        if let url = Bundle.main.executableURL, fileExists(url.path) {
            return resolveSymlinks(url.path)
        }
        return argv0 ?? "wxkeep"
    }

    /// PATH 查找项必须是非目录的可执行文件（目录有 x 位也会被判可执行）。
    static func defaultExecutableCheck(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir),
              !isDir.boolValue,
              FileManager.default.isExecutableFile(atPath: path) else { return false }
        return true
    }

    private static func absolutize(_ path: String) -> String {
        path.hasPrefix("/")
            ? path
            : FileManager.default.currentDirectoryPath + "/" + path
    }

    private static func resolveSymlinks(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }
}
