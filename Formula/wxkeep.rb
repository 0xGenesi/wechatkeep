class Wxkeep < Formula
  desc "Dual-architecture anti-revoke toolchain for WeChat 3.x/4.x on macOS"
  homepage "https://github.com/0xGenesi/wechatkeep"
  # v0.2.16 起源码-only（release 资产停发，MAINTAINING「发版策略」）：
  # 从 git tag 源码构建；数据四件套随仓库分发，安装后走
  # `wxkeep update-data` OTA 升级目录（与随包数据的供应链门同构）。
  # 148 轮 brew audit 修：url 先于 version 行（风格序）/ revision 钉
  # tag 指向的完整提交哈希（148 轮 v0.2.20 = 2189ec5）/ SPDX 补 -or-later
  # （裸 AGPL-3.0 是 deprecated 形；LICENSE 为标准 AGPLv3 全文，§14 缺省
  # 语义即 or-later）。version 保留 = 三面版本锁（RuntimeHookTests）钉的
  # 字段，audit 的「与 URL 扫描值冗余」是既定权衡。
  url "https://github.com/0xGenesi/wechatkeep.git",
      tag: "v0.2.20", revision: "2189ec5db688130391f05615ad4d857776d0582f"
  version "0.2.20"
  license "AGPL-3.0-or-later"

  # 与 homebrew-core 纯 SPM 构建惯例对齐（swiftformat 等）：
  # uses_from_macos "swift" 接受 Command Line Tools（CLT 即可构建——与
  # README 一致）；depends_on xcode 会硬性要求完整 Xcode.app，把 CLT-only
  # 用户挡在门外（E2E 实测拒装）。std_swift_args 附带 --disable-sandbox
  # （SPM 沙盒与 brew 构建环境冲突）。
  uses_from_macos "swift" => :build

  def install
    # 不带 --product 过滤：全产品构建才会产出 runtime dylib 与 wxprobe
    # （E2E 实测 --product wxkeep 只建 CLI，lib.install 直接 ENOENT）
    system "swift", "build", *std_swift_args
    bin.install ".build/release/wxkeep"
    # runtime dylib（可选功能）：装到 lib/，`wxkeep runtime install` 会
    # 经符号链接解析 Cellar 布局自动找到它。
    # 架构注（124 轮体检 P3）：brew 在 arm64 Mac 上 CLT 构建产出单架构
    # dylib——以 Rosetta/x64 模式运行的微信（3.x x64-only 构建）注入后无法
    # 加载。x64 微信用户改用 `make release`（xcbuild 双架构产物）安装。
    lib.install ".build/release/libwxkeep_runtime.dylib"
    # 能力探针（`wxkeep runtime probe`/install 前置门）：辅助可执行件按
    # brew 惯例进 libexec（不进 PATH）；CLI 经符号链接解析 Cellar 布局找到
    libexec.install ".build/release/wxprobe"
    # 数据四件套放 bin 旁（CLI 的本地优先搜索从可执行文件目录向上走；
    # manifest 在场 = brew 布局也过供应链硬门）。git-tag 源码构建时工作
    # 目录即仓库检出，四件套直接取自仓库（后续由 update-data OTA 升级）。
    %w[config.json signatures.json manifest.json manifest.sig].each do |f|
      bin.install f
    end
  end

  test do
    system bin/"wxkeep", "--version"
    # 供应链门在 brew 布局同样生效（manifest 与数据同源）
    system bin/"wxkeep", "manifest", "--dir", bin
  end
end
