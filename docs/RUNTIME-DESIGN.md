# 运行时组件设计（可选功能，M-R 系列）

用户决策（2026-09-17）：把注入作为**额外可选功能**加入——突破纯静态补丁的能力
边界（自定义提示、消息标记等运行时才可能的能力）。与字节补丁完全独立、可随时
移除、默认不装。

## 总体架构

```
主程序(Contents/MacOS/WeChat)
  └─ LC_LOAD_DYLIB "@executable_path/../Frameworks/wxkeep_runtime.dylib"   ← 注入
Contents/Frameworks/wxkeep_runtime.dylib                                    ← 运行时组件
  └─ 构造器(启动时) → 读配置 → 按 270099 地址表 hook 目标函数
配置: runtime.json（App Group 容器 → 微信沙盒容器 → home 的候选序，
dylib 按首个可读文件取值——72·L3④ 节）
```

- 注入机制：MachOInjector 在主程序 Mach-O 头部追加 LC_LOAD_DYLIB
  （头空间预检，空间不足拒绝；insert/remove 严格互逆，字节级往返测试覆盖）
- 卸载：removeLoadDylib + 删 dylib + 重签；主程序头部尾零补齐
- 微信小版本更新：注入随二进制替换消失 → `runtime install` 重装即可
  （字节补丁需要 locate 重定位，runtime 只需确认地址表——韧性更好）

## 里程碑

- **M-R1 ✅（已交付）**：注入机制 + 最小 dylib（marker 构造器）+
  `wxkeep runtime status/install/remove`
- **M-R2 ✅（工程已落地，待实弹验收）**：提示文本替换。hook 点 =
  **parse 入口直挂**（270099 = 0x537db40，drive25 地面真值：parse(rdi,
  rsi=XML 裸 SSO)，0.2.0 实机真实撤回 fires=0 证伪 wrapper+0x130 静态
  推定后全家族切换，ROADMAP ㉑/㉒；早期「撤回解析汇点 wrapper
  0x537d910」三路径汇点分析与 isRevokemsg 类型串证伪、排水函数 0x538d700
  候选均为研究中间态，已被取代）。hook 入口处把 `<content>`（线上实测
  承载元素）内文**等长改写**为 runtime.json 文案（含「撤回」needle 门、
  超长放弃、差额空格填充、`<>&` 配置期剥除），SSO 结构与分配器零接触；
  下游解析/入库/会话预览/渲染/历史重扫全链一致（连 DB 持久化都是自定义
  文本）。引擎：UUID 门 + 序言门（x64 12B 纯栈 / arm64 16B + 可换址性
  编码防线）+ RWX 蹦床 + `_dyld_register_func_for_add_image` 同步回调
  与既有镜像扫描双保险。
  **实弹定案补遗（2026-09-18 drive25）**：调试器同语义改写已肉眼验收 ✅
  ——线上撤回 XML 的提示文本承载元素实测为 **<content>**（非
  <replacemsg>，后者为 parse 内另一分支形态），改写已补充双标签 +
  CDATA `]]>` 闭合保护；且 sysmsg 会被多轮重解析，**已入库
  的旧提示亦可追溯换文案**。
  **2026-09-18 午后增补**：
  - **{from} 占位符（M-R3-lite）**：tip_text 里的 `{from}` 展开为原内文
    首对引号内的撤回者昵称；昵称 >64B 或展开超缓冲 → 放弃改写保原文
    （截断会切碎 UTF-8）；无引号形态展开为空
  - **自发撤回门 rewrite_self（默认 false）**：「你撤回了一条消息」
    内文默认不改写——自己的撤回保持诚实反馈（RecallKeeper 同款语义）
  - **地址表外置**：runtime.json `hooks` 数组 = day-0 数据通道（行 schema
    见 runtime.m hook_row_parse；UUID 形制/hex/长度/arm64 序言编码全过门，
    坏行整行丢弃）。`runtime install` 按 uuid 合并写入已知行；外部表在场
    则 dylib 只用外部表，否则回落内置表。新构建 = 数据一行，无需重编
  - **arm64 hook 机器**：16B `ldr x17,#8; br x17; .quad` 入口桩 + 蹦床 +
    `sys_icache_invalidate`（wechat.dylib arm64 切片实测无 PAC/BTI）；
    序言可换址性有编码级防线（ADRP/ADR/B/BL/CBZ/TBZ/LDR-literal 拒绝）。
    待 RE 产出 arm64 wrapper 地址行即可启用
- **通用 keeptip（0.2.x，✅ 实机验证）**：parse 直挂 hook 的降维实现——
  不改任何指令，把 XML 里 <newmsgid> 数字等长清零（'1'-'9'→'0'），parse
  读到 0 → 撤回删除按目标查不到 → 消息保留（v1 语义），提示文本不受影响。
  跨构建通用：不依赖指令地址，hook 能武装即工作。配置键 keep_message
  （默认开）。实机对照实验（270100，Jennifer 撤回"1"/"2"）：字节补丁全撤
  （revoke/keeptip pristine，仅 update 在位）→ 消息保留 ✓ + 灰条正常渲染
  ✓ + zero=1/fires=25 计数器证据 ✓。**附带收益**：isRevokemsg 恢复原状后
  提示正常渲染（silent 变体的 "Unsupported message" 占位消失）。
- **M-R3 余项**：{content} 占位符（消息缓存，按 serverId 终结器缓存——
  fzlzjerry 同款思路，其 {from}/{time} 已由本轮 {from} + 服务端时间戳
  文案部分覆盖）+ 群聊适配实弹验证
- **M-R4 ⛔（阻塞：活体数据缺）**：消息"已撤回"标记。
  **状态机修正（2026-09-19 ㉘ 实弹推翻 drive22/26 旧判）**：
  `mov [rdx+0x118],9` @0x355ab00@270099 实为 UpdateCancelUploadMessageStatus
  （上传取消状态机），与撤回**无关**——「keeptip 置零 newmsgid 导致零命中」
  的旧解释不成立，该函数从来不在撤回路径上。撤回状态机真宿主 =
  share_card_message_handler 0x3444b40@270100：`cmp [msg+0x118],2`
  @0x3445e20 → ==2 走 3421bb0(…,1,1) 完成回调 / ≠2 写 `[msg+0x118]=5`；
  唯一写 2 点 0x33b1407（emoticon handler 族内，vtable 派发）。消息
  +0x118 枚举修正：0x3=常态、2=撤回已收到、5=待撤回（9=上传取消）。
  文本消息推测走同构 text_message_handler（0x3453860+），待实弹。
  **drive26 布局补遗（仍有效）**：Message 向量（async-body rsi，步长
  0x278）活体实证 +0xC=type(1文/3图/49表情)、+0x18=talker、+0x30=self、
  +0x48=sender；async-body 为通用批处理器。
  三方案判定（ROADMAP ⑧）：A 状态位注入（写 2/5 语义已实证，恐触发
  UI 隐藏）/ B 存储层内容前缀打标（XML 含 <session>/<msgid> 可定位，
  可行性中）/ C UI 遮罩（工程量大）。近期实用替代：M-R2 文案即标记。

## 信任与安全

- runtime dylib 由本项目构建、随 bundle 重签（ad-hoc）；无网络行为
- 配置只读本地 runtime.json；不上传任何内容
- `runtime remove` 完整还原；安装前自动备份主程序
- **宿主门（2026-09-18 复审加入）**：构造器先验证主程序 basename ==
  "WeChat" 才启用全部机制——dylib 被其他进程链接（单测 runner 为活例）
  时零副作用（不扫描、不定时器、不写 marker，避免污染 `runtime status`
  的「已加载」判定）；区域扫描只解引用**当前** protection 可读的区域
  （PROT_NONE 保留区实测会让进程 SIGSEGV）
- **安装/移除原子性（2026-09-18 复审加入）**：install 在 LC 注入后的
  dylib 拷贝/重签失败会回滚主程序并清理 dylib（不留「LC 在场但库缺失」
  的启动必崩态）；remove 对「LC 缺失 + 孤儿 dylib」做安全清理而非报错
  （LC 已实证缺失时删除 dylib 无启动风险）
- **外部 hooks 表的信任边界（2026-09-18 增补；2026-10-20 72·L3④ 重审
  扩写）**：runtime.json 属用户本地信任域（与 tip_text 同域）。hooks 行被
  全部结构性门约束：UUID 必须形制合法且与在载镜像 LC_UUID 全等（错构建
  零作用）、expected 必须与目标入口原像逐字节相等（错位点零作用）、arm64
  序言过 PC 相对编码过滤、偏移/参数有界——恶意/误配行最坏结果是「hook
  不装」或「在指定构建上对指定入口改写撤回文案」，无法注入任意执行语义。
  数据权威源仍是经 Ed25519 清单签名的工具侧（RuntimeConfig.knownHooks /
  未来的 signatures.json 分发），runtime.json 只是投放通道
- **runtime.json 物理位置的真实威胁面（72·L3④）**：文件在微信自己的
  App Group 容器（`~/Library/Group Containers/5A4RE8SF68.com.tencent.xinWeChat/
  wxkeep/runtime.json`）——**腾讯代码对该目录可写**（沙盒同组）。旧表述
  「用户本地信任域」低估了这个面。威胁模型与残余风险：
  1. 腾讯代码可**删除/损坏**该文件 → dylib 回落内置表（270099 x64 兜底）
     或 hook 不武装——可用性影响，无完整性影响。
  2. 腾讯代码可**改写行内容**：UUID 门把行锁死到真实在载的 wechat.dylib
     构建，但 `hook_off`/`expected` 是行作者自选的——他可以指向同构建内
     **任意函数**（expected 照抄真实字节即过门），把改写逻辑挂到非预期
     入口。hook 体本身无任意执行语义（只做 needle 门控的等长改写/清零），
     但蹦床会**换址重放入口 12/16B**：arm64 侧有编码级过滤（ADRP/B/BL/
     CBZ/TBZ/LDR-literal 全拒绝），x64 侧纯字节门挡不住含 PC 相对编码的
     序言（E8/E9/EB/0F8x 家族被换址后跳向错误目标）——72·L3④ 起对含
     转移编码字节的 x64 expected 整行拒绝（启发式字节扫描，非完整反汇编：
     零散 E8/E9/EB 字节会误拒——家族序言 554889E54157… 实测全过，误拒
     的可见后果是 hook 不武装，与「宁可不挂也不挂错」同一哲学）。
  3. **残余风险（接受与否的依据）**：完整利用要求腾讯在自家 App Group
     容器里定向对抗 wxkeep 用户（写恶意行 + 等微信重启）。收益是让该用户
     的微信崩溃或行为异常（可归咎于「装了补丁工具」）；对腾讯是可否认的
     反制手段，对用户是稳定性损失，**不是**任意代码执行（hook 体语义有
     限且 newmsgid/文案改写全在门控内）。
  4. **加签评估（评估结论：暂缓，条件触发再上）**：给 hooks 行附 Ed25519
     签名（dylib 内嵌 release.pub、CLI 侧 mergeKnownHooks/update-data 落
     签）可根治 2——密钥/签名基础设施本项目已齐（manifest 通道同款），
     工程量集中在 dylib 侧验签代码与老格式兼容（未签行=回落内置表）。
     暂缓理由：利用前提是腾讯主动定向对抗（前述 3 的收益结构弱），而
     x64 转移编码门已把「换址破坏控制流」的随意性压到需要精心构造且
     绕过字节扫描；一旦出现腾讯实际对抗的实证（marker/status 显示行
     被改），加签升级为 P0 立即实施。

## macOS 27 安装链修复（2026-10-26，77 轮）

**硬化的表现**：微信进程（entitlements 全注入）内 `mmap RWX` 与
`mprotect(已签名页, +W)` 全部 EACCES——runtime hook 自用户升级 macOS 27
起就装不上（此前症状被 status=11 位形误读掩盖：kStInstallFail=3 与
uuid-mismatch(1)+prologue(2) 位形重叠）。与 Verifier 的 MAP_JIT 硬化
（65 轮）同期同源。

**修复**（install_hook 两处，实证 installed=1）：
1. trampoline 页（arm64）：`MAP_JIT` + `pthread_jit_write_protect_np(0/1)`
   写开关 + icache 失效——Verifier 同款语义；页装成后只执行不再写。
2. 目标镜像页：直接 mprotect RWX 失败时走 **vm_remap COW**
   （`VM_FLAGS_OVERWRITE|VM_FLAGS_RETURN_DATA_ADDR` + `VM_INHERIT_COPY`
   自映射）——私有副本脱离 cs 只读强制，mprotect RW 可写；写 stub 后
   恢复 R|X。

**残余（77 续收口两项，2026-10-26）**：①新壳（10-03 自更新起的 libwxld
世代）吞 stub 疑云已由 stub 存活性读回证伪（alive=1 全程稳定，77 轮的
「calls 22→0」是诊断代码自身采样缺陷）；真残余 = hook 点参数语义需对
10-03 dylib 重验（x1 取证通道已备，re-derive 见 ROADMAP 顶部队列）。
②沙盒微信 App Group 写被拒（ad-hoc 签名无 team）的 marker 盲区已修：
`write_marker_ex` 改为「候选目录按序尝试，首个建目录+写成功者胜」——
Group 拒写时回落 legacy（沙盒内展开 = 容器 Application Support，boot log
同位面可达），不再只认 Group；**读/清侧对偶同步修复**（CLI 侧
`RuntimeConfig.markerURLs` 共享同一候选序：Group → 微信沙盒容器 legacy →
真实 home legacy，`runtime status`/doctor 按序探查、install/remove 全位
清理——只修写侧会让回落 marker 对 CLI 依旧「无记录」）。③status 诊断位改为独立 bit
（1/2/4/8/16/32/64，见 runtime.m g_hook_status 注释）——旧编码
kStInstallFail=3 与 uuid(1)+prologue(2) 位形同形是 77 轮误判排障方向的
根因；marker 新增 `enc=2` 编码标记 + `istep/ierr`（安装失败步骤与
errno，macOS 27 W^X 排障钥匙），CLI 判读只对 enc=2 marker 解位
（runtimeStatusFlags/markerStatusDecode），旧编码 marker 展示原值不误读；
武装态权威表达仍是 `mr2=` 字段，不受位形重编码影响。

## hook 链全参透传（77 续⑨，2026-10-27；⑩ 静态裁决修正同日）

**问题（反汇编实锤 → ⑩ 静态裁决否决其为 T4 机制）**：hook 函数原为
6 参 C 形态（`revoke_wrapper_hook(a0..a5)`）。对 T4 当时装机的 Release
dylib 反汇编：尾跳序列 `ldr x6,…; br x6` 把 **x6 当草稿寄存器清掉**，
且 hook 体调用 memcpy（诊断快照）会清 **v0-v7（FP 参）**。⑨曾将此列为
T4「hook 体纯 no-op 仍渲染全占位」的机制级头号候选；**⑩对参考切片
0x4bc4d34 函数（4380B 全量）做首触数据流扫描后否决**：目标函数只消费
x0/x1/x2（与 x64 孪生 parse(rdi,rsi,&ok) 三参同构），x3-x8 首次触碰全是
函数自身的写（x8 第一处 = `adrp x8` 目的，非 sret 消费；x6/x7 深处
`mov` 初始化），v0 由 `movi v0.16b,#0xaa` 先写后读（栈填充模式，非入参）。
caller-saved 清坏对不消费它们的函数是 ABI 合法行为——**寄存器清坏不是
T4 渲染破坏的机制**。naked thunk 的价值改判为：对未来行（签名未知）的
结构前提 + 透传契约测试抓出过手写帧三类槽重叠真 bug（见下）。社区同类
实证仍有效：Dobby #190（x8/sret 被清崩）、frida-gum 历史修复「Fix access
to arguments 4 through 7 on arm64」——该 bug 类真实存在，只是不落在
本例目标上。

**修复（arm64 naked thunk，结构保证而非代码生成运气）**：
`revoke_wrapper_hook` 改 `__attribute__((naked))` 纯 asm 蹦床——
`x0-x8`（8 整型参 + sret 隐参）与 `q0-q7`（FP/SIMD 参）全量保存/恢复，
尾跳 `g_real_wrapper` 前 sp 已复原（第 9+ 参的栈参原位可读）；x16/x17
（IP 草稿，非参数位）承担转移。主体逻辑抽出 `revoke_hook_body(void
*const *args)`（`__attribute__((used))`——静态函数只被内联 asm 引用，
无标注会被当 dead code 删除，链接期 undefined symbol 实测）。**x64 保持
C 形态**：整型参寄存器全集（rdi..r9）恰好 6 个，C 形态即完整；hook 行
契约 = 目标函数无 FP 参（x64 行实弹多年，parse(rdi,rsi,&ok) 无 FP/栈参）。

**帧布局（0xE0）**：[0x00]=x29/x30；[0x10..0x3F]=x0..x5（8B 槽，
body 的 msg_arg 索引面）；[0x50]=x8；[0x60..0xCF]=q0..q7（**16B 槽**）。
三类槽间距踩坑全部被透传测试当场抓出（见下），其中最危险的是 Q 槽按
8B 排布时 `stp q6,q7,[sp,#0x90]` 的 q7 半段**溢出帧边界砸调用方栈参**
——若无该测试，这是一个「只在特定 SIMD 残留值下偶发」的生产级栈腐败。

**透传契约测试（`wxkeep_runtime_test_hook_transparency`，arm64 宿主）**：
MAP_JIT 页内手工构造转储哨兵（入口 16B=4×NOP 可换址重放段；续段把
x0-x7/[sp]/v0/v1/x30/sp 逐槽转储到独立 RW 页后 EOR 折叠返回），经生产
同一蹦床/stub 公共路径（`prepare_trampoline`+`write_entry_stub`，77 续⑨
从 install_hook 提出——测试驱动的是生产代码不是副本）挂钩后调用，
全部参数逐位穿透返回 1。对修复前代码红（Debug 即红：memcpy 清 v0/v1）、
修复后 Debug/Release 双绿。排障出口（diff 指纹/逐槽快照）留在测试缝，
未来任何透传回归可逐槽指认。测试走 MAP_JIT 页的原因：本机（macOS 27）
实测**无 entitlement 的进程连 vm_remap COW 后的 mprotect RW 也被拒**
（vm_remap 本身 KERN_SUCCESS 但别名仍受 cs 只读强制）——文件页 W^X
舞步只在带 allow-unsigned-executable-memory 的宿主（微信）内成立，
测试只能在 MAP_JIT 页内驱动。

**社区方案对照（2026-10-27 全网检索，frida-gum/substitute/ElleKit/
Dobby 源码级）**：naked/asm thunk 全量保存是主流做法（frida 保
q0-q31+x0-x28+NZCV 调试器级全量；Dobby instrument 桥 = q0-q7+x0-x30，
与我们同级的「最小正确集」；我们多保 x8/sret 是 Dobby #190 的翻车点）。
另两条未来可用增量：①入口 16B patch 的 scratch 寄存器（x17）对标准
C/C++ ABI 安全，但 frida 2026-09 `9573d3ef` 证明 iOS 27 起系统库序言
双用 x16/x17——若未来 hook 目标含手写 stub/非标准进入函数，需像
ElleKit `findSafeRegister`/substitute `arm64_get_unwritten_temp_reg`
那样按目标序言 liveness 选寄存器；②写页原语的社区最优解是
substitute/frida 的「匿名补丁页 + `mach_vm_remap(VM_FLAGS_OVERWRITE)`
整页盖回」——从不请求签名页可写，无 entitlement 进程也可行，作为
vm_remap COW 舞步的备选记录在案（现路径在微信进程内实证可用，不换）。

## T4 渲染破坏·候选收敛与线程静默写窗（77 续⑩，2026-10-27）

**静态裁决（纯 capstone，参考切片 var/ab/270100_arm64.dylib）**：对
0x4bc4d34 函数（func_size=4380，1095 条指令）做线性首触数据流扫描——
每个寄存器的第一次出现是读（= 消费入口值）还是写（= 函数自初始化）：

| 寄存器 | 首触 | 证据 |
|---|---|---|
| x0/x1/x2 | READ @+0x18..0x20 | `mov x19/x21/x20, x0/x1/x2` —— 仅有的三个整型入参 |
| x3/x4/x5 | WRITE @深处 | `adrp x3/x4`、`mov w5,#0x5e` —— 非入参 |
| x6/x7 | WRITE @+0x3bc/0x3c0 | `mov w6,#0; mov x7,#0` —— 非入参 |
| x8 | WRITE @+0x24 | `adrp x8,#0x998a000` —— 非 sret（首用作 scratch） |
| v0 | WRITE @+0x38 | `movi v0.16b,#0xaa`（栈填充）后 `stp q0,q0` 读的是自值 |
| v1-v7 | WRITE/NEVER | 非入参 |

**裁决**：①⑨的「x6 被清 = T4 机制候选」**否决**（撤销）；x8-sret 候选
同时否决（x8 首用作 scratch 非 sret 消费）。旧 6 参 C hook 清
caller-saved 寄存器对本目标完全 ABI 合法，**寄存器清坏不可能是 T4 渲染
破坏的机制**。②hook 体 no-op 判定再加一层独立复核：x64 模型门在 arm64
对象上——长串 byte0（data 指针低字节，16B 对齐堆指针恒偶）门关、短串
byte0（首字符）偶字符（'<'=0x3C、CJK 引导字节 0xE0-0xEF 全偶）门关、
奇字符短串被 size@[8]（内联字符的 LE 整数，>1MB 或 0）界拒——**全形态
no-op 稳固**。③**T4 存活候选收敛到安装/执行环境两侧**：

- **候选①安装撕裂窗（⑩已工程消除）**：入口 stub 16B memcpy 非原子，
  与并发执行流存在撕裂取指窗——半截序言 + stub 混合执行 → hook 带坏
  sp 进场 → 蹦床重放完整序言 = 双重 prologue → 帧腐坏静默传播为解析
  结果损坏（可不崩，与「渲染全占位」相容）。T4 期间登录历史批扫对本
  parse 族有海量并发流量，窗口虽微秒级但样本量巨大。**⑩修复 =
  arm64 线程静默写窗**（`quiesce_begin/end`：task_threads 枚举 →
  除自身全 suspend → store → icache 失效广播 → resume；ElleKit
  stopAllThreads 同款），生产 stub 写与透传测试缝同路。liveness 回归
  （`quiescedInstallResumesAllThreads`）证明静默窗后并发线程仍在推进；
  boot log tick 新增 `qz=`（静默线程数，-1=枚举失败退化直写）。已知
  残余风险记录不修：枚举后新建线程不在静默集（窗微秒级）；被挂起线程
  恰持 vm 锁时 icache 系统调用可能等锁（业界同款接受）。x64 维持直写。
- **候选②壳重写器交互（⑪取证降级：无正面证据）**：「壳改写 parse 入口
  运行时字节」叙事的唯一支撑 = 77 轮 status=11 位形——⑪已在 T4 时代
  boot log（沙盒容器 tmp，本机在案）中拿到直接反证：**安装时运行时序言
  == expected 逐字节同**（`prologue=f85fbca9f65701a9f44f02a9fd7b03a9`），
  且全会话 `alive=1`（stub 未被吞，calls 24→45 停滞 = sysmsg 流量安静，
  77 续采样缺陷结论的再确认）；「壳改写」叙事自此与 status=11 位形误读
  一起归档为误判链。allow_runtime_prologue 开关保留（防御性，无成本）。
- **候选③安装机制与宿主完整性机制的未知交互（⑪登记，无证据面）**：
  安装 delta = 蹦床 mmap + stub 写 + **2 页 vm_remap COW**（目标函数
  4380B 跨页，remap 覆盖前后邻函数所在页）+ hook 执行本身；body no-op、
  安装干净、stub 全程存活之后，渲染破坏机制在这三个机械动作与微信自身
  完整性/渲染管线的交互域里**未附着到任何具体嫌疑**——诚实悬置，T5
  实弹是唯一前进路径。**T5 判别设计不变**：⑩态安装后渲染正常 → 候选①
  （撕裂窗）即机制；仍破坏 → 候选③域（届时可在 T5 中拆解安装步骤：
  只 COW 不挂 stub / 只挂 stub 不 COW 二分）。**T5 预期修正：装
  77 续⑧+⑨+⑩ runtime 不承诺修复渲染**——keep_message/tip 的 arm64
  生效（SSO 读取器 + 透传）与渲染破坏是两个独立问题面。
- **⑪活体取证补充**：T4 boot log 两条 arg1 采样 {0x79b72ded80, 0x338=
  824B} / {0x79b715ebc0, 0x1a7=423B} 均 arm64 变体长串（byte0=0x80/0xc0
  偶、cap=size|0x8000...）——⑧布局裁决的活体互证。

## hook 行函数级身份门（77 续，2026-10-26）

**为什么 UUID + 序言门不够**：10-03 微信自更新交付了**同构建号、同
LC_UUID、新字节**的 wechat.dylib——身份门（UUID）与入口门（expected
序言）全部通过，但 9-18 derive 时的函数 0x4bc4d34 在新字节里已是另一个
同家族序言的函数（x1 取证 = 对象字段非 XML SSO，hook 破坏消息解析 = 全
会话渲染占位，台账 T4 推进轮二）。两道旧门对「同序言不同函数」零分辨力；
44 行 hook 行（非补丁位点）对 10-03 世代全部存疑——补丁位点不受影响
（65 轮 23/23 字节级核对 + v1 日常实弹持续有效）。

**schema 扩展（可选字段，向后兼容）**：HookRow / hook_row_parse 新增
`func_size`（门①）与 `anchor_va` + `anchor_bytes`（门②，成对出现）。
旧行不带这些键 → 门不启用、行为与 77 轮前完全一致；带则坏值（0/超界/
半对/垃圾 hex）在解析期整行拒绝（与既有门的哲学一致——半合法的身份
字段比没有更糟）。`tools/derive_runtime_hooks.py` 派生新行时自动携带
func_size。

**门① func_size（布局距离指纹）**：值 = 目标函数起点到 LC_FUNCTION_
STARTS 下一函数起点的**距离**（不是函数字节数——含对齐 padding；这个
定义与派生侧 tools/machutil.py 同源，安装侧 runtime.m 的
func_size_matches 同语义实现，测试缝锁两处不漂移）。安装期从**运行中
镜像自身元数据**（段表 + FUNCTION_STARTS，mach 读探针取 blob，不直解
引用——linkedit 尾部未映射段直读会 SIGSEGV 杀微信）重算该距离并比对：
重编译挪动函数边界即失配。语义上这是「布局指纹」：同 UUID 同序言但函数
重新排布的镜像会被拒。x64/arm64 同机制（两架构切片都带
LC_FUNCTION_STARTS；PE 侧对应物 = .pdata，Windows 新仓复用本设计）。

**门② anchor（字节锚）**：切片内固定 VM 偏移处的期望字节（≤64B）。
建议取目标函数体内 distinctive 指令序列或其引用的常量——重编译几乎必动
的位置。与门①互补：门①看边界布局，门②看内容字节；两者可独立携带。

**fail-closed 边界**：行带任一身份字段但镜像元数据缺失（无
FUNCTION_STARTS / blob 不可读）→ 拒装（kStFuncMismatch=64，独立诊断
位）。带身份门的行宁可不挂；旧行（无字段）不经过此门——向后兼容与
fail-closed 不矛盾：字段存在本身就是「行作者要求该门」的声明。

**arm64 串对象布局与 per-arch 读取器（77 续⑧，2026-10-26）**：字节同一
性判定先行——**场代际（/Applications 装机 dylib）的 arm64 切片与参考切片
逐字节相同**（sha256 0902af60… 双向吻合；「10-03 自更新换 wechat.dylib
字节」叙事证伪），因此参考切片上的全部静态结论直接适用于场字节。arm64
串对象布局 = **{data@0, size@8, cap|flag@0x10}，长/短标志 = +0x10 qword
的 MSB（即 [0x17] 符号判长）**——证据链：0x4a7d6ac 反汇编形态（ldrsb
[0x17] 负=长 → csel data=[x0]/内联 → 't' 字符搜索）、41,334 处 flag 位点
的共读直方图（data/0x10 共读 19,757 次居首）、T4 真机 x1 取证
{0x79b72ded80, 0x338=824B} 逐字段吻合。与 x64 布局（byte0 奇=长 /
size@+8 / ptr@+0x10）相比：**size 偏移相同，ptr 偏移与判长门不同**。

后果与修复：**现行 44 行 arm64 行按 x64 模型读头 = ptr 取到 cap、byte0
奇偶门永假**——arm64 行的 hook 效果（keep_message 与 tip 均经头取
size/ptr）自派生日起从未生效（T4 hits=0 的机制级解释；x64 行不受影响）。
修复已落地：runtime.m `sso_head()` per-arch 读取器（行 arch 置位，arm64 =
[0x17] 符号判长 / size@[8] / ptr@[0]；仅长串路径，短串一律跳过——XML
≥60B 必为长串），变体布局端到端单测锁定。**T4 渲染破坏机制仍未解释**
（hook 体当时为纯 no-op，不推断）；arm64 hook 在真机的首次生效验证 =
T5（ROADMAP 队列第 1 项收尾步）。

**残余分辨力缺口（诚实边界）**：两个不同函数若序言相同、到下一函数
距离相同、锚点字节也相同，仍会过门——概率上锚点选得 distinctive 即可
忽略；根治 = 对 10-03 世代 re-derive hook 点（数天级工程，ROADMAP 顶部
队列第一项）。本门的价值 = 把「重验后发现行失效」变成「装不上 + 可诊断
（kStFuncMismatch）」，从有害（破坏消息解析）降级为无害（不武装）。

## REA 辅助深挖轮（77 续⑰，2026-10-28：arm64 撤回链键集全图 + COW 邻页清册 + T4 msgid 判读的静态裁决）

> 工具：REA 6.7.0（Ghidra 12.1.4 provider，`GHIDRA_INSTALL_DIR` 环境变量 +
> `REA_GHIDRA_STARTUP_TIMEOUT_MS` 调大启动期限）+ 本仓 arm64_index.py 索引 +
> 74 轮 DumpTargets.java 快路（-noanalysis 定点反编译）。目标 =
> var/ab/270100_arm64.dylib（pristine thin 切片，sha256 0902af60…）。

### 1. parse 函数（0x4bc4d34，4380B）键集全图（idx 全引用提取，144 条 adrp 引用）

parse 的完整键提取面（全部经「池基址 lazy-init → std::string → 0x499c33c
在位查 → 0x4a7d700 字符串提取 / 0x4a7d960 数值提取」的同一模式）：

| 键 | 证据 | 产物去向 |
|---|---|---|
| `type`/`subtype`/`content`/`sysmsg`/`session`/`chat_id` | 0x4bc4e14-0x4bc51cc 各 adrp_ldr | 结构体各字段 |
| **`newmsgid`**（8B+NUL，0x4bc56fc） | `ldr d0,[x9,#0xae0]`+`strb wzr,#8` 定长 | **数值化(0x4a7d960) → struct+0x1C8（唯一数值键）** |
| **`replacemsg`**（10B 双段拼装，0x4bc575c） | `ldr d0,#0xe8`("replacem")+`movz "sg"`+NUL | 字符串 → struct+0x1D0 |
| **`revoke_climsgid`**（15B 带 NUL，0x4bc5250） | 池字节 `…climsgid\00` 实证整键 | 字符串 → struct+0x2E0 区 |
| `revoketip` 系（0x4bc52d4 池 `replacem/revoketip/msg`） | 同款双段拼装 | 模板域 |
| 错误路径 | `revokemsg_node is empty` / `TryParseMessage` / `unknown subtype:…` | 日志 |

**对 T4 时代「0x4bc4d34 非 parse 直挂点」疑论的正面反证**：该函数引用的
`revokemsg_node is empty`、`TryParseMessage`、`GetRevokeMessage`（池在
0x89390xx）与 newmsgid/replacemsg/revoke_climsgid 三键提取链，共同把
0x4bc4d34 钉死为 sysmsg/revokemsg 解析函数本体（与 fzlzjerry 270100 入口
互证一致）。候选②（壳改写入口）在此证据面前再降一级。

### 2. 消费簇（0x308xxxx 三函数，0x44541bc 统一调用）与删除键静态裁决

`newmsgid` 全切片恰 4 个引用者 = parse 本尊 + 簇三函数
（0x308953c/0x308b1f0/0x308c154；全部由 0x44541bc 调用）。簇内日志/键面：
`HandleSendTe…svrid:%…`、`sg notice with:%_,%_ has no local ms(g)`、
` newmsgi d nu(ll)`、`leChatRoomTo pMsg`——**本地消息查找键 = svrid
（= newmsgid 数值）**，含 chatroom 分支，无第二个数值 msgid。
独立 `msgid` 字面量的全部引用（0x5a36c48 / 0x6423240）都在 revoke 链之外
（其他子系统）。`<msgid>` 带括号 needle 在切片中不存在。

**队列第 3 项（T4 msgid 判读）的静态裁决**：arm64 删除键单字段化——
parse 提取的数值键只有 newmsgid；`revoke_climsgid` 是并列的字符串字段
（自发/客户端撤回域），非本地查找键。结合 v1 x64 实弹（清 newmsgid 单键
即保留），zero_msgid（清 `<msgid>`）实验的必要性消解：keep_message 单清
newmsgid 的语义在双架构成立。悬置残余：revoke_climsgid 字段的消费端未逐
函数追完（不影响 keep_message 结论）。

### 3. 候选③（安装机械动作 × 宿主完整性）的邻页清册

arm64 stub 写窗的 vm_remap COW 覆盖 [0x4bc4000, 0x4bc6000) 两页，页内
占有者（FUNCTION_STARTS 全 383268 起点清册）：11 个邻函数 + 目标本体——
0x4bc31d0（3944B，仅尾部 312B 入页）、0x4bc4138（240B）、0x4bc4228
（1632B，引用 0x4a7d6ac SSO 助手族）、8 个 ≤164B 小函数（0x4bc4888-
0x4bc4b1c）、0x4bc4b20（532B，自递归）、目标后继 0x4bc5e50（548B）。
形状全为小型 C++ 方法/stub（调用分配器 0x888b8 与 SSO/字符串助手族），
无锁原语/ObjC 方法区/渲染管线符号在页。写路径只动目标 16B，邻页字节
恒等——候选③的具体嫌疑面从「整页未知」收窄为「11 个已知小函数所在页的
COW 身份变化」，且静态无任何一员携带完整性敏感特征。T5 若仍破坏渲染，
二分设计不变（只 COW 不挂 stub / 只挂 stub 不 COW）。

### 4. parse 的派发形态

idx calls 全图：0x4bc4d34 零直接 BL 调用者、零 adrp_add 取址——纯虚表/
重定位派发（__DATA_CONST 静态填充，无指令面引用）。hook 行以函数起点
挂入口不受派发形态影响；「无直接调用者」与 ⑧⑤ 的家族序言稳定性互证。

### 5.5 宿主门运行时实证（77 续⑱，2026-10-28）

非微信宿主 dlopen 本 dylib 的零副作用声明经 REA observe-native-calls
（LLDB）行为级实证：断点 {wxkeep_runtime_init, write_marker, write_marker_ex}
两次独立运行一致——唯构造器命中、两个 marker 写入函数零命中（15s 窗，
coverage=complete），boot log/md5 与全部 marker 候选位逐位未动。77 续⑪
的「enter 行移到 host 门后」修复至此具备静态（代码序）+ 动态（调试器
观测）双证明。

### 5. REA 工具链事实（复用注意）

- REA CLI（6.7.0）无 `open-binary` 子命令：目标经
  `rea function/decompile <path> --procedure <va>` 直传绑定；Ghidra
  provider 需 `GHIDRA_INSTALL_DIR`，169MB 切片默认 330s 启动期限必超，
  须 `REA_GHIDRA_STARTUP_TIMEOUT_MS=7200000`。**负结果定案（后续实测）**：
  全量自动分析 2 小时期限仍不收敛（38 万函数的签名反编译阶段，CPU 158
  分钟零产出），且 CLI 一次性命令 -deleteProject 使完成也不落库——本节
  静态结论由 idx/快路完整承载，REA/Ghidra 全量路线对本切片**不可行**
  （反编译对照已由快路 Ghidra 伪代码覆盖）。
- idx/快路与 REA 的分工：全引用提取与 needle 定长判读用本仓 capstone 索引
  （分钟级）；REA/Ghidra 的增量价值 = 全量分析后的函数命名/交叉引用/
  value-flow 档案，快照（close-binary --snapshot）一次付清后秒级复用。
- **第三只眼 FUNCTION_STARTS 核对（本轮落地，双架构 ✓）**：手写 LEB128
  解码器（raw struct 直读，不经 machutil）——arm64 0x4bc4d34 是函数起点
  且到下一函数 0x4bc5e50 距离恰 4380；x64 0x537dcd0 起点 + 5216 ✓。
  诚实注记：首跑曾误判「NOT a start」——根因是核对者把 LC_FUNCTION_
  STARTS（0x26）误记为 0x1d（LC_SEGMENT_SPLIT_INFO，编码不同解码出未
  对齐垃圾）；machutil/runtime.m/手写三方现一致。


## Ghidra 持久工程（77 续⑲，2026-10-28）

var/ghidra-wx/wx270100arm：270100 arm64 切片 + FUNCTION_STARTS 全量播种
（383267 函数真体，降序 setBody 工艺）。复用：

    analyzeHeadless var/ghidra-wx wx270100arm -process 270100_arm64.dylib \
      -noanalysis -scriptPath var/wxarm \
      -postScript DumpTargets.java <out.c> <hexaddr...>

≈1-2 分钟出多函数伪代码（对照 ⑰：REA 全量分析 2h 不收敛）。工程产物
gitignored；重建 = 三命令（starts 导出 → import+SeedFunctionStarts →
setBody 扩体），全过程见 var/ghidra-wx/*.log 与 MAINTAINING 77 续⑲。

## T5 真机窗口·安装级二分定案（2026-10-31，92 轮）

> 用户开窗执行 T5-RUNBOOK。Phase 0（macOS 27.0.1/26A434 未变、270135、
> v1 双补丁在役、微信退出）→ Phase 1 BASE 武装尝试 → Phase 3 变体二分。
> **Phase 1 真实撤回实验未做**（武装失败即无 runtime 效果可测，撤回行为
> 由 v1 字节补丁解释——翻案终裁口径）。

1. **[三数据点闭环]**（同一微信、同一窗口、同 prologue 门
   `f85fbca9f65701a9f44f02a9fd7b03a9` 全过）：
   - **BASE**（COW 自映射+stub 写）：`istep=2 errno=322`——目标页改写，
     vm_remap 拒绝码；
   - **T5A**（write_entry_stub 入口即返=零写入）：`installed=1
     istep=0 errno=0`——**安装链其余全部健康**（LC 注入/dylib 加载/
     hooks 表 2 行匹配/序言门/回调计数 cb≈957→1196/30s marker 回写）；
   - **T5B**（删 COW、mprotect 直写）：`istep=2 errno=13`（EACCES 裸）。
   → **机制定案：失败精确锁定在 write_entry_stub 内的目标页改写步骤**；
     COW 自映射（322）与 mprotect 直写（13）**双双被策略拒**——不是
     COW 实现问题，是签名文件页在进程内根本不可写化（frida#3752
     CS_LIBRARY_VALIDATION 同根因；WeChat 虽持 allow-jit/
     disable-library-validation entitlements 也不豁免对既有 __TEXT 页
     的写化）。归因表 **R5 命中**（T5B 拒装 EACCES=COW/写化必要性实锤，
     且证明无替代路径）。机械终审（76f2126 四层全灭）在更细粒度上复
     确认，get-task-allow 态不改变结局。
2. **[背景位排除]**：`uuid-mismatch`+`scanmiss=1` 在成功（T5A）与失败
   （BASE/T5B）两路恒在——是每次回调重扫的常态背景位，**非失败原因**
   （此前 status=21/25 的位解读歧义就此消除）。
3. **[队列第 1 项处置]**：T5 的进程内武装判别**完成关账**——
   R2/R5 落定，keep_message/自定义 tip 的真机语义验证被机械封死
   （进程内不可武装 ⇒ hook 无法存在 ⇒ 无语义可验）。**唯一复活路线 =
   安装期磁盘改入口 3 指令 + __DATA SLOT**（79 轮已记档的 fzlzjerry
   社区实证路线，与我们磁盘管线同族）——属独立建设轮，非本队列项。
   runtime 线在 macOS 27 上的「进程内武装」正式关档。
4. **[机器终态]**：runtime 注入清零（LC 引用 0）、v1 双补丁在役
   （doctor overall protected）、微信退出。三份 dylib 变体（BASE/T5A/
   T5B）与预构建管线留档 var/t5/ 可复跑。

## V3-M2-R1 克隆原型缝骨架（2026-11-01，103 轮）

> 立项与机械设计见 docs/V3-CHARTER.md §1-§2。本节记 R1（骨架轮）的
> 落地面与边界。**上轮修正回顾**：M0 实弹定案「群聊 suppression 与 tip
> 是同键事件」（清零双杀/放行双活）——单实例不可兼得，克隆=群聊兼得
> 的唯一路；插入族 RE 未对位是 R2 前置。

### 机制面（全部落地）

- **配置键 `clone_message`**（默认关）：apply_policy_dict 应用；CLI 面
  `wxkeep runtime clone on|off|status`；写链 writeCloneMessage（与
  writeTip 同 mergedWriteBaseSeeded 真源收敛）。
- **hook 体捕获点**：非自发分支、**先于 keep_message 清零**（清零会改写
  我们捕获的数字——顺序即语义）。自发撤回不克隆：selfskip 门在分支
  之前，M3「自撤不克隆」由门序天然成立。
- **只读提取**：`extract_tag_u64`（zero_tag_digits 的提取孪生：非数字
  停/全零=无）/ `extract_tag_text`（截断安全恒 NUL 尾）。捕获
  `<newmsgid>` + `<fromusr>`。
- **时序解耦（风险#2）**：hook 线程零宿主调用、零 DB 触碰——深拷贝成
  堆事件后 `dispatch_async_f` 到私有串行队列 `wxkeep.clone`（dispatch_once
  惰性建队）。事件不引用 XML 缓冲（parse 返回后生命周期不归我们）。
- **证据位**：marker 增 `clone=`（捕获派发）/`clmiss=`（工作函数无宿主
  方法表丢弃）两字段；`runtime status`/`runtime clone status` 展示。
- **失败面收敛**：提取失败=skips 计数；OOM=放弃本次（计数不虚报派发）；
  任何路径不阻断 hook 主体——克隆是加法实验，绝不放大为消息链故障。

### R2 前置（显式未接）

工作函数 `clone_work` 的宿主直调表**有意空置**：消息表读/插入族是 R2
的 RE 目标（charter §1 只对位了读路径锚点 0x32edaec/0x309ac50/0x102b740
[x64 基线]；插入族从未定位——75 轮存储族全图与 decomp_mac_insert*.c 全
是 revokemessage 表）。数据行拟走 runtime.json hooks 行扩展字段（同
hook_off 机制，derive_runtime_hooks.py 产出）。无方法表 → clmiss= 递增
=「机制全程真实驱动且可证惰性」的证据，非故障。

### 测试与验证

- +4 单测（263 全绿）：提取正负例（含 19 位截断/全零已清零形态/无 tag）、
  捕获端到端（快照派发前可见、连续调用结果互不污染——快照位语义缺陷
  在首版测试中当场抓出改直返）、配置端到端（**XML plist**——JSON 不是
  plist，跨格式静默回落契约顺带锁死）、writeCloneMessage 往返（既有键
  保留）。
- release 产物：libwxkeep_runtime.dylib 87KB，clone 符号在位。

### E2E runbook（用户窗口；机制在役验证=M2-R2 前门）

```bash
swift build -c release
# 微信退出后（副本路线，不碰在役装机件）：
wxkeep clone create                          # 独立 bundle id + 数据目录
wxkeep runtime install --app <副本路径>      # LC+dylib+entry-slot+重签
wxkeep runtime clone on                      # 主实例或副本的 runtime.json
open <副本路径>                              # 启动（弹登录窗）
wxkeep runtime status --app <副本路径>       # marker 含 clone=0 clmiss=0 + hook 武装
python3 tools/launch_soak.py                 # 可选：对照浸泡
# 实弹增量（M4 语义面）：对副本账号发一条消息并撤回 →
wxkeep runtime clone status                  # clone≥1 clmiss≥1 = 捕获链真机贯通
wxkeep runtime remove --app <副本路径>       # 清场（幂等）
```

## V3-M2-R2 消息行读写面对位轮（2026-11-01，104 轮）

> 目标：克隆缝的宿主直调合同清单（读路径全链 + 插入族入口 + 撤回写点
> 布局）。全部地址 = **arm64 270135**（在役构建，charter 锚点经 idx 逐
> 一确认为精确函数起点）。工件（伪代码/脚本/索引）在 var/（隐私门，
> 不入库）；本节是持久记录。

### 工具链事实（本轮沉淀，复用省 30 分钟）

- **Ghidra 快路全流程**：`analyzeHeadless var/ghidra-wx wx270135arm
  -import var/ab/270135_arm64.dylib -noanalysis`（首导 6 分钟）→ 后续
  `-process` 免重导（每轮 ≈2 分钟）。seeding 用 `M2SeedCreate.java`
  （修两处：原 SeedFunctionStarts 整行 parse 遇两列 seeds 即炸；本仓
  idx 才是 FUNCTION_STARTS 权威——**var/wxarm/270135_seeds.txt 与本
  dylib 不同源**，缺 0x4cd5e8c 等全部目标，270135_seeds_idx.txt 为重
  生版）。定点扩体 `M2ExpandExact.java`（须 `getFunctionsOverlapping`
  全清相交函数——散碎 1B 残留触发 OverlappingFunctionException 连坐）。
- **SSO 池扫描**（`var/ab/m2r2_ssopool_scan.py`）：列名明文池定位
  （"message_content"@0x98539cf、"svrid\x00create_time"@0x98406f7、
  "AddMessage"串簇）+ idx 引用回查=业务层函数发现的一线方法。

### 合同清单（ABI 契约，直调接线的设计依据）

**读路径全链**（consumer_main 0x31a96d8 伪代码直读）：
```
lookup:  0x32edaec(out_buf, service, key_str, x3, 0)
              service = consumer_this + 0xb78   ← 服务句柄是消费者字段
              key_str  = 撤回键（栈上构造，std::string）
wrap:    0x309ac50(wrap_out, lookup_out)        ← shared_ptr 引用计数 ++/--
hit 判:  wrap_out + 0x278 bit0 == 1             ← 命中位（charter 预言证实）
getter:  0x102b740(sret{obj,ctl_block}, wrap_out)  ← ctx+0x220/+0x228 取
              dynamic_cast 后 strong count +1；100B 函数，最简 ABI
服务定位: 0x05e1d978(N)  ← GetService 按索引（未命中腿 N=3 日志服务；
              AddMessageResource 守卫 N=4；存储服务索引 TBD=R3）
```

**消息对象布局**（0x4cd5e8c 伪代码判读，撤回写点）：
- `+0x7e`：content `std::string`（replacemsg 原地覆写目标——**arm64
  libc++ SSO 布局与 hook 已读的 XML 串同构，sso_head 直读**）
- `+0x7d` bool / `+0x87` u32 / `+0x3e9` byte(=1)：撤回标记字段
- 递归自调 + 互调 0x4cd5d88：消息树/子结构遍历

**撤回写点 0x4cd5e8c**：
```
(param_1, shared_ptr_vec* param_2, revoke_ctx* param_3)
  param_2 = 消息对象 shared_ptr 向量（begin/end 经典布局）——**对象已在
  手，content @+0x7e 写前可读，零查找零服务获取**
  revoke_ctx+0x1c8 → { +0x10 int, +0x14 int(=4 时改写 content),
                       +0x20 string=tip 文本, +0xc u32 }
  写的是【内存对象】——持久化在下游 WCDB object-store（非本函数 SQL）
```

**插入族业务入口 0x33fd190 = AddMessageResource**：
```
(this?, vector<shared_ptr<msg>>* param_2, param_3)
  守卫段：param_2 空/vec 空 → GetService(4) + "AddMessageResource" 日志
  （行号 0x21a/0x221）；vector begin/end = plVar13[2]/[3]
  WCDB 库层 = 0x56xxxxx 区（SSO 池 "WCDB" 串簇实证）；业务层在其上
```

### 缝位比较（R3 接线的设计裁决输入）

| | A：parse 入口 hook（R1 现位） | B：0x4cd5e8c 写点 hook |
|---|---|---|
| 捕获时机 | 撤回 XML 到手，**但撤回未解析**——须自建 service+key+lookup 三连 | **对象已在 param_2 向量**，content 写前可读，零查找 |
| 服务获取 | 需定位存储服务单例（0x05e1d978 索引 TBD 或构造链追） | param_1 = 服务句柄候选（调用者反编译被 jumptable 截断，R3 补） |
| 构建churn | hooks 行既有机制（parse 挂点已验证 44 行） | 新挂点=新派生轮（家族一致性门全重走） |
| 与 R1 骨架 | 捕获已在位，差读链 | 捕获点迁移，异步派发骨架复用 |

**R1 的 XML 捕获面不浪费**：无论缝位，newmsgid/fromusr 提取仍是克隆
事件的键与元数据；R2 合同给出的是「content 从哪读」。

### R3 剩余清单（接线前置）

1. 0x713cb34（0x4cd5e8c 调用者，4 调用点）反编译被尾部 jumptable
   （0x7140008）截断——param_1 服务语义未定案；jumptable 恢复或改
   逐调用点截反汇编。
2. AddMessageResource 全链（守卫后段）：插入 SQL 构造 + 队列归属
   （异步派发在哪一层——风险#2 的实证项）。
3. 存储服务索引定案（0x05e1d978 的存储槽位）或 consumer 构造链追
   （+0xb78 赋值点）。
4. 数据行 schema 定稿 + 直调表接入 + 副本 E2E（runbook 已在 R1 节）。

## V3-M2-R3 服务获取攻坚与缝位定案轮（2026-11-01，105 轮）

> 目标三项：调用点实参语义定案 / 存储服务获取 / AddMessageResource 全
> 链。结果：①完成（翻案）；②判为独立后续轮（三层阻障，见下）；③业务
> 级完成。缝位裁决据此定案：**R4 主攻 seam B（写点 hook）**。

### 1. 调用点判读翻案（idx 调用图必须桩层感知）

对 0x4cd5e8c「4 个调用者」窗口反汇编（capstone，var/venv）实锤：全部是
**libc++abi 桩**（`adrp x16/ldr x16/br x16` __stubs 三连）——`bl
0x714012c` 实参 `x0=[x25]（向量元素）/x1=0x9c4cbe0/x2=0x9eba3c8/x3=0`
= **`__dynamic_cast(obj, src_type, dst_type, 0)`**。即 0x4cd5e8c 体内
的这些 BL 是它自己的 dynamic_cast/析构助手调用，不是「谁调用写者」。
**教训入册：本仓 idx 的 calls 反演在导出符号（有桩）上会把「体内出边」
误判为「入边调用者」——凡导出函数的调用图反演必须先解桩**（与 77 续
objc_stubs 无标注同族坑）。

### 2. 存储服务获取：三层阻障，判为独立轮

- consumer 的 `this+0xb78` 构造期注入——构造链未定位；
- `+0xb78` 写入者扫描太泛：76 站点/36 函数（常见偏移，多类共有）；
- lookup 0x32edaec 的 calls 图**外部调用者=0**（consumer 实调它——经
  桩层间接，BL 目标=桩地址而非函数本体）；统一分发器 0x44541bc 反编译
  落中段碎片（体扩未中）。三层都指向同一后续工作：**桩层感知的调用图
  重建（解桩后再反演）+ 消费者构造链定点**。独立轮做。

### 3. AddMessageResource 全链（业务级完成）

守卫后段：逐项处理（FUN_033f748c）→ **FUN_03aeddb4 共享写分发枢纽**
（R2 反演已见其枢纽地位——AddMessage/HandleMessageAdd 双向汇聚）→
任务对象构造（vtable PTR_FUN_09f2b3b8 族 + FUN_003b1afc 键值装配）。
队列归属在枢纽体内（开——风险#2 的实证项随解桩轮）。

### 4. 缝位定案（R4 主攻方向）

**seam B（0x4cd5e8c 写点 hook）为 R4 主攻**：
- 捕获面零依赖：param_2 向量在手、content @+0x7e 写前可读——**不需要
  服务获取**（seam A 的读接线被服务阻障封死）；
- revoke_ctx（param_3+0x1c8→+0x20 tip 串/+0x14 type）同帧可得——克隆
  事件的撤回元数据免二次提取；
- 代价=新挂点的家族一致性门全重走（T6 机制全链复用，R1 异步派发骨架
  原样接新捕获源；XML 捕获面保留为键通道）。
R4 清单：①写点 hook 行派生（新 hook_off=0x4cd5e8c 族）+入口 SLOT 二
点；②克隆工作函数接真实 content 捕获（sso_head 直读 +0x7e）；③插入
路径随解桩轮定案后接直调表；④副本 E2E。

## V3-M2-R4 写点 hook 落地轮（2026-11-01，106 轮）

> R3 定案 seam B 的机制落地：克隆第二挂点全链（数据行→EntrySlot 二点化
> →install/remove→runtime.m 第二 SLOT+thunk+内核读捕获体）。266 测全绿
> （+3）。真机武装=副本 E2E（runbook 在 M2-R1 节，待用户窗口）。

### 机制面

- **数据行**：HookRow 增 `clone_hook_off/clone_expected/clone_func_size`
  （成对出现，单边整行拒绝；x64 行带字段=坏行）。270135 arm64 行首发
  克隆数据：写点 0x4cd5e8c、入口原像 FFC302D1FC6F05A9FA6706A9（12B，
  pristine+idx 派生）、func_size 728（LC_FUNCTION_STARTS 距离）。
- **EntrySlot**：`planArm64(slotIndex:)` 参数化——槽 0=主 hook、槽 1=克
  隆写点，同区 8B 步进（真切片双槽互证：slotVA 恰差 8、双补丁自解码各
  归各槽）。install 一次落盘双补丁（同一原子写）；remove 双站还原。
- **runtime.m**：`hook_target_t` 克隆字段 + 行解析门（relocatable 门
  同主点）；`revoke_clone_hook` naked thunk（全参透传，同主点结构）→
  `clone_hook_body`：**全部解引用走 mach_vm_read_overwrite 内核级读**
  （遍历宿主容器用户态裸读垃圾指针=崩溃，内核读只返错——实验缝绝不放
  大为消息链故障）；向量形态双候选（{b,e}@0/8 与 @0x10/0x18，decomp 口
  径）形态门择优；对象 content @+0x7e SSO 读出、深拷贝证据（长度入
  marker `clrow=`/`cllastlen=`，内容不落盘不落 marker——隐私面）。
  `arm_clone_site`：序言门+函数身份门+蹦床重建+第二 slot-fill，独立失
  败面（kStCloneFail=128 位，不拆主 hook）。实验开关 clone_message 关=
  纯透传（挂点命中零动作）。
- **CLI**：runtime status 克隆证据行扩 clrow/cllastlen；status flags 判
  读位 clone-fail。

### 诚实边界

- **content 捕获与 XML 捕获（R1）的关联**（msgid↔content 事件配对）未
  实现——当前两路证据独立计数；配对设计随插入直调轮（R5）。
- 插入直调表仍空置（clmiss= 语义不变）；解桩调用图重建（服务获取）独
  立轮。
- 真机验证分层：单测全链（合成向量走真实内核读路径）+ 副本 E2E（用户
  窗口）→ 真机实弹（M4）。

## V3-M2-R5 配对与解桩轮（2026-11-01，107 轮）

> 两题：msgid↔content 配对（完成，267 测全绿 +1）与解桩调用图（工具
> 建成 + idx 漏边实锤 + 组合扫描负结果）。服务获取仍未闭合——但阻障
> 定性被本轮部分翻案。

### 配对（R5 核心，已落地）

- **配对槽**：XML 捕获（parse 入口）暂存 msgid+时间戳 → 写点捕获读取
  并 CAS 清零消费（多对象写点只配首捕）；**陈旧槽 >30s 不配对**（防跨
  撤回串绑）。完整记录 `clone_full_t {msgid, fromusr, content[≤255]}`
  深拷贝入队——**R6 插入直调表的消费单元已就位**。
- 证据：marker `clpair=`；CLI 展示。测试：真实 XML 捕获→写点消费→
  clpair 推进→CAS 后不重复配对（端到端，267 全绿）。

### 解桩与调用图（工具 + 两个实锤）

- **stubmap.py**（var/ab）：解析 __stubs 1745 桩（adrp/ldr/br x16 →
  GOT 槽 → `xcrun dyld_info -fixups` 绑定）——**全部为外部 bind，内部
  rebase=0**：GOT 只挂外部符号，wechat.dylib 内部调用不经桩（R3 的
  「桩层遮蔽」假说**证伪**）。
- **idx 漏边实锤**：consumer 0x31a96d8 体内五条直连 BL（lookup/wrap/
  getter/writer 全链，0x31aa5f0 起）在 idx calls 图中**缺失**——capstone
  线性扫描重同步失步（家族缺陷）。R3「外部调用者=0」的一层阻障实为
  **扫描工具缺陷**。**后续 RE 凡用 idx calls 反演必须 capstone 直扫复核**
  （本轮已有 stubmap 反演双保险）。
- **服务获取组合扫描负结果**：`str xN,[xM,#0xb78]` 76 站点 × 近程
  `bl GetService(0x5e1d978)` = 0 命中——服务值非 GetService 近程写入，
  构造参数流入（链在创建者侧）。

### 服务获取（R6 入口，诚实未闭合）

残余路径：consumer 构造参数 ← 创建者 ← 分发链（2-3 hop）。低成本候选
实验（副本 E2E 窗口内）：GetService 索引枚举（`mov w0,#N; bl` 站点统计
N 的值域）→ hook 侧以候选索引试探 lookup + marker 证据回读——**运行时
验证代替猜索引**（猜错索引=错对象进 lookup=崩），实验开关背后零风险。

## 108 轮（2026-11-01）：R6 静态前置完成 + 0x5e1d978 翻案 + 主动体检第三轮

### R6 静态前置：0x5e1d978 = 日志级别门，不是 GetService（M2-R2 勘误）

- **勘误**：M2-R2「服务定位器 0x05e1d978(N)（GetService 按索引）」的判读
  被 108 轮直接反汇编**推翻**——函数体只有 5 条指令：
  `adrp x8,0xa125000; ldr w8,[x8,#0x78]; cmp w8,w0; cset w0,ls; ret`，
  即 `return g_state(0xa125078) <= N`。consumer 反编译（decomp_m2r2_
  consumer.c:164 等 11 处）的调用形态 `iVar4 = FUN_05e1d978(3); if
  (iVar4 != 0) { 解混淆字符串表; log }` 实锤：**日志级别门**
  （0xa125078=全局日志级别，N∈{0..5}=六级严重度）。
- **全量值域枚举**（var/ab/scan_getservice_idx.py，原始 BL 扫不经 idx——
  R5「idx 漏边」教训的合规工具）：27553 站点，99.84% 立即数可判读，
  **N∈{0..5} 恰 6 值**（N=2×13895 / N=4×9101 / N=3×2823 / N=5×1087 /
  N=1×511 / N=0×93），其余 43 站寄存器流入（mov-reg/call-result/ldr）。
- **R5 负结果的再解释**：「str+0xb78 × 近程 bl GetService = 0 命中」不是
  「服务值非近程 GetService 写入」——0x5e1d978 根本不是 GetService，
  该组合扫描的前提作废。真正的服务获取路径不变：consumer this+0xb78
  的**写入者**（创建者链）。
- **R6 正道重述**：静态侧定位 +0xb78 写入者链（76 站点已扫、值自构造参数
  流入→创建者←分发链 2-3 hop）；或副本窗口运行时试探（对 6 个候选
  「服务注册表查询函数」逐一试探+marker 证据回读）。索引枚举本身不再是
  R6 前置——它枚举的是日志级别。

### 主动体检第三轮（108）：P0×1 + P1×4 + P2×5 + P3 批全修（269 测全绿）

双评审（CLI 面 + 引擎面）24 项发现，逐项人工复核后全修：

- **P0 克隆蹦床 UDF**：`clone_expected` 12B 行 × 补丁态 = 蹦床重放
  12B 真指令 + 4B memset 零（UDF#0）→ 首次撤回写点调用即 SIGILL（与
  clone_message 开关无关——thunk 透传也尾跳蹦床）。修：行门收紧恰 16B
  + 装机行扩为 pristine 实读 16B（F85F07A9=stp x24,x23,[sp,#0x70]）+
  序言门 memcmp 扩 16B + 数据↔切片一致性回归（EntrySlotTests）。
- **P1 remove 双站还原两次落盘**：中间窗「主点已还原+克隆跳板在位+未
  重签」= 95 轮 CS 击杀态 → 两站合并单次原子写。
- **P1 update-guard apply 方向盲**：enable 成功报失败、cfprefd 丢弃反报
  成功 → 按方向校验期望终态；enable 不再顺手打开 SUSendProfileInfo 遥测
  键；`.on` 补微信运行守卫。
- **P1 privacy-guard sudo 探针读 root 域**：全部跳写→「请重试」死循环 →
  探针与写同走 launchctl-asuser 委托。
- **P1 patch 附带防护回归复装**：dcbad63 把 restore 的「不附带偏好写入」
  误删到 patch 头上（README/报错文案一直承诺附带）→ 恢复附带 +
  如实分报。
- **P2**：kStCloneFail 被 `= kStArmed` 覆盖（→ `|=`）；SLOT 填充 plain
  store 无跨核 release（→ `__atomic_store_n RELEASE`，72·L3① 同族窗口
  封死）；arm64 可换址门漏 b.cond/LDRSW-lit/PRFM-lit 三族（→ 补判，
  现役行零误拒）；--signatures 显式路径静默回落（→ 存在性门）；
  install dylib 拷贝失败回滚裸 try?（→ 如实分报）。
- **P3 批**：tip 双缓冲双读撕裂（一致快照）；配对 fromusr 错配窗口
  （pending 槽暂存快照，写序 publish）；写点遍历 256 上界只计完整捕获
  （迭代计数分离，防 65536 次空转内核读）；tick stub-alive 只认旧 stub
  形态（slot 态恒 alive=0 误导——双形态判读+内核读）；Patcher 重叠门
  fileOffset 全等（→ 区间交叠）；doctor manifest 目录 vs 显式 --config
  （→ 验实际装载目录）；journal 写前失败残留（→ locate 失败即收口）；
  managedKeys 漏 clone_message；locate --append 帮助文本；--signatures
  别名统一；clone remove/launch tilde 展开；runtime status 克隆共享
  App Group 披露；doctor abstract「杀机预测」措辞（实现早已 watch 级）。
- **V3-M3 负控前置**：cloneCaptureFuzzNegativeControl（确定性畸形语料
  400+ 条：捕获≡提取逐缓冲一致 + 坏 XML 不暂存配对槽）——M3「坏 XML
  不触发插入」的捕获/配对段先钉死，R6 接表后断言面自然延伸。

## 109 轮（2026-11-01）：写点合同三方互证定案 + R4 捕获体合同修正（269 测全绿）

> R6 静态正道轮（+0xb78 写入者链追踪的铺垫轮）。产出 = 写点全合同修正
> （disasm + decomp + 调用点三方互证）与 R4 捕获体的诚实化重写。

### 写点 0x4cd5e8c 全合同（109 定案，三方互证）

- **签名**：`write_point(msg_obj, &shared_ptr{inner,ctl}, wrap)`。
  caller = consumer_main 体内 **0x31aa680**（0x102b740 getter 的 sret 结果
  经 `ldr x0,[sp,#8]` 直通 BL；x1 = `{obj+0x6b0, obj+0x6b8}` 栈拷贝且
  caller 已 bump ctl+8；x2 = +0x278 命中 wrap）。写点体内 x0 仅自递归
  透传（0x4cd60c0 `mov x0,x20`）。
- **M2-R2 勘误①**：「0x713cb34 = 写点调用者」是 **idx calls 图假象**（R5
  入册的 idx 漏边家族缺陷第三实例）——原始 BL 全量扫证明写点直连调用者
  只有 2 站（0x31aa680 + 自递归 0x4cd60c8）。0x713cb34 本尊在 0x713xxxx
  区（自有 3 个调用者），与写点无直连。
- **M2-R2 勘误②**：「content @+0x7e / 标记 +0x7d/+0x87/+0x3e9 属消息对
  象」归因错误——这些字段在**行对象**上（体内 0x714012c 按列名取出的
  返回值，基址 [sp,#0x40]/x0）；msg_obj（args[0]）体内只写 +0x3e8/+0x438。
- **行对象链**：inner（=msg_obj+0x6b0 pointee）→ vtable[0x10] 调用返回
  行向量 → 逐元素 `0x714012c(元素, 列名A@0x9c4cbe0, 列名B@0x9eba3c8, 0)`
  取出行对象 → 写撤回标记 +0x3e8/+0x3e9/+0x438 + `0x4cd5d88` 合并
  config 字符串 → **行 +0x7e ← config+0x20 覆写**（撤回提示文案落行）。
- **配置对象链（新发现）**：`[[0xa51f728]+0x38]` = 撤回提示配置——
  +0xc(u32)/+0x10/+0x14(mode，写点按 ==3/==4 分支)/+0x18/+0x20(文案串)。
  行+0x7e 的 content 即此来源——**写点不携带原文**，原文在撤回前已在行上
  （覆写即失）。宿主自己的提示文案机制就在这条链上。

### R4 捕获体合同修正（代码，269 测全绿）

- **旧体前提作废**：「args[1] = 对象向量（begin/end 双候选 + 256 上界遍
  历）」是对 caller 伪代码的误读。真实 args[1] 解一次引用即 inner 单对；
  旧形态门在 (vtable,next-qword) 邻域上碰运气 = 假捕获/垃圾 cllastlen
  证据污染（kread 全程兜底不崩，但证据不可信）。
- **新体（诚实能力面）**：事件（clrow）+ msgid 配对（CAS 消费不变）+
  `clone_dispatch_full(msgid, fromusr, NULL, 0)`——**content 采集移交
  R6 工作函数**（异步侧宿主调用合法）按 msgid 重查；本缝零宿主调用红线
  不破（行枚举需 vtable[0x10] 调用，hook 体禁）。cllastlen/objcaps 恒 0
  待 R6 真源。测试缝（clone_rows）与两测同步重写为合成 pair 形态。
- **设计含义（R6 铸型）**：seam B 捕不到原文（行+0x7e 在 hook 体可及范
  围外且覆写即失）→ **克隆事件必须以 msgid 为键、R6 工作函数异步重查**
  （读路径合同 0x32edaec(out, service, key, x3, 0) + 0x102b740 getter，
  查得即插）——R5 的配对架构（msgid 通道）由此成为唯一正道，本轮证据
  反而加固了它。

### 服务获取负结果（确认，R6 残余）

0x32edaec 全部 6 个直连调用者的服务句柄全部 = 各自 this+0xb78（x19/x21/
x25 对象派生），**无全局捷径**。+0xb78 写入者链（consumer 构造 ← 创建者
← 分发 2-3 hop）仍是 R6 静态目标；或副本窗口运行时试探（hook 侧从
consumer_main 的调用者帧回溯——0x45a5910 是 consumer_main 唯一直连调用
者，写入者链大概率短）。

## 110 轮（2026-11-01）：R6 静态正道收口 + 证据步（clsvc）+ 主动体检第四轮（275 测全绿）

### R6 静态正道：+0xb78 写入者链 → 成员对象定案（翻案 109 定性）

- **RE 链**（270135 arm64，idx+capstone 全程）：handler 0x45a4948 @
  0x45a5910 调 consumer_main，其 this 来自注册表 get-or-create
  `0x268f370(manager, type key@0x9da2000)`——未命中走 map 工厂
  0x4540bd8 → 闭包（vtable@0x9e870a8）→ 模板迷宫。**换道**：__text
  界内 +0xb78 STR 全量扫描（76 站/35+ 函数）∩ consumer 类方法区
  （0x317xxxx-0x321xxxx）唯一命中 **0x3199f78**。
- **0x3199f78 = setter/initializer**：`new(0x90)` 双 vtable 对象
  （0x9deeb48@+0 / 0x9ded4a8@+0x18，多继承）→ 存入 `[this+0xb78]/
  [this+0xb80]`（shared_ptr 形态，含旧值引用计数递减）。caller =
  0x317b850（consumer 类方法区）。**+0xb78 = consumer 成员对象，非外部
  服务句柄**——109 的「+0xb78 写入者链（创建者←分发 2-3 hop）」与
  「服务获取三层阻障」定性作废：不存在注入链，consumer this 即全部。
- **x19 存活链（R6 运行时钥匙）**：consumer_main 序言 `mov x19,x0`；
  svrid 查找站 0x31aa5dc `ldr x0,[x19,#0xb78]`→`bl 0x32edaec` 直证
  x19=consumer this；至写点调用 0x31aa680 区间无 x19 复写（仅 x20/x0/
  x8/x9 被写）——**写点 hook 入口处 x19 = consumer this**（自递归路径
  由被调用者保存约定保全）。
- **读路径直译合同**（R6 工作函数照抄；**141 勘误**：`0x4a2b524`
  keyctor 直调已从 worker 移除——键改由 R15/R16 lu 快照（写点路径由
  帧快照）字节重建，140 续③ UAF 事故闭环，见 R11 节 141 修正）：
  `0x32edaec(x0=[x19+0xb78], x1=&key, x2=[sp+0x488], w3=0, sret)`
  → `0x102b740(x20, sret)` 取 msg_obj。
- parse 唯一直连调用者 = wrapper 0x4d1f6c4（其自身无直连 BL 调用者，
  纯间接到达——R1 三盲实证同族）；consumer_main 不直调 parse。

### R6 证据步（代码）：clsvc=

- 克隆 thunk（revoke_clone_hook）bl 前快照 x19 进全局（x16 IP 草稿位
  寻址，帧布局零改动——透传契约测试全绿实证）；hook 体内核读
  `[x19+0xb78]→[svc+0]` 与 `base+clone_svc_vtable`（行可选字段，270135
  =0x9deeb48）**双视图**比对（141 勘误：Δ=0x16a0 的第二接口视图同过门
  ——`svc_vt_matches()`，见 R11 节 141 修正），命中计 marker `clsvc=`。**零宿主调用**；x19 为垃圾
  值时比对不中（内核读兜底），绝不放大为动作。
- wire：HookRow += `clone_svc_vtable`（hex，坏值整行拒绝）；Swift 侧
  knownHooks 270135 行携带；`runtime status`/`runtime clone status`
  显示 clsvc=。真机一次撤回即出证据——非零即 R6 接线钥匙实证。

### 主动体检第四轮（双评审）：P0×1 + P1×3 + P2×5 + P3×12（2 项裁定拒改）

- **P0 SLOT 落点双门（runtime.m try_slot_fill）**：原实现只验入口 12B
  指令形态即对解码地址做 8B release 写——同 UUID 内容漂移（10-03 事件
  实证形态）下入口可能恰为 __objc_stubs 原生三连，slot 解向任意常量/
  GOT 槽：只读页 store=SIGSEGV 启动即死 / 可写页=野写劫持。修：内核读
  SLOT 必须成功且**当前值为零**（CLI detectPatched 同口径——objc_stub
  引用槽恒非零一并挡掉）+ mach_vm_region 页可写门。回归：
  wxkeep_runtime_test_slot_gate（预置非零→拒装/零→武装）。
- **P1 journal 洗白链（三方修复）**：resign 抛错后字节已改+签名陈旧，
  doctor 判「疑似写完未收口→重跑 patch」→ 全 alreadyPatched 跳过重签
  → complete() → protected 假象（启动 CS 击杀）。修：① journal Record
  += `resigned` 位（markResigned 在重签成功后写盘）；② patch/restore/
  runtime remove 的幂等重跑在 journal 残留在场时**强制重签一次**（不受
  wroteAnything 门）；③ doctor「字节完好」分支按 resigned 分流——
  未确认→先 restore 归一（同治签名）；另 doctor 新增 `codesign --verify
  --strict` 实测（-dvv 只读结构，改字节后照样报 adhoc——必崩态全盲）。
- **P1 restore 写前失败不清 journal**：unsupportedBuild/restoreUnavailable
  在首写前抛出却留残留 → doctor 永久开「重跑 restore」死循环处方（且
  覆盖正确的 locate 指引）。修：catch 内识别两类写前错误即 complete()。
- **P1 Engine 记账滞后洞**：Patcher Phase-2 中途抛错时字节已部分落盘，
  但 wroteAnything/patchedBinaries 等正常返回才更新——「半套态补一次
  重签」的恢复条件恰在此恒假。修：per-target 调用包 do/catch 保守标记
  后重抛（patch 与 restoreTargets 双侧）。重签幂等，多签无害。
- **P2 批**：① thunk 尾跳改 `add x16; ldar x17; br x17` + wrapper 存
  储改 RELEASE——发布序在 wrapper 边配对闭合（SLOT 桩 12B 磁盘编码装
  不进 ldar，该边维持 stlr+普通 ldr 残余，注释在案）；② install_hook
  未补丁态入口读改内核读（坏行指向未映射区从构造器 SIGSEGV 降级拒装）；
  ③ bootlog 环形缓冲（64×176B，fetch_add 分槽）——武装路径在 add_image
  回调（dyld 持锁）不再做 Foundation I/O（自家红线，marker 同理由移出
  而 bootlog 漏了）；安全上下文（构造器尾/arm_late/30s tick）统一落盘
  +4MB 截断；④ hook_row_parse 全部 .UTF8String 过 nil 安全版 ns_u8()
  （未配对代理 → nil → NULL 解引用，配置在腾讯可写容器——威胁模型在案）；
  ⑤ locate --append 备份失败从 try? 吞改为中止+指引（旧文案把「备份
  失败」谎报成「首次定位」）。
- **P3 批**：arm_clone_site 失败 munmap 蹦床 + 「盘上补丁在场而 SLOT
  未填」矛盾态 bootlog 留痕（W^X 下运行时无中和手段，收口=remove/重装）；
  hook_off/clone_hook_off 换严格 hex（strtoull 吞尾部垃圾=错址落地）；
  ULEB128 shift≥64 UB 门；probe_match_target 回传 sizeofcmds（区域扫描
  路径最后的用户态裸读消除）；SafeWrite 权限回写失败如实抛；runtime
  remove dylib 删除失败如实分报；clone create 暂存名+rename（中断残留
  可识别可手删）+notAClone 文案给下一步；install blocked 措辞后置到
  entrySlotOK 判定（消除自相矛盾输出）；README 覆盖清单/runtime.json
  双写两处漂移修正；tip/clone-on 在组件未装时改「已保存，install 后
  生效」（效果主张不再空转）。
- **裁定拒改（记录理由）**：① revoke_hook_body args[1] 24B 诊断快照裸
  读——该指针是 parse 的真实参数，sso_head 随后经同指针读同字节；热路径
  加 syscall 换零增益安全。② 区域扫描 sizeofcmds 裸读——probe 刚内核读
  过同页（微秒级 TOCTOU 不成立）；已顺手收紧（回传），非缺陷修复。

## 111 轮（2026-11-01）：R6 读路径接线 + 主动体检第五轮（四路并行）——279 测全绿 +6

### R6 接线（代码）：异步重查链全落地（插入族仍按计划留 M4 窗口）

**RE 增量（110「直译合同已全册」的两处缺口，本轮定点反汇编补全）**：

- **x2 链定案**：lookup（0x32edaec）的 x2 **不可为 NULL**（`cbz x2 → 早退
  miss`）；consumer_main 中 x2 = `0x4bd8164([sp+0x408])` = `0x5720308(
  0x8a8b8([sp+0x408]), 0)`，而 [sp+0x408] = `0x571ce74(sp+0x410, x1)`
  ——**全局单例两跳，生命周期与进程等价，异步可复现**（非流内对象）。
  **x1（描述符槽）真值勘误（138 轮 RE 重派生）**：初版转写 `0xa3de0a70`
  = 转写事故（超镜像段表 16 倍——0xa530000 上界外，武装后 rd_abs 出野
  指针）。真值 = **0xA3DEA24**（__DATA 段内，BL 调用点 0x31a97f8
  adrp x1,0xa3de000+add 全量解码实证；consumer_main 内 3 调用点共用同
  槽，0xa3dea24 系 5 处调用点）。x2desc 描述符槽族语义校验：0x571ce74
  全镜像 ~400 调用点的 x1 常量全落 0xA2-0xA4 段内（槽区一致）。
- **key 格式定案**：key 构造 0x4a2b524(sysmsg) 的撤回分支（type==10000）
  = **第一个 optional string 字段原样拷贝**（[x20+8]→[+8] 链，非复合键）。
  但该字段是 sysmsg 对象的字段——异步侧无此对象。**解法：thunk 快照
  caller sp**（写点入口 sp = consumer_main 在 bl 处的 sp），配对窗口内
  内核读帧内 sp+0x3a0 的串对象 → 字节级深拷贝进记录——异步侧零键格式
  假设（键=newmsgid 十进制还是会话串，由真机 clkey= 证据定案）。
- **ABI 细节**：lookup/getter 是 non-trivial C++ 类的**内存返回**（sret
  x8）——C 侧以 >16B struct（big3_t）强制 sret（16B C struct 会被 clang
  排进 x0/x1 寄存器返回，与宿主 ABI 错位）；出参预置毒值哨兵
  0xAAAAAAAAAAAAAAAA；wrap=普通两参返回指针；命中位 wrap+0x278 bit0；
  msg_obj+0x6b0/{+0x6b8}=行集合 inner/ctl。

**机制面**：

- **HookRow 九字段直调表组**（clone_rd_lookup/_fs/_head + wrap/getter/
  x2single/x2desc/x2ctx/key_slot）：成组出现（缺一整行拒绝）、安装期
  lookup 双身份门（FUNCTION_STARTS 距离 8484 + 入口 16B 锚 memcmp）——
  失配只惰性（worker 不武装，clmiss 语义不变），不置失败位。
- **配对捕获扩展**：thunk 存 caller sp（x17 中转——sp 不可作 str 源）；
  配对成功（CAS 内）＝key 快照窗：kread 24B 串头 → sso_key_snapshot 解码
  （短串内联 flag=len<<1 / 长串 ptr+size，libc++ LE 布局）→ 记录深拷贝；
  svc（vtable 门验证）与 consumer 一并入记录。marker `clkey=/clkeylen=`。
- **worker 读路径**（clone_rd_run，fns 参数化 = 测试缝可注入 JIT 桩驱动
  生产代码）：svc 复验（vtable 门重走）→ key 串对象重建（≤22B 短串内联
  /长串进程内缓冲+MSB flag）→ x2 两跳 → lookup → wrap → 命中位 kread →
  getter → +0x6b0 inner 证据。marker `clhit=/clmissq=/clget=/clinner=`；
  进程级护栏 kCloneMaxLookups=32。**诚实边界**：getter 的 strong count
  由宿主 bump、worker 不做配对 release（错放比泄漏危险）——每事件泄漏
  一个引用，护栏上界化，插入轮收口；consumer 配对-执行间销毁的残余
  竞态在册（毫秒窗 + vtable 复验缓解）。
- **测试缝**：JIT 桩五件（x2s/x2c/lookup/wrap/getter——getter 用字面量
  槽回传 fake msg_obj）端到端驱动生产 clone_rd_run——sret 换址/五参直译
  /命中位/+0x6b0 任何 ABI 错位即刻红；行门负例（缺一/坏 hex/头锚长度/
  fs 缺失全拒）；key 快照合成帧端到端。

### 主动体检第五轮（四路并行：CLI 面/引擎面/runtime.m/UX 文档，第 5 次全找）

全部发现逐项人工复核后修复，分级入册：

- **runtime P1（蹦床重放源失控）**：补丁态下蹦床重放源 100% 信任行字节
  ——磁盘原 12B 已被入口补丁覆盖（原指令只在行里），[12..16) 从未被任何
  一侧校验 + 编码门漏寄存器间接跳转族（`br x0` = 0xD6 首字节可整行过门）
  ——runtime.json 在腾讯可写容器的威胁模型下 = 每次 parse 重放 4 条攻击
  者指令。修三面：①补丁态尾 4B 校验（entry_patch_matches：补丁形态 +
  [12..16) 与行 expected 逐字节比对，失配拒装+矛盾态留痕）；②可换址门
  增补 0xD4/0xD5/0xD6 首字节拒绝（BR/BLR/RET 及 PAC 变体+陷阱/系统空间；
  现役行零误拒）；③主/克隆两挂点同门。
- **CLI P1（dbkeys 多账号同名库撞键）**：dbs 字典裸 basename 键——账号
  B 的 message_0.db 撞上 A 的钥（盐不同 HMAC 必败）→ check 误报 RED +
  与 audit/recover（keyFor 有 secrets 回落）行为分裂。修：键位改
  "account/basename"（裸名回落兼容存量）+ check 换 keyFor 同口径。
- **UX P1（旧 OTA 数据遮蔽新随包数据）**：update-data 装进用户目录的
  catalog 搜索序优先于随包——brew upgrade 带来的 4.2.0 支持被 10 月旧
  快照永久压住且无提示，unsupportedBuild/doctor/versions 的指路全是
  locate（可能失败）而非一步的 update-data。修：Config 加载时遮蔽检测
  （用户级 vs 随包构建数比对，更旧即提示刷新）+ 三处指引全部 update-data
  前置。
- **UX P1（recover 零文档）**：README 加「撤回原文复原」章节（前置链
  brew sqlcipher→patch→capture→recover）；check 的 RED 分支与 recover
  的 FTS 报错补 capture 指引（此前是死胡同）。
- **引擎 P2（变体切换记账洞）**：变体切换还原块在恢复重签 catch 的 try
  范围外 + restoreTargets 抛错时其内部 summary 整体丢弃（wroteAnything
  恒假）→ 半还原态无自愈重签。修：块迁入 do{} + restoreTargets 增
  partialWrite 回调（相对路径保守记账后重抛）。
- **P2 批**：PrivacyGuard/UpdateGuard 的 root 委托链不可用态（ssh 无 GUI/
  登录窗口）如实失败（此前写+验同落 root 域互相印证 =「✓ 已写入」空转
  误报）；`--variant keeptip --only update` 在无 keeptip 条目构建必败——
  变体域不在 --only 作用域时跳过变体存在性校验。
- **P3 批（择要）**：journal 写前失败收口收敛为 isPreWriteFailure 单点
  （patch catalog 路径 + restore 扩面：PatchError 全族/EngineError 五类；
  Cocoa 错误不判写前——备份失败与中途写失败同型不可分，保守留 journal
  方向安全）；畸形 Mach-O 溢出 trap 族 8 点（MachImage/RecipeEngine×4/
  EntrySlot×4/Patcher——减法式比较/文件长夹取，与自家 L3⑤ 不变量一致）；
  Swift 侧 hook_off 解析换 strictHexVA（dropFirst(2) 对无前缀串静默截成
  错址——C 侧 110 轮已修 Swift 侧漏）；verify worker 坏 spec 从静默
  continue/未知 kind 当 strlen 改 exit(4)（契约对齐——假 mismatch 与
  误判 crash 双杀）；ParseOracle fixups 解析界收敛（fixlen 对文件长夹取
  + imports/page 表界）；restore 补写前备份（会写才备份，幂等重跑不白拷
  340MB）；--latest 负值夹 0（prefix/suffix precondition 崩溃）；runtime
  install 克隆挂点计划失败分报（此前与主 slot 输出自相矛盾+静默缺失）；
  doctor 处方 verify→patch（verify 不清 journal，PENDING 永不收敛）；
  --action 帮助文案（off=开防护的反直觉语义明示）；runtime install 的
  tip 手编指引改 `wxkeep runtime tip` 命令。
- **UX 文档批**：README 补 brew trust 前置/keeptip 覆盖例外（270152）/
  4.2.0 编号补正/runtime 地址表「随工具新版发布」主张修正/隔离条目数字
  与 zsbai 结论翻案同步/CI 描述更新；runtime status 补 abstract；克隆
  创建不可写文案给真实下一步；Makefile 移除个人机器路径默认 + release
  注释对齐源码-only 策略；merge_staging 备份保 3 轮换；根目录陈旧
  ./wxkeep 二进制清除。
- **裁定缓改（记录理由）**：①runtime install/remove 的 Cocoa 类写前失败
  （Backup.make）不收口 journal——与 Phase-2 中途写失败同型不可分，而
  doctor 对这两个 kind 的处方是幂等重跑（自愈），保守留 journal 方向
  安全；②journal 全局单槽多 app 覆写——doctor 有字节 gating/签名双兜底，
  盲区仅「字节完好+签名有效+事务语义未收口」窄态，按 app 分文件随
  多 app 事务模型再议；③无跨进程互斥（flock）——双开 CLI 是操作面小
  场景且可恢复，doctor 的 mixed 判定兜底。

## R7 插入族队列归属与克隆对象策略（2026-11-01，M4 前置 RE；269→279 测同轮基线）

> 目标：charter 风险 #2（消息 DB 插入的队列亲和）实证定案 + msg 对象
> 克隆策略首个证据面。方法：stubmap（1745 外部绑定）驱动的 GCD/pthread
> 调用全扫 + 插入链逐函数反汇编（工具 tools/r7_insert_queue.py）。

### 队列归属定案（风险 #2 收敛）

**插入链全族零 GCD、零 pthread_create**（AddMessageResource 0x33fd190
2788B / 写枢纽 0x3aeddb4 / 逐项处理 0x33f748c / 键值装配 0x3b1afc /
0x56f412c / 入库服务 0x34579d0 7544B / svrid 批量请求 0x3402f74 全扫，
对照组 consumer_main/撤回写点同样 NONE）：

- **业务层不创建线程、不依赖特定队列**——派发全部是 vtable/observer
  post：写枢纽 =「[this+8] 经 0x56f412c 取订阅者 → 订阅者 vtable[0x28]
  post(&task)」；任务对象 = C++ callable 包装（0x9df7c38 vtable 全是
  拷贝/析构样板，32B，同款 48B 形态见 0x3402f74）。
- **同一模式双实例互证**：0x34579d0（入库服务）先 `0x3402f74(service,
  &svrid数组, 1, &outvec)` 发「按 svrid 批量读」请求任务（同一写枢纽
  post），再循环 `0x34597c8(源, container, 0xa, sret)` 构造 msg 对象向量
  → `AddMessageResource(service=[this+8], x1=&vector)` 同步入库。
- **下游=W⁢CDB 层**（0x56xxxxx 区，开源线程模型：handle 池+锁串行化，
  无主队列亲和）——任意线程同步调用安全；并发 insert 由 handle 池排队。
- **对 worker 的判定**：wxkeep.clone 串行队列异步调插入链 = 安全方向
  ①不阻塞消息链（异步解耦已由 R1 架构保证）②不嵌套（不在宿主持锁栈
  内，WCDB 死锁面为零）③与宿主并发写由 handle 池串行化吸收。风险 #2
  从「未定案」降级为「静态证据支持安全 + 副本 E2E 实证待做」。

### 克隆对象策略（首个证据面）

- **msg 类构造器候选 = 0x34597c8(source, container, type=0xa, sret)**：
  sret 对象主 vtable = **0x9f24930**（0x9f24000 页 +0x930）；体 = 字段拷
  贝（[src+0x20]→[sret+0x20]）+ descriptor 表族（0x9f24fe8 起 9 槽）+
  `0x347cd3c`+`0x56fa6fc(…,0x20)`+`0x2f717e8(sret, src)`（内容摘要重建）
  +`0x56fa308`（中间对象析构）。**构造式克隆的骨架在位**——worker 已有
  source（getter 的 msg_obj）；container 语义（[入库服务 this+0x20] 解引
  用）与 0xa 类型常量的判别面 = 下轮定案项。
- **service 句柄同源**：AddMessageResource 的 this = 入库服务
  0x34579d0 的 `[this+8]` 成员 shared_ptr——与 consumer+0xb78 同构的
  「this 成员对象」形态（无全局捷径，与 110 轮定性一致）。
- M4 直调表数据行的候选字段组（下轮派生）：insert_off=0x33fd190、
  ctor_off=0x34597c8、svc 链（入库服务 this+8 的运行时获取——可经写点
  thunk 的 consumer→上游，或 0x34579d0 的 vtable 侧定位）。

### 诚实边界

队列归属的「任务是否最终交宿主私有 C++ 线程池执行」未逐 vtable 追到
底（订阅者实现层）——但该残余对克隆语义无影响（我们要的恰是「不阻塞
消息链」，无论任务在哪执行）；真机/副本 E2E（M4）仍是队列安全性的最
终实证面。0x34597c8 的 type=0xa 分支只覆盖文本消息——非文本克隆（图
片等）需独立分支勘察，M4 首发限定文本克隆。


## R8 M4 插入族合同定案与接线（2026-11-01，113 轮；279→281 测同轮基线）

> 目标：charter M4 前置——插入族直调表数据行派生 + 三缺口定案
> （container 语义 / 0xa 判别面 / svc 运行时获取）。方法：rel32 BL 全扫
> + dyld_info -fixups 权威 vtable 定位 + ctor/AMR/写枢纽全函数反汇编
> （工具 tools/r8_m4_contract.py）。

### R7 三缺口的定案与勘误

- **勘误 R7「AddMessageResource 的 this = 入库服务 [this+8]」**：
  `ldp x0, x26, [x0, #8]` 实读 = x0←[this+8]（只喂 0x347c898 的 sret
  构造）、x26←[this+0x10]（**AMR 的 this**）。且 0x34579d0 并非「入库
  服务」本体，而是**观察者任务的 execute**：类 `_84c4e89c`（Itanium
  vtable 0x9df8d20，混淆类名 `_84c4e89c`@0x88dfa4d，si_class），0x28B
  布局 {vtable@0, arg1@+8, publisher@+0x10, 槽@+0x18, arg2@+0x20}——
  构造点 = **订阅派发器 0x3416724**（new(0x28) 装 vtable → 写枢纽 post）。
  拷贝构造器 0x3457964（vtable 槽 f2）与取 subscriber 0x3457964 邻槽
  互证布局。
- **ctor 0x34597c8 合同定案（348B，全二进制唯一调用点=0x34579d0+0x118）**：
  `ctor(x0=源消息对象, x1=容器, w2=0xa→文本分支, sret=x8→32B)`。
  sret = {vtable@+0（=**0x9f24930**，msg 类——与 R7 主张一致）, 自引用
  槽@+8, ctl@+0x18}；文本分支先 `ldr x8,[x1,#0x20]; str x8,[x0,#0x20]`
  （容器 +0x20 盖进源对象 +0x20）再做内容重建（0x347cd3c→
  0x56fa6fc(…,0x20)→0x2f717e8→0x56fa308）。宿主 execute 体对 sret+0x18
  做非空判别（0x3457aec `cbz` 失败路径）——本侧双读门同款。
- **AMR 0x33fd190 合同定案（2788B，唯一调用点=0x34579d0+0x83c）**：
  `AMR(x0=publisher, x1=&16B pair{obj,ctl}, x2=&24B 零置 outvec)`。体内
  = new(0x20) 任务 {vtable **0x9df7c38**, svc, &pair, &outvec} → 写枢纽
  0x3aeddb4 post——**纯异步投递**（charter 风险 #2 的最终实证面：AMR 自身
  零 DB 触碰、零队列亲和，任意线程同步调用安全）。pair 的 strong count
  由 AMR 体内自行 bump（ldadd）。
- **写枢纽 0x3aeddb4 publisher 协议（268B 直译）**：`[publisher+8]` =
  订阅者持有者对象 S；`[S]`=S 的 vtable；虚调 vtable[0x10]（经
  0x56f412c 分派任务）。→ **publisher 认证谓词** = `[[svc+8]]` 与常量
  vtable 比对。
- **svc 运行时获取：静态不可达，定案为证据步**。publisher = 订阅期绑定
  （0x3416724 的 x0 ← 订阅发起者 0x3479fc4 的 [obj+0x38]；该链全 vtable/
  observer 到达——ctor/AMR/0x3416724/0x3479fc4 的 BL 调用者分别为
  1/1/1/0 处，0x34579d0 零 BL 调用者）。**结论：M4 走 clpub 证据步**——
  一次真机撤回的 r8pub bootlog 行（subvt_off/msgvt_off/msg10）即派生
  publisher 认证值（若 [读svc+8] 形态成立）或暴露真实获取路径。

### M4 接线（代码全落地）

- **行 schema**（RuntimeConfig.HookRow + runtime.m hook_row_parse，七
  字段成组 + pub_vt 可选）：clone_ins_ctor/ctor_fs/ctor_head、
  clone_ins_amr/amr_fs/amr_head、clone_ins_msg_vt、clone_ins_pub_vt
  （可选=认证门）。270135 首发携带：ctor=0x34597c8(fs 348)/
  amr=0x33fd190(fs 2788)/msg_vt=0x9f24930，**pub_vt 不带=探针-only**。
  pub_vt 单独在场而组不在场 = 整行拒绝（认证门不脱离组存在）。
- **安装期**：ctor/amr 双身份门（FUNCTION_STARTS 距离 + 入口 16B 锚，
  rd 表同强度——直调面两个入口都要门）全过才置 g_clone_ins_valid；
  失配 → 表不武装（探针惰性），不影响克隆挂点/rd 表。
- **worker 探针**（clone_rd_run 拿到 svc+msg_obj 后；纯内核读零宿主
  调用）：`[svc+8]→[[svc+8]]` 两跳可读 → clpub++ + bootlog r8pub 行
  （subvt_off/msgvt_off/msg10 切片偏移）；pub_vt 在位且命中 → 认证计数。
- **插入 ABI runner**（clone_ins_run；生产未接调用点——见诚实边界）：
  pair 对象位=显式入参（不猜）、pair/outvec **堆分配不释放**（AMR 体内把
  两缓冲地址原样存进异步任务——栈缓冲在任务执行期悬垂；kCloneMaxInserts
  封顶泄漏 ≤8×40B/进程，R6 getter「错放比泄漏危险」同政策）、护栏
  fetch_add 原子取号（check-then-add 的 TOCTOU 并发越帽修）；
  句柄门 → 护栏（kCloneMaxInserts=8 次/进程，attempts 计）→ ctor 三参
  直译（big4_t 32B 强制 x8 sret）→ sret 双读门（vtable==base+msg_vt 且
  ctl 指针形）→ AMR(publisher, &pair{sret_obj,sret_ctl}, &outvec24)。
  marker：clpub=/clins=（CLI runtime status 与 clone status 双面）。
- **测试面（281 全绿）**：行组门全/缺/坏 hex/坏头锚/pub_vt 三态；
  JIT 桩 ABI 端到端（ctor 双字面量桩写 sret + amr 堆计数器桩）正路径
  /vtable 失配/ctl 空/零句柄四态 + 护栏恰 8 次封顶；探针命中/失配/
  链断三态。

### 诚实边界（R9 待办）

1. **publisher 认证值未定**——270135 行不带 pub_vt，插入调用生产侧恒
   惰性（clins= 0 直到认证值派生并入行）。
2. **容器（ctor x1）合同未定案**——宿主流的容器 = [[[观察者任务+0x20]]]
   （订阅侧 pair 的首成员再解引），其获取链与 0x3456d00 大处理函数
   （ctor 产物→AMR pair 的装配段，≈0x6D8B）未解码；R8 的 clone_ins_run
   以显式参数承接，生产调用点在「认证值+容器合同」双落地后接线。
3. **AMR pair 语义**——宿主流 AMR 的 pair 来自订阅侧 wrapper（0x3456d00
   产物）而非 ctor sret；clone_ins_run 的 pair 对象位=**显式入参**
   （pair_obj，ctl 用 ctor sret 的 +0x18——与产物生命周期同源），零句柄
   守卫在 ctor/AMR 之前；对象位的真实来源（克隆产物直投 vs wrapper 链）
   随容器合同定案，实际克隆效果（新行 vs 原行更新）由副本 E2E 裁决——
   AMR 体首读 [pair.obj] 与 [pair.obj+0x10]（懒初始化门），形态不合走
   日志门路径，不放大为崩溃（JIT 桩 amr 已把 pair 内容落堆断言——
   {pair_obj, sret_ctl} 合同测试锁定）。
4. **msg_vt/pub_vt 的常量权威性**——0x9f24930 不是 vtable 符号猜测：ctor
   0x34597c8 体内 `adrp+add(0x920)+add(0x10)` 把该精确值写进 sret+0，
   即 msg 对象 +0 的运行时值由构造器本体钉死（svc_vt 0x9deeb48 同理：
   setter 0x3199f78 内联写入）。pub_vt 则完全经验化——clpub 探针打印的
   subvt_off 即实测值，无 address-point 假设。


## R9 容器合同与源变异合同（2026-11-01，114 轮；282 测同轮基线）

> 目标：R8 诚实边界②③——容器（ctor x1）语义与 AMR pair 来源的静态
> 判读 + 可达性裁决。方法：订阅类反查（vtable 槽/BL 双零 → 函数指针
> 捕获链 0x346dd24）→ 转道 msg 类构造点全扫（adrp+add **累加链**扫描，
> 双 add 形态教训入册）。

### 静态判决

- **订阅发起者 0x3479fc4 的类不可静态定**：零 fixup 槽、零 BL 调用者、
  零 vtable 槽——被 0x346dd24（订阅 API 层，捕获 callable）当**函数
  指针**取址。订阅链每深一层都是新的捕获层（0x346dd24 自身把
  0x3479fc4 装进 lambda），纯静态追到订阅对象实例=不可达。** publisher
  认证值与容器候选的最终裁决权移交真机 r9pub 证据**（见探针-2）。
- **msg 类布局（默认构造器 0x56f99d8，72B）**：全对象=基类
  （vt **0x9f23fa8**）@+0 + **msg 接口子对象 @+0xf0**（vt 地址点
  0x9f24940 写入 [obj+0xf0]）；[+0xd8]=self+0xe0（自引用节点）、
  [+0xf8]=自环链表头、[+0x108]=0。getter 返回的 msg_obj=接口子对象
  指针（R6 的 +0x6b0/+0x6b8 证据字在该坐标系内依然自洽——以子对象
  为基址）。msg 类构造点全二进制 388 函数（adrp+add 链到 0x9f24930），
  =全库通用消息类，非撤回专用。
- **clone ctor 源变异合同（重大）**：0x34597c8 的文本分支在内容重建前
  执行 `[source+0x20] ← [container+0x20]`——**写的是 x0（源对象）
  本体**。宿主流的 source=svrid 批量读出的 DB 临时对象（可自由变异）；
  worker 的 lookup/getter 对象=**活体原消息**（getter 已 bump strong
  count 的共享对象）。直喂 = 变异用户原件的 +0x20 字段。**M4 激活的
  安全前置由此新增：克隆源必须是临时副本**（类拷贝构造，或同步 svrid
  重读取新临时对象）——charter 风险表新增 #7。
- **R8 勘误**：0x3456d00 实为 **332B 包装器**（非 ≈0x6D8B——那是到下
  一函数的距离误读）；体=毒值初始化栈缓冲 + 委托 0x3456e4c/0x56d02fc/
  0x56d8730/0x3456f1c。「0x3456d00 处理链未解码」的体量恐惧解除，
  但 AMR pair 的装配点在其下游，仍属订阅侧运行时对象。
- **工具坑（第二轮）**：adrp+add 扫描在首个 add 处 break 会漏
  **双 add 链**（adrp→add #0x920→add #0x10——page+imm12 中间值≠目标）。
  修正=累加 add 链（≤3 条、寄存器一致）再判目标。R8 的「msg vtable
  构造点唯一」结论随本修正作废（实为 388 处）。

### 探针-2（代码落地，114 轮）

clone_ins_probe 扩展（纯内核读，零宿主调用）：在 r8pub 行之后追加
**r9pub 行**——容器候选链三跳 `c78=[sub+0x78] → cnt=[c78] →
cnt20=[cnt+0x20]`（sub=[svc+8]；若与订阅发起者同类则该链即宿主流的
container 生成路径）+ `msg20=[msg_obj+0x20]`（原消息上下文现值——
与 cnt20 对比的语义锚：**两者相等则 ctor 的源变异无实际效果**，M4
可降级为低风险）。三跳全读才计 g_clone_cnt_caps（counts 缝第 5 参，
测试断言面）。一次真机撤回的 r8pub+r9pub 两行 = 认证值（subvt_off）、
msgvt 实测（address-point 裁决）、容器候选（cnt/cnt20）、源变异风险
评级（cnt20 vs msg20）四项裁决数据。

### 诚实边界（M4 激活清单，更新）

1. publisher 认证值——r8pub subvt_off 派生（真机）。
2. 容器合同——r9pub cnt/cnt20 判读（真机）：链通 → 从 svc 派生；
   链断 → 容器=订阅对象内部态，插入需另寻源（后备：SVR-ID 同步重读
   路径对位，独立 RE 轮）。
3. **克隆源安全化（新增，风险#7）**——ctor 变异 source+0x20；激活前
   必须落「临时源」机制（拷贝构造或同步重读），禁止直喂活体。
4. AMR pair 语义——副本 E2E 裁决（R8 ③不变）。


## R10 execute 数据流定案与 M4 组装图修正（2026-11-01，115 轮；282 测同轮基线）

> 目标：钉死观察者任务 execute 的逐元素数据流（ctor sret 去向 /
> 0x340a008 角色 / AMR pair 来源）——决定「ctor+AMR」组装假设是否成立。
> 方法：0x3457ac8..0x3458214 逐寄存器精读 + 0x340a008 全函数解码。

### 判决（三方互证）

- **AMR pair = {[subThis+0x78], [subThis+0x80]}**（0x345818c-0x345820c：
  ldp 装载 → B 引用计数 bump → 写回 task+0x18 槽 → 重读装配）。R8/R9
  期间的「0x40B 捕获对象」读法作废——那个对象在此被 release（x21 路径）。
  pair 就是订阅对象自身的句柄对（A=句柄/B=ctl）。
- **container（ctor x1）= [A]**——与 pair.obj 同源（0x3457ad4-0x3457adc
  与 0x3458190 读的是同一 16B 的首成员）。R9 的 r9pub cnt 字段=本值，
  探针链保真。
- **publisher = [subThis+0x38]**（task+0x10 ← 订阅发起者 +0x38 成员；
  写枢纽只消费 [x0+8]——AMR x0 的形状要求 = [x0+8]=订阅持有者）。
- **同步内联派发实锤**：0x34581a8 把装载结果写回 0x3416724 帧的栈槽
  （task+0x18/+0x20 指向的调用方栈）——异步派发下该写回=内存破坏，
  宿主不可能这么发。整链（订阅发起者→派发器→写枢纽→execute）单栈同步。
  R7「零 GCD/零 pthread」与此互证；AMR 内部的 second post 是独立面
  （charter 风险#2 结论不变）。
- **0x340a008 = 静态字符串 std::string 构造器**（208B：x0/x1 不读，
  sret 出串，串体=0xa3ef0fe0 惰性去混淆常量）——中间段=构建查询描述符
  （静态表名+elem 字段+订阅键配置 [task+8]+0x18 → 0x34355d0），不是
  消息构建器。ctor 的 32B sret head → 0x3456d00 的 x2（&sp+0xa0），
  不进 AMR。
- **ctor 对 source 的全部访问 = [source+0x20] 一写**（0x34597c8 全函数
  复核：x0 只在 0x3459818 出现一次）。最小调用链（ctor+AMR，不含
  0x3456d00/0x340a008）中无其它 source 消费者 → **风险#7 的源安全化
  简化为浅堆拷贝**：调用前把原消息对象首 0x40B 拷进堆缓冲、以拷贝为
  source——零新增 RE（原定案「需类拷贝构造器」降级）。

### 修正后的 M4 最小组装图（待 r9pub 真机裁决）

```
sub = [read_svc + 8]                     ; r8pub: subvt_off=认证值候选
publisher = [sub + 0x38]                 ; r9pub: pub38（形状=[x+8]=sub）
pair     = {[sub+0x78], [sub+0x80]}      ; r9pub: c78/b80
container = [pair.A]                     ; r9pub: cnt
源拷贝    = heap_copy(原消息对象, 0x40)  ; 风险#7 隔离
ctor(源拷贝, container, 0xa, sret32)     ; 双读门（R8）
AMR(publisher, &pair, &outvec24)         ; 护栏 8 次/进程
```
前提：[read_svc+8] 与订阅对象同类（r9pub 字段形状裁决）；pair/容器
语义的最终裁决权在副本 E2E（AMR 体内首读 [pair.obj]/[+0x10]——若
pair.obj=句柄节点而非消息对象，AMR 语义=「经句柄投递」而非「投递该
对象」，届时组装图再修正）。

### 诚实边界

「AMR 经句柄投递」vs「投递 pair.obj 本体」未定案——决定克隆内容如何
进入存储，是 E2E 前最后一个语义问号。0x3456d00 全链（查询描述符→
holder 交付）仍是宿主逐元素交付的正文，M4 不复用它。


## R11 parse 锚定换链（2026-11-01，116 轮；284 测基线）

> 实弹判决：写点缝死 → 配对架构换锚 parse 入口。本节取代 R4-R6 的
> 「write-point thunk + 帧内 key 快照」设计（设计保留、代码在位，但
> 270135 实弹零触发——其它构建或其它消息流不排除，故不删）。

### 链路（v2）

```
parse 入口（主钩子）:
  args[0]→g_clone_parse_consumer、args[1]→g_clone_parse_obj（纯寄存器快照）
  clone_capture: newmsgid/fromusr 提取 + consumer/obj 入事件 → 串行队列
worker（clone_parse_run，宿主调用合法面）:
  ①svc: [cand+0xb78]→[svc]==base+clone_svc_vtable（否 = px0 vtable-miss 行）
  ②obj: [obj] 非零可读（存活竞态如实暴露——死即 clmissq）
  ③key: keyctor0x4a2b524(sret 24B 串对象, x0=obj)——行身份门（fs 640+锚）
    → sso_key_snapshot → px0 行（keylen+12B 前缀=键格式最终定案面）
  ④tail: clone_rd_run_core（x2 链→lookup→wrap→getter→inner）→ M4 探针
```

### 诚实边界

①args[0] 是否=consumer this 未证——px0 行的 vtable 门即裁决（第一轮
  实弹见分晓）；②obj 在 worker 时点的存活竞态（parse 返回后上游可能
  释放）——门②如实暴露，死则考虑浅拷贝 v2；③key 格式（svrid 十进制
  vs 会话串）由 px0 行 + lookup 命中与否联合定案；④写点版全保留
  （其它构建/其它流的可能锚）。

> **141 轮修正（140 续③ 真机崩溃事故闭环）**：②③步的 keyctor 直调
> **已移除**——worker 在 parse 返回后对 msg 的宿主直调是结构性 UAF 面
>（模块成员门拦不住「头未动、字符串字段被复用」形态，真机 SIGSEGV
> 实证）。现行合同：
> - ②obj：仅内核读（svc 扫描发现/msg 基址还原），零宿主直调；
> - ③key：**唯一来源 = R15/R16 lu 快照**（g_lu_keyptr 的 24B 头，纯
>   内核读；R16 实弹 key="458457…" 活体）——失败 = `px0 … key=<miss>
>   lu_keyptr=… lu_kflag=…` 证据行 + clmissq，不再有任何回退直调；
> - 行侧 keyctor 三件套仍按「在场必须完整」解析（数据合同不变），生产
>   零消费；`g_clone_rd_keyctor_valid` 全局与安装期身份门随消费方移除
>   （evt worker 武装条件与字节路径对齐为 rd_valid 单门）。
> - svc 双视图统一：`svc_vt_matches()` 收口**全部七处**门/发现点（lu/
>   cm/cand/scan×2/clone_rd_run 复验+consumer 回落/clone_rd_run_core
>   第五门）——第二接口视图 Δ=**0x16a0**（0x9deeb48−0x9ded4a8 实测；
>   110/121 轮「−0xa0」为算术勘误，按 0xa0 比对永不命中即 svc=<miss>
>   直接根因；140 续四处修复曾漏 core 第五门，141 全扫补齐）。
> - **装面版本门**：dylib 自标识串 `WXKEEP_DYLIB_VERSION=<semver>`
>   （runtime.m wxkeep_dylib_version_tag）——`runtime install` 装前扫
>   描比对 CLI 版本（缺串/错版拒装），`runtime status` 披露在役版本，
>   `runtime clone on` 对旧件（≤140 续③，keyctor 在链）告警重装先行。
>   138 轮「brew 0.2.17=pre-136 dylib」错位教训的装机面收口。
> - 回归锁：cloneParseChainEndToEnd（lu 主/第二视图+键 miss+keyctor
>   观察桩零调用锁）+ cloneRdWorkerMarshalingEndToEnd r2v（core 双视图）
>   + dylibVersionTag 契约锁/扫描器；mutation M23 重定向为
>   svc_vt_matches 第二视图臂。

## R18 计数签名仪器 + 合成触发边界（2026-11-15，137 轮方案 v2）

> 第一性原理拆解（用户窗口三项的依赖分析）：真实撤回事件的唯一不可合成
> 产出 = **渲染层肉眼结果**（机读代理 = 产品面计数）。仪器校准与 M4 采样
> 面随同一事件自动落账——`wxkeep runtime calibrate` 把「N 场 ad-hoc drive」
> 压缩成一条命令。

### 仪器（已落地）

`runtime calibrate [--window N] [--json] [--label]`：快照 → 开窗 → 快照 →
面别判读。三面别（`RuntimeCommand.calibrationCounters`）：

- **product**：zero=保留动作、fires=tip 改写——用户可见结果的机读代理；
- **boundary**：selfskip 自发放行（边界确认，单独成面——不构成产品证明）；
- **instrument**：clone/clmiss/clrow/clpair/clsvc/clkey/clhit/clmissq/
  clget/clinner/clpub/clpubm/clins/clsvc2/cldrop/clgap——克隆证据链。
  clpub>0 = M4 认证采样可行（bootlog r8pub 行携带 subvt/msgvt）；
  clins>0 = 插入调用已激活（pub_vt 认证门通过）。

判读 summary 六态：`product+instrument / product-only / instrument-only /
selfskip-only / no-event / reset`（153 轮 lane① F4 勘误：此前误写「七态」，
实现与测试锁均只有这 6 个取值）。机读 JSON（--json）= before/after/delta
全量 + summary + product_proven/instrument_sampled/marker_reset——证据族
管道入口。**退出码合同（153 轮 lane① F5）**：0 = 校准完成；**2 = reset
（窗口内微信重启、计数不可比——JSON 仍完整打印，消费方按退出码或
marker_reset 字段重跑）**。回归锁：RuntimeCalibrateTests 8 例。

### 合成触发边界（如实登记——137 轮修正）

**hook 门可合成**：selfskip 判发 = XML 内容字节 needle（`kSelfNeedle`
"你撤回"，runtime.m:2415），非身份/密码学检查——合成 XML 换 needle 即
可过门（L7 语料在库）。

**事件注入点不可合成（当前）**：parse 直驱注入要求构造 args——x0 语义
= R11 诚实边界①（未证），假对象入 parse 体即崩（用户在役微信）。
**解锁条件 = R11① 类裁决**（141 轮改口径：args[0]=consumer 原假设
117 轮已证伪；现行裁决面 = px0 行 `src=` 发现路径 + lu 锚证据——R15/R16
的 lu thunk（lookup 0x32edaec 直挂）已在役，`lu_seq`/`lu_svc` 即活体
锚信号）：x0 合同定案后，parse 直驱可成为一等合成事件源（自 skip 合成
+ phantom 语料 = 零 DB 污染的全链触发器）。

**原料常驻事实**：session 对象图（consumer/publisher/订阅对）由日常收
消息持续再生产（R8/R10 合同：publisher=订阅期绑定）——真实撤回事件只是
触发器；**真实会话是常驻资源**。这就是「N 场窗口 → 1 场冒烟」的机械
依据：一次真实事件双用（产品面证明 + 仪器面采样/真值锚点）。

### 校准矩阵（真值锚 = R15-R17 台账）

| 面 | 真实事件签名（R15-R17 实弹） | 合成驱动预期 | 判读 |
|---|---|---|---|
| fires/zero | 每他撤恰 +1（98 轮 zero=3/tip fires=3） | parse 注入后同形 | 链路等价证明 |
| selfskip | 自撤 +1、他撤不动 | needle 合成后 +0 | 门语义锁定 |
| lu_seq/clmissq | R16：每撤回恰 1；R12：clmissq=2 | 同上 | 深链等价 |
| clpub | 每他撤 +1（订阅在位时） | 同上 | M4 采样可行性 |
| clins | 0（pub_vt 未派生） | 同 | 认证门状态 |

差异即诊断信号 → 降级路径 = 原「副本 E2E」（干净环境隔离变量）。
