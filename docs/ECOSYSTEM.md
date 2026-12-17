# 生态与安全态势（2026-11-07 全网调研；2026-12-07 增补）

> 以专家身份对竞品格局、macOS 安全演进、合规风险做的一轮全网核实。所有 GitHub 事实经 API 直接核对；本文取代 [related-tools-analysis.md](related-tools-analysis.md) 的生态快照（该文档保留为 2026-09/10 历史记录）。
>
> **2026-12-07 增补（149 轮全网复调研，全节事实经 API/CDN 当日重核）见文末 §7。**

## 1. 微信 macOS 版本动态

- 官网仍主推 4.2.0；**zsbai/wechat-versions 最新归档 4.2.0.17（2026-11-05）**——腾讯在同名 dmg 上以 **1-3 天频率静默换血**（4.2.0.9 → .12 → .16 → .17）。4.1.15 线终止于 4.1.15.55（2026-10 中旬）。
- 版本↔构建映射推断：4.2.0.17 ≈ 270352（本地 11-04 已派生入目）。
- **启示**：4.2.0 线仍在高频滚动，watcher/auto-derive 管道是生命线；按「每 2-3 天一个新 270xxx」的节奏做 day-0 压力预期。

## 2. 同类项目格局（2026-11-07 核实）

| 项目 | 状态 | 覆盖 | 备注 |
|---|---|---|---|
| **本仓 wechatkeep** | 活跃（135 轮） | **4.2.0 线唯一覆盖**（270340+）+ 3.x 16 构建 | 双架构 |
| sunnyyoung/WeChatTweak | **2026-02 起停更** | 3.4x 时代 | 已放弃 dylib 注入、转字节补丁引擎（config.json 与本仓同构） |
| zengtianli/WeChatTweak | 活跃（11-03 push） | 4.1.15 家族（至 270135） | 字节派最活跃 fork；配 GUI WeChatUnrevoke |
| fzlzjerry/wechat-antirecall | 活跃（10-20 push） | 270135（arm64 only） | 增值面：抢红包提醒/撤回日志/关键词/窗口隐私 |
| X1a0He/X1a0HeWeChatPlugin | 活跃（11-06 push） | 270090（注入派） | 注入路线龙头；macOS 27 实测可用 |
| Verlintas/ExtraWeChat | 新（10-27 建） | 270135（arm64 only） | 「补丁副本 + 免 root + SIP 不动」差异化 |
| vvanglro / 0wnerDied / lerry903 等 | 停更 | — | 已落后 |

- **竞争结论**：4.2.0 线（270340+）截至 2026-11-07 仅本仓覆盖，独占窗口约 1-2 周量级。
- tanranv5 账号下已无微信相关仓库（旧线索失效，README 致谢保留为历史贡献记录）。

## 3. macOS 安全演进（对本项目的影响）

- **Rosetta 2 时间线**：macOS 26.4 起 Intel 应用弹警告；**macOS 27 是最后一个完整支持 Rosetta 2 的版本；macOS 28（2027 秋）终结**（仅留旧游戏豁免）。27.0 升级时移除已装 Rosetta，**27.2 起改为保留**（2026-10-26 Apple 发行说明）。
- **启示**：x64（Rosetta）测试与补丁投入的自然寿命 = 2027 秋；27.x 对安装期字节补丁/重签无新增障碍（本机 27.0/27.0.1 全链在役实证）。
- 27 的管控新面（MDM 启动白名单 / TCC 数据库直读禁止 / `tccutil list`）不影响本工具的代码对象操作面。
- frida 17.26.1（2026-11-06）正常发版含 macOS 资产——注入生态在 27 上未系统性失效。

## 4. 微信 4.x 逆向公开研究

- **UnluckyNinja/wechat-decrypt**（MIT，含 macOS）= PyWxDump 方法论的 4.x 迁移：SQLCipher 4（AES-256-CBC + HMAC-SHA512，PBKDF2-SHA512 256,000 迭代，page 4096 / reserve 80），WCDB 进程内存缓存派生 raw key（形态 `x'<64hex key><32hex salt>'`），macOS 用 Mach VM 扫描器（sudo + ad-hoc 重签前提——恰被本工具补丁流程满足）。**参数与本仓 SQLCipher 密钥战役（断点捕获法）实测完全一致**，交叉验证成立。
- 4.x 撤回流程无新的成体系公开文章；公开知识仍散落在各工具仓库提交记录。

## 5. Windows 侧

- **zetaloop/BetterWX**（1.27k★，Unlicense）：v2.1.1（2026-10-27）支持 Windows 微信 4.2.0.9——追踪节奏一周内；生态有 BetterWX-UI、**JasonJarvan/BetterWX-Auto（微信自更新后自动重生补丁）**——与本仓 watcher/auto-PR 同构，其「release 以微信版本号命名」的发行惯例可借鉴。
- ksust/WeChatWindowsHook 仓库已不可达（2026-11-07 核实；不在 DMCA 名单，删除原因未核实）。

## 6. 合规与供应链风险（最重要的一节）

- **PyWxDump**：2025-10-20 收微信官方律师函后删库（9.6k★）。
- **腾讯 GitHub DMCA 战役**（`github/dmca/2026/01/2026-01-08-tencent.md`，原文已核）：以 **DMCA §1201 反规避** 投诉；Exhibit A 列 **29 个仓库，全部是数据库解密/导出/备份类**（wechat-dump-rs、SharpWxDump、WechatBakTool、wechat-decipher-macos 等）；**防撤回补丁类工具无一在列**；因 fork 网 >100，共 4,195 仓库被处理。执行后果不一：有的 HTTP 451、有的作者自删、nalzok/wechat-decipher-macos 至今在线（被列名 ≠ 必被强删）。
- 2025-04 起微信 App 内对「聊天记录管理工具」有警告与打击（SCMP 报道）。无 2026 年针对 macOS 防撤回用户的大规模封号报道（最后确认 2026-11-07）。
- **本仓对策**（已落地）：防撤回补丁面不在当前打击名单，保持；dbkeys/recover 与被下架工具功能重叠——**保持本机自用定位、不做批量导出 UI**（README 已写明）；仓库保持 git 多 remote 迁移预案（参照 wechat-clean 收通知后 1 个工作日删除的时限）。

## 更新纪律

本文是时点快照，竞品状态随时间必然漂移。下一轮全量刷新建议触发条件：微信 4.3 出现 / 本仓竞品出现 4.2.0 线覆盖 / macOS 28 beta 发布（Rosetta 收尾确认）。

## 7. 2026-12-07 增补（149 轮全网复调研）

### 7.1 版本动态：**更新通道开始绕过 CDN 归档（day-0 管道新威胁面）**

- 官网/zsbai 仍停在 **4.2.1.12/270604**；版本化归档 `…_4.2.1.13_270605.dmg`（11-26）= staging 态，本仓 148 轮已 day-0。当前 tip 即 270605。
- **270627（4.2.1 线新构建）已在野**（2026-12-06）：zengtianli/WeChatTweak [PR #14](https://github.com/zengtianli/WeChatTweak/pull/14)「支持 4.2.1 (270627) Apple Silicon」+ issue #15 用户催更。**官方 CDN 无归档**（前向网格 270602-270645 × 多版本名 × 多 URL 模式全 404；PR 作者亦明示未取得安装包）——更新通道分发、归档窗口已关。
- **270416（4.2.0 线）同为无归档缺口**：zengtianli PR #12（11-23 合并）；fzlzjerry #98 用户提及。本仓 4.2.0 线止于 270390。
- **gen5 配方对 270627 预期成立**：PR #14 config 的守卫 cbz 原始字 `60060034` + store 位 `+0x3D8` 与本仓 gen5 表（derive_build_from_cdn.py:60）完全一致——装机用户可走 `wxkeep locate` auto-locate 兜底（expected 门兜底真实性）。
- **watcher 动作**：270627/270416 置顶观察名单（ROADMAP 149）；CDN 归档出现即 day-0；zengtianli 合并后的 config 可作 AGPL 溯源的第二来源（`source` 字段记社区出处）。PROBE_AHEAD=8 / X_WINDOW=512 对 +22 跳号够用。

### 7.2 竞品格局刷新

| 项目 | 2026-12-07 状态 | 变化 |
|---|---|---|
| zengtianli/WeChatTweak | 最活跃（11-23 push）；已适配 270416/270627（PR #12/#14） | **字节派首次在无归档构建上抢跑 3-4 天** |
| X1a0He/X1a0HeWeChatPlugin | 活跃（12-03 push，2.17.1）；issue #212 确认跑在 4.2.1.13 | 功能重心转向 MCP/红包自动化（高风控面，其仓无封号爆发） |
| sunnyyoung/WeChatTweak-macos | 停更 >10 个月（pushed_at 2026-02-08） | 不变 |
| fzlzjerry/wechat-antirecall | 活跃（11-13）；issue 集中 270350/270390/**270416** 适配请求 | — |
| lich0821/WeChatFerry | **archived（2026-07-10，6.8k★）** | wcferry 系主体死亡 |
| zetaloop/BetterWX (Win) | v2.2.0（12-02）适配 Windows 4.2.1.11（跟进滞后 ~5 天） | RevokeMsgPatcher [#1269](https://github.com/huiyadanli/RevokeMsgPatcher/issues/1269)（12-07）：打补丁后视频无法播放 = **跨平台函数改动回归信号**，对 macOS 线是前瞻指标 |

- 独占窗口结论加强：4.2.0 后段/4.2.1 线仍只有本仓覆盖最全（双架构 132 构建）。

### 7.3 合规面：DMCA 战役第二季（2026-06 至 10）——**全部命中 db 导出类**

- `github/dmca` 2026/06–10 全量扫描：**37 份 notice，目标全为数据库解密/导出/聊天记录类**（chatlog_alpha 反复投诉、wechat_db_tool、WxEcho、wechat_export、wechat-db-decrypt-macos、docker-wxcli 等），明文引用 17 U.S.C. §1201(a)/(b) + "Protected Database Design"。**防撤回补丁类无一在列**。2026-11 起无新 notice。
- **`dbkeys recover`（FTS 导出撤回原文）功能上与被打击的「聊天记录导出」类相邻**——维持既定对策不变：本机自用定位、不做批量导出 UI、多 remote 迁移预案（§6）。
- 微信封号/风控：2026 下半年无 macOS 防撤回用户封号潮的新报道（GitHub issue 全网检索 + X1a0He 仓内无爆发）。

### 7.4 macOS 27 / Homebrew

- **macOS 27**：无新发现。27.2.1 本机全链在役；frida 11-28 至 12-05 连发 6 版（17.28.1→17.31.0，含 macOS 资产）= 注入生态健康。Rosetta 结论不变（28/2027 秋终结）。
- **brew trust**：本机 Homebrew 7.0.16 实证 `brew trust 0xGenesi/tap` 有效且已入官方 Manpage（`trust-options-target-`）；README/MAINTAINING 表述**不改**。风险注记：7.0.x 信任语义每周滚动（7.0.11 收窄 install 面、7.0.17 修 untap 边界）——升级 brew 时复验一次即可。

## 8. 2026-12-14 增补（150 轮全网复调研）

### 8.1 版本动态——4.2.1 线大放量，归档集完整探明

- **CDN 归档集（逐点探测确证）**：270601-605 + **270641-645（4.2.1.49-53）+ 270688/689/690（4.2.1.96/97/98）**，空档 270646-687（42 连探全 404）。**tip = 270690（4.2.1.98）**；zsbai 12-10 已数字锚定 .49-.53/.96/.97，.98 由 CDN X-搜索定位。本仓 150 轮同轮 day-0 八构建全量（23 条×8）。
- **270689 体积异常**：归档 532,309,914 字节 vs 270690 的 523,594,295（**+8.7MB**）——位点/序言/fs 实测仍与 gen5 家族恒等，按实值入表（禁用「邻居同构」捷径的纪律在本件直接兑现）。
- **270627/270416 维持无归档**（dldir1v6/dldir1 双域名实测 404；dldir2 不承载此 bucket）。**270416 新增 MAS 取证航线**：[WeChatUnrevoke #16](https://github.com/zengtianli/WeChatUnrevoke/issues/16)（12-01）证实 Mac App Store 版 CFBundleVersion=270416——MAS 安装体可提 dylib 样本（MAS 签名=Apple 签，非注入人群，仅取证价值）。

### 8.2 竞品格局刷新（12-14）

| 项目 | 2026-12-14 状态 | 变化 |
|---|---|---|
| zengtianli/WeChatTweak | **与 CDN tip 同步（270690 双架构，12-12）**；手法自述「4.2.1 重新编译了 parseRevokeXML，新增一代」= 本仓 gen5 | 270627/270688/270690 三构建守卫 cbz `60060034`/store `+0x3D8`/第三点 `+0x468` 与本仓 gen5 表逐字互证通过（AGPL 第二溯源确立） |
| X1a0He/X1a0HeWeChatPlugin | 2.18.0（12-10）覆盖至 **270689**；**缺 .98/270690**（[#222](https://github.com/X1a0He/X1a0HeWeChatPlugin/issues/222) 12-13） | M1 Max + macOS 27.3 RC 实测注入通过 |
| zetaloop/BetterWX | **v2.2.0 宣布支持 macOS**（Rust 单二进制，12-02） | **首个跨平台直竞品**；macOS 质量粗糙（[#74](https://github.com/zetaloop/BetterWX/issues/74)：270601 打补丁后微信打不开，12-04 仍 open） |
| fzlzjerry/wechat-antirecall | 支持上限 270390，arm-only | 掉队中 |
| sunnyyoung / tanranv5 | sunnyyoung 停更 >10 月；tanranv5 实为其 fork（10-27「适配 270135」） | 上轮「新对手」系漏检 fork，勘误 |

- **keeptip 条件补丁情报**：zengtianli 的「例外清单」（区分本人/他人撤回防双提示）扩至 270416/270627/270688/270690——4.2.0.52+ 清零式 keeptip 存在「本人撤回双提示」，对策=文案分支 code cave。本仓若收到同类反馈可参照（注意 AGPL 溯源标注）。
- **风控温度计**：X1a0He [#220](https://github.com/X1a0He/X1a0HeWeChatPlugin/issues/220)（12-07）：红包自动领取 12-10 起 100% 触发服务端拦截且恢复按钮失效——**服务端风控对自动化行为明确升级**；防撤回面无同类信号。

### 8.3 合规：DMCA 第三季未出现

- `github/dmca` 2026-11 全月 195 份 + 12 月上半 110 份全量扫描：**零 WeChat 相关 notice**（第二季 06-10 后连续两月无；防撤回类自始零命中）。db 导出类新克隆仍在再生长（episodic 执法非清场）。本仓对策不变。

### 8.4 macOS 27.3

- 27.3 RC 26C60（12-07）→ 正式版预计 12 月中下旬；release notes **无 SIP/AMFI/W^X/签名变化**（Rosetta 相关仅音频插件/打印驱动两类新通知）。27.2.1 本机在役全链健康。27.3 落地后例行冒烟即可。

## 9. 2026-12-16 增补（151 轮全网复调研）

### 9.1 版本动态——tip 切 270691，本仓与 X1a0He 同轮抢平

- **CDN tip 于 12-15 切到 270691（4.2.1.99，52,3648,339B @13:56 GMT；tip 软链同尺寸 14:21 GMT）**。本仓 151 轮同轮 day-0 全量 23 条（引擎级 verify 6 组 PASS + verify_derivations 5/5）。**适配窗口事实：day-0 当日仅 X1a0He 2.19.0（12-16）与本品两家用 gen5 配方覆盖 .99**——zengtianli（tip=270690，12-12 后无 commit）与 WCRefine（tip=270690）均落后一个构建。
- **270627 已被 zengtianli 收录**（12-10 PR #14，arm64-only）——观察名单中该构建的社区补丁点已有第二来源；**官方命名归档仍 404**（4 种命名模式探测，归档绕行状态不变）。

### 9.2 竞品格局刷新（12-16）

| 项目 | 2026-12-16 状态 | 变化 |
|---|---|---|
| **plumblossom26/WCRefine-For-Mac** | **头号新对手**：10-31 建仓 6 周 201★，ObjC++，**复制一份微信注入本地 dylib、原版不动**（安装形态差异）；v1.0.9（12-15）完善 270690 | 发版节奏快（12-12 两天两版）；功能面=防撤回全功能+撤回类型摘要；未支持 .99 |
| X1a0He/X1a0HeWeChatPlugin | 2.19.0（12-16）追平 **270691**；新增「屏蔽自动化采集」（键鼠/设备环境/RPA 限制单独开关+拦截记录） | **证实微信客户端存在自动化/RPA 行为采集**（[#227](https://github.com/X1a0He/X1a0HeWeChatPlugin/issues/227)：codex 自动化操作微信直接退出） |
| zengtianli/WeChatTweak | tip=270690（12-12），**落后官方 CDN 一个构建** | WeChatUnrevoke 仍 v1.0.18（11-23） |
| zetaloop/BetterWX | **无更新**（仍 v2.2.0 12-02） | macOS 负面证据固化：[#74](https://github.com/zetaloop/BetterWX/issues/74) 12-04 作者承认「mac 支持刚做完可能没考虑周到」后**无修复 commit/无新 release**——Rust 扫描式补丁在 macOS 未经验证充分，与本品「行为验证+逐字节还原」差距在扩大 |

- **风控温度计（12-16 判读）**：红包自动领取维持「服务端频率风控」判读（[#220](https://github.com/X1a0He/X1a0HeWeChatPlugin/issues/220) 12-10 关闭后无新案例）；**风控集中面=自动化/RPA/多开**，防撤回面连续三月零服务端信号。[#229](https://github.com/X1a0He/X1a0HeWeChatPlugin/issues/229)（12-16）：防撤回本体在 4.2.1 上运行正常（转发子功能失效）——跨工具互证 gen5 线稳定。

### 9.3 合规：DMCA 第四季未出现

- `github/dmca` 12-14 后 30 份新 notice、12 月全月 302 份全量：**零 WeChat/Tencent 命中**（连续三月 + 防撤回类自始零）。

### 9.4 macOS 27.3 正式版（26C62，12-14 发布）

- RC 26C60 → 正式 26C62（+2）；**SIP/AMFI/安全启动无已知变化**（Mr. Macintosh / eclecticlight 双源）。268 CVE（单点版本纪录）无 in-the-wild 利用。
- **隐私设置大改**（12-16 eclecticlight 专文）：新全局权限「System & App Protection Override」、Full Disk Access 三重确认+红色徽标摩擦——**未触及 App Management/TCC 内部**，对本品写入+重签链路暂无直接威胁；FDA 摩擦值得后续观察。本机 27.2 在役；27.3 实机例行冒烟归入下次用户窗口。
- Windows 线参照：4.2.1.53（12-14，cscnk52 镜像）——11-24 才发布的 Windows 4.2.1 线 20 天追到 .53，无 4.2.2/5.x 跳跃信号；移动线 8.0.81 无关联信号。

## 10. 2026-12-17 增补（152 轮全网复调研）

### 10.1 版本动态——无新构建；竞品版图再刷

- **CDN tip 维持 270691**（官方归档 + zsbai 已于 12-16 02:47Z 收录 4.2.1.99；前向 270692+ 全 404）；观察名单 **270627/270416 官方归档仍 404**（range 探测复验）。Windows 归档（zsbai v-前缀 tag）停在 4.1.7（2026-01-31）；官网 pc.weixin.qq.com 当前 4.2.1，无 4.2.2。
- **zengtianli tip=270690**（12-12 commit；PR #14 已合并 12-10）——落后官方 CDN 两个 day；WCRefine 代码内 270691 零命中（tip=270690，v1.0.7-1.0.9 三连发 12-12~12-15：表情保存/消息解密/wxid 搜索/防撤回提示增强 + 企业微信 chatroom 兼容 + 缓存 1024→8192；六周 201→218★）。**gen5 线的开源侧真空仍在**（day-0 当日仅 X1a0He 2.19.0 与本品覆盖 .99，12-17 复验未变）。
- **X1a0He 2.19.0（12-16）追平 270691**；#227（codex RPA 被检测退出）闭环（12-15 预告→12-16 「已处理」=「屏蔽自动化采集」上线）；#229（12-16）防撤回在 4.2.1.97 正常（转发子功能失效）——跨工具第三点互证 gen5 线稳定。
- **上游 sunnyyoung/WeChatTweak-macos 停更但未死透**：12-11 出现未合并 PR #1045（4.2.1/270627 防撤回+多开）与 #1047（MAS 270416 arm64）——270416 的 MAS 取证航线 + 270627 补丁点两处社区参考（观察名单入库时直接可对照）。

### 10.2 可借鉴实践（证据在手，择机落地/已登记）

- **WCRefine 的 per-build 补丁剖面表**（`Sources/WCRPatchProfiles.h`）：每构建 shortVersion+buildVersion+**wechat.dylib 全文件 SHA-256**+patchAddress+expectedBytes+消息结构偏移表（revoketime +0x288、灰字双写 0x4d20524/0x4d20530 等）。与本品的 UUID 门+expected 门+hooks 行同构但无函数级身份门（func_size/anchor）——**本品严格超集**，无行动项；其「跳过 270627」佐证该构建的 arm64 位点仅 zengtianli PR#14 一家公开。
- **上游 PR #1045 的重签发现（登记，不跟改）**：ad-hoc 重签时保留腾讯 `com.apple.application-identifier` / `com.apple.developer.team-identifier` 会触发 **Taskgated Invalid Signature**（需剥除后重签）。**本品实证相悖**：v1 补丁+全量 entitlement 保留的重签在役数月（含 macOS 27.2 实机、clone 链 `--preserve-metadata=entitlements`）从未见 Taskgated 态——按证据驱动纪律不改 Resigner 行为；落点=若未来真机出现 `Namespace CODESIGNING`/Taskgated 崩溃报告，这两个 entitlement 是第一嫌疑（doctor AMFI verdict 的既有处方可直接扩展）。
- **PR #1047 写入纪律**：写入前校验原始指令字节 + 重签后 `codesign --verify --deep --strict` 严格校验——**本品既有流程已严格超集**（expected 门 + Resigner step 4 同款校验），无行动项。

### 10.3 风控温度计（12-17 判读）

- **防撤回面连续三月+零服务端信号**（X1a0He issue 区风控关键词全量检索无新案例）。
- **新变量**：「屏蔽自动化采集」12-16 上线后 1-2 周是关键观察窗——客户端对抗公开化后是否引发服务端侧新信号；wxkeep 不做自动化功能，但该检测面演化影响整体风控温度判断。
- DMCA 第四季确认未现：12 月上半月 125 份**零 WeChat/Tencent 命中**（11 月 195 份同样零）；**一处旧口径修正**——10-13 存在 1 份腾讯 §1201 notice（`sunhanaix/pc_wechat_exp` 密钥提取类，全网 222 仓连坐下架），属第二季 db 导出类的延迟条目、非防撤回；2026 全年 WeChat 相关 notice 全部落在 db 导出类，防撤回自始零。12 月新仓库监测：仅 Alllynnn/wechat-kit（db 导出类，0★）——监管火力画像不变。

### 10.4 系统面

- **macOS 27.3 正式版（26C62，12-14）安全内容复核**：131 组件条目无 SIP/W^X 变化；AMFI 仅 1 项提权逻辑修复（CVE-2026-132369）；两处 Gatekeeper 绕过修复（CVE-2026-132289 ZIP quarantine / CVE-2026-132298）——对本品注入+重签链路**无结构性影响**；27.3 实机例行冒烟维持「用户窗口」。
- **27.4 beta 未出**（预计 2027-01 中旬）；Xcode 27.3 RC 27C47 在役（正式版未发），无 Swift Testing/工具链 break 报告。

## 11. 2026-12-17 晚增补（153 轮全网复调研）

### 11.1 版本动态——**4.2.2 新营销线 CDN 预埋**，本仓 day-0 全网首覆盖

- **官方归档 12-17 晚间现三新构建**（152 轮同日早些时候前向网格仍全 404）：**270692 = 4.2.1.100**（4.2.1 线第 100 个点分构建，523,649,023B）+ **新营销线 4.2.2 预埋：270851 = 4.2.2.3（538,355,611B）、270852 = 4.2.2.4（538,357,071B）**。线 base=270848（.0-.2 无归档），公开段 .3 起步（4.1.15 起点 .4 / 4.1.13 起点 .5 同款「低 N 起步」谱系第三例）。**公告未发的预埋态**：官网 mac.weixin.qq.com 仍 4.2.1、tip 软链仍 523,648,339B（=270691）、`WeChatMac_4.2.2.dmg` 无版本化直链 404——发布前瞻窗口，本仓同轮 day-0 三构建全量（**4.2.2 线全网首个覆盖**）。观察名单 270627/270416 官方归档仍 404（range 复测）。
- **4.2.2 二进制 +15MB（538 vs 523MB）= 真实功能增长，但防撤回三面字节级恒等**：revoke/keeptip/update 全 23 条 asm 多重集指纹与 4.2.1 线逐字同代（L18 指纹计数 12→15 同键）；hooks 双架构几何恒等（arm64 −0x1B8/fs2608、x64 guard→parse/fs3472、序言家族门全过）。gen5 配方跨营销线存活 = 「新线≠新代」首个实证样本（此前 gen 分代只随 4.1→4.2 营销线切换过）。
- 本轮 day-0 全链：三构建 verify_staging 引擎往返 6 组 ×3 全 PASS、hooks 行 ×6 入表（表 106→110 行/53→55 构建）、270692 合并后复跑真幂等（152 假红修复后第二次实证）。

### 11.2 竞品格局刷新（12-17 晚）

| 玩家 | 现状 | 备注 |
|---|---|---|
| zengtianli/WeChatTweak | tip=270690（12-12 后无 commit） | **落后官方 CDN 三个构建**（270691/692/4.2.2 线）；4.2.2 线零信号 |
| X1a0He/X1a0HeWeChatPlugin | 2.19.0（12-16）tip=270691 | issue 区无 4.2.2/4.2.1.100 提及（gh search 复核）；12-16「屏蔽自动化采集」后暂无新风控反馈案例 |
| plumblossom26/WCRefine-For-Mac | v1.0.9（12-15）tip=270690 | 头号对手同样缺席预埋窗——**预埋窗口的 day-0 是当前开源侧无人竞争的差异化时段** |
| zetaloop/BetterWX | 无更新（仍 v2.2.0 12-02） | macOS 负面证据固化（#74 无修复进展） |

- **gen5 线开源侧真空维持并扩大**：12-17 时点仅本仓覆盖 270691/.692/4.2.2 线全部 tip 构建；X1a0He 次之（270691）。

### 11.3 合规与风控

- DMCA 第四季未现（152 轮 12-17 复核在案，本轮无新 notice）；风控温度计维持「自动化/RPA 集中、防撤回面零服务端信号」判读，12-16「屏蔽自动化采集」上线后的 1-2 周观察窗继续（X1a0He issue 区暂无新对抗案例）。

### 11.4 系统面

- macOS 27.3（26C62）已复核（§10.4，无结构性变化）；27.4 beta 未出（预期 2027-01 中旬）。4.2.2 预埋 observed 于 27.2 实机 CDN 直链——版本发布节奏观察点：**预埋→公告的历史间隔**（4.2.1 线 270601 预埋 10-27、官网切换 10-28，约 1 天）提示 4.2.2 公告或在 1-2 日内，届时官网/软链切换应与 §11.1 预埋记录互证。
