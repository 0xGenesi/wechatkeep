import Foundation

/// runtime.json 的管理段：hooks 地址表（dylib 侧解析见 runtime.m 的
/// hook_row_parse——两侧行 schema 必须一致）。
///
/// 外部表是新构建 day-0 支持的数据通道：研究产出新构建的 hook 行后，
/// 更新 `knownHooks` 并随**工具新版**发布（135 轮体检 P3 更正：update-data
/// 分发的四件套 = config/signatures/manifest/manifest.sig，**不含 hooks**
/// ——hooks 表编译进 CLI，`brew upgrade` 后跑 `wxkeep runtime hooks`
/// 刷新即可，dylib 不必重装）。dylib 侧规则：runtime.json 有合法 hooks
/// 行则只用外部表，否则回落编译期内置表。
enum RuntimeConfig {
    struct HookRow: Codable, Equatable {
        /// 诊断标注（构建号）
        let build: String
        /// wechat.dylib 对应切片的 LC_UUID（身份门，标准连字符小写形）
        let uuid: String
        /// "x86_64" | "arm64"
        let arch: String
        /// hook 目标在切片内的 VM 偏移（0x 前缀 hex 字符串）
        let hook_off: String
        /// 消息结构在第几个整型参数（x64: 1=rsi / arm64: 1=x1）
        let msg_arg: Int
        /// 撤回 XML SSO 字段在消息结构内的偏移
        let xml_sso_off: Int
        /// 入口原像 hex（x64 12B / arm64 16B，防漂移门）
        let expected: String
        /// 函数级身份门①（可选，77 续）：目标函数起点到 LC_FUNCTION_STARTS
        /// 下一函数起点的距离（派生期布局指纹）。旧行不带 → 门不启用
        /// （向后兼容）；带则 dylib 安装期与镜像元数据比对，不符拒装——
        /// 序言门对「同序言不同函数」无分辨力（10-03 自更新实证）。
        var func_size: Int? = nil
        /// 函数级身份门②（可选）：锚点在切片内的 VM 偏移（与 hook_off 同基准，
        /// 0x 前缀 hex）。与 anchor_bytes 成对出现，缺一整行拒绝。
        var anchor_va: String? = nil
        /// 锚点期望字节 hex（≤64B；建议取目标函数体内 distinctive 指令序列
        /// 或其引用的常量——重编译几乎必动的位置）。
        var anchor_bytes: String? = nil

        /// V3-M2 克隆第二挂点（可选，arm64；105 轮缝位定案 seam B）：
        /// 撤回写点（0x4cd5e8c 族=消息对象原地改写执行体）的入口 VM 偏移。
        /// 与主 hook 同点武装第二 SLOT——写点入参=消息对象 shared_ptr 向量，
        /// content @+0x7e 写前可读（克隆捕获零服务依赖）。
        var clone_hook_off: String? = nil
        /// 写点入口原像 hex（12B；防漂移门语义同 expected）
        var clone_expected: String? = nil
        /// 写点函数级身份门（LC_FUNCTION_STARTS 距离；可选，语义同 func_size）
        var clone_func_size: Int? = nil
        /// R6 证据步（110 轮）：consumer 成员服务对象（this+0xb78 pointee）的
        /// vtable 切片偏移（hex，0x9deeb48@270135）——克隆 hook 体内核读比对，
        /// 命中计数 clsvc= 是「x19=consumer this」运行时假设的真机证据位。
        var clone_svc_vtable: String? = nil

        /// R6 读路径直调表（111 轮，九字段成组——任一在场则 dylib 侧要求
        /// 全组完整否则整行拒绝）：异步工作函数按 msgid 重查消息对象的
        /// 宿主函数组。合同与派生值见 RUNTIME-DESIGN 111 节（270135 arm64
        /// 定点反汇编）：lookup=0x32edaec（sret 五参）、wrap=0x309ac50、
        /// getter=0x102b740、x2 全局单例链 0x571ce74/?/0x5720308、
        /// key 串对象在 consumer_main 帧的 sp 偏移 0x3a0。
        /// x2desc：138 轮 RE 重派生真值 = **0xa3dea24**（__DATA 描述符槽，
        /// BL 调用点 0x31a97f8 adrp/add 全量解码实证）。初版行值
        /// 0xa3de0a70 = 转写事故（超镜像 16 倍——136 轮范围门曾将其拦截
        /// 为表惰性，live 行已修）；tools/derive_rd_heads.py 的「超图即拒」
        /// 派生侧前置门保留为防再犯。
        var clone_rd_lookup: String? = nil
        /// lookup 的函数级身份门①（LC_FUNCTION_STARTS 距离，8484@270135）
        var clone_rd_lookup_fs: Int? = nil
        /// lookup 的函数级身份门②（入口 16B 原像锚 hex）
        var clone_rd_lookup_head: String? = nil
        var clone_rd_wrap: String? = nil
        var clone_rd_getter: String? = nil
        var clone_rd_x2single: String? = nil
        var clone_rd_x2desc: String? = nil
        var clone_rd_x2ctx: String? = nil
        var clone_rd_key_slot: String? = nil
        /// 136 轮可选头锚（wrap/getter/x2single/x2ctx 各 16B 原像，行带才
        /// 启用对应门）：纯直调目标活读恒原像，锚=身份比对专用、非蹦床重放
        /// 源——不套可换址门（wrap 起点 sub-sp 家族形态合法）。x2desc 数据
        /// 槽锚不适用（运行期内容≠文件字节），由 dylib 侧武装期范围门覆盖
        ///（270135 行 x2desc=0xa3de0a70 超图 16 倍实弹定案，见
        /// tools/derive_rd_heads.py 与 RUNTIME-DESIGN）。
        var clone_rd_wrap_head: String? = nil
        var clone_rd_getter_head: String? = nil
        var clone_rd_x2single_head: String? = nil
        var clone_rd_x2ctx_head: String? = nil
        /// R11 parse 锚定加订（可选三件套；在场必须 rd 组完整否则整行拒绝）：
        /// key 构造 0x4a2b524（sret 24B 串对象, x0=parse msg 对象——实弹
        /// 判决写点缝死后的换锚，RUNTIME-DESIGN R11/116 轮）。
        var clone_rd_keyctor: String? = nil
        /// keyctor 函数级身份门①（LC_FUNCTION_STARTS 距离，640@270135）
        var clone_rd_keyctor_fs: Int? = nil
        /// keyctor 函数级身份门②（入口 16B 原像锚 hex）
        var clone_rd_keyctor_head: String? = nil

        /// M4 插入直调表（113 轮 R8 RE 定案，RUNTIME-DESIGN R8 节合同；
        /// 七字段成组——任一在场则 dylib 侧要求全组完整否则整行拒绝）：
        /// ctor=0x34597c8（x0=源消息对象、x1=容器、w2=0xa 文本分支、
        /// sret 32B{vtable=clone_ins_msg_vt@+0, 自引用槽@+8, ctl@+0x18——
        /// 宿主 execute 体对 +0x18 做非空判别）；amr=0x33fd190（x0=publisher、
        /// x1=&16B pair{obj,ctl}、x2=&24B 零置 outvec——体内=32B 任务包装
        /// vtable 0x9df7c38→写枢纽 post，纯异步投递，任意线程同步调用安全）。
        var clone_ins_ctor: String? = nil
        /// ctor 函数级身份门①（LC_FUNCTION_STARTS 距离，348@270135）
        var clone_ins_ctor_fs: Int? = nil
        /// ctor 函数级身份门②（入口 16B 原像锚 hex）
        var clone_ins_ctor_head: String? = nil
        var clone_ins_amr: String? = nil
        /// amr 函数级身份门①（距离，2788@270135）
        var clone_ins_amr_fs: Int? = nil
        /// amr 函数级身份门②（入口 16B 原像锚 hex）
        var clone_ins_amr_head: String? = nil
        /// msg 类 vtable 切片偏移（0x9f24930@270135）——ctor sret 产物与
        /// getter 消息对象共用的类身份门。
        var clone_ins_msg_vt: String? = nil
        /// publisher 认证门（可选）：写枢纽协议位 [[读svc+8]] 的 vtable 切片
        /// 偏移。R8 定案 publisher=订阅期绑定（静态对象图不可达）→ 270135
        /// 不带此字段 = 探针-only 模式（clpub 证据位采集，插入调用恒惰性）；
        /// clpub 证据派生出该值后带上即激活插入调用。
        var clone_ins_pub_vt: String? = nil
        /// R14 第三 SLOT（consumer_main 直挂，可选对；缺一整行拒绝）：
        /// 入口 x0=consumer/x1=msg 同点全活——R6 读路径对的唯一同点来源。
        var clone_cm_hook_off: String? = nil
        /// consumer_main 入口原像 hex（16B，可重定位门）
        var clone_cm_expected: String? = nil

        /// 显式 CodingKeys：case 名与属性一致（本结构属性已是 snake_case，
        /// 恰为 dylib 侧 wire 键），列出即把 wire 键名钉死——未来新增字段
        /// 若忘登记，Decodable 合成直接编译失败（防御位而非装饰；68 轮
        /// verify_variants「合成键漂移静默失效」同坑的编译期解）。
        private enum CodingKeys: String, CodingKey {
            case build, uuid, arch, hook_off, msg_arg, xml_sso_off, expected
            case func_size, anchor_va, anchor_bytes
            case clone_hook_off, clone_expected, clone_func_size
            case clone_svc_vtable
            case clone_rd_lookup, clone_rd_lookup_fs, clone_rd_lookup_head
            case clone_rd_wrap, clone_rd_getter, clone_rd_x2single
            case clone_rd_x2desc, clone_rd_x2ctx, clone_rd_key_slot
            case clone_rd_wrap_head, clone_rd_getter_head
            case clone_rd_x2single_head, clone_rd_x2ctx_head
            case clone_rd_keyctor, clone_rd_keyctor_fs, clone_rd_keyctor_head
            case clone_ins_ctor, clone_ins_ctor_fs, clone_ins_ctor_head
            case clone_ins_amr, clone_ins_amr_fs, clone_ins_amr_head
            case clone_ins_msg_vt, clone_ins_pub_vt
            case clone_cm_hook_off, clone_cm_expected
        }
    }

    /// 编译期已知行（与 runtime.m 内置表同源——改任一侧必须同步另一侧）。
    /// 4.1.15 全家族 x86_64：hook 点 = **parse 入口直挂**（㉒ 实弹定案：
    /// rsi = sysmsg XML 裸 SSO；wrapper+0x130 静态推定已被真实撤回证伪）。
    /// 行由 tools/derive_runtime_hooks.py 从官方 DMG 派生（守卫
    /// 位点→FUNCTION_STARTS→parse 入口；arm64 行 = catalog arm64 revoke 位点
    /// 所在函数起点），x64 序言门 554889E54157415641554154、arm64 序言门
    /// F85FBCA9F65701A9F44F02A9FD7B03A9 全过。270090/94/97 六行为 2026-09-19
    /// CDN 归档补齐（同款拓扑 + 序言门，与 ㉒ parse 直挂口径一致）；270084-89
    /// 十行为同日一致性轮发现的家族前段（4.1.15.4-.9，.7 从未发布）；270101/
    /// 102 于 2026-10-20 补齐、270131-135 于 10-14/10-17 派生——地址表达
    /// 68 行 = 4.1.15 全家族（除从未发布的 270087/270092）+ 270131-135
    /// + 4.2.0 线 270340-270389（11/02 补齐 340-351，11/07 补 352，
    /// 139 轮补 353+385-389，143 轮补 390）
    /// × 双架构（55 构建 × 2 = 110 行，153 轮现量——270605 于 149 轮补齐，
    /// 4.2.1 线 270641-645/270688-690 八构建于 150 轮补齐，270691 于 151 轮
    /// 补齐，270692 于 153 轮补齐；4.2.2 线 270851/270852 于 153 轮 day-0
    /// ——gen5 几何跨营销线恒等）。
    ///
    /// funcSize 覆盖率（77 续②补 16 行、⑫ zsbai 回填 6 行，2026-10-26/27；
    /// 135 轮补 270352 双架构 2 行；139 轮补 270353+270385-389 双架构
    /// 10 行——x64=derive_runtime_hooks（guard→FUNCTION_STARTS→parse，
    /// 序言家族门全过；270389 fs 5184=变代）、arm64=revoke−0x270 家族
    /// 几何+序言门+FUNCTION_STARTS 双验证（270389=revoke−0x278、fs 4452
    /// 与 gen4 +0x28 平移同代））：
    /// 12 构建 × 双架构 = 24 行已带函数级身份门字段（270094/097/099——
    /// zsbai 三件 dmg 切片；270100/101/102/131-135——本地 pristine 切片在
    /// var/ab + var/wxarm）。派生经三重校验（hook_off 必为
    /// LC_FUNCTION_STARTS 起点、切片 LC_UUID 与行全同、距离 = 到下一函数
    /// 起点），家族值恒定 x64=5216 / arm64=4380（parse 家族函数跨构建尺寸
    /// 稳定的旁证）。余 11 构建（270084-093/095-096/098）为**永久缺口**：
    /// 官方 CDN 直链全量 404（77 续⑫ probe 定案）、zsbai 仅 .14/.17/.19/.20
    /// 在档——不带 funcSize = 门未启用，行为同 77 轮前（向后兼容设计）。
    /// 已知实害案例：270100 arm64 行对 10-03 自更新世代
    /// 失效且有害（同 UUID 新字节「同序言不同函数」）——funcSize 门使该
    /// 场景从「破坏消息渲染」降级为「拒装 + kStFuncMismatch 可诊断」。
    static let knownHooks: [HookRow] = [
        HookRow(build: "270084", uuid: "94cd7862-7e56-3a22-a4b2-e75c45d2a9b4",
                arch: "x86_64", hook_off: "0x5368c60", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154"),
        HookRow(build: "270085", uuid: "5d9c751b-5837-3de0-838b-0f930dbf96ff",
                arch: "x86_64", hook_off: "0x536efd0", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154"),
        HookRow(build: "270086", uuid: "85cef051-50e4-3811-a66c-1e0082b106e3",
                arch: "x86_64", hook_off: "0x5370000", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154"),
        HookRow(build: "270088", uuid: "12960899-15f9-33e6-b425-e942dac51905",
                arch: "x86_64", hook_off: "0x53705f0", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154"),
        HookRow(build: "270089", uuid: "eb8ca404-c44e-3eff-9cc5-34c3a0fa762b",
                arch: "x86_64", hook_off: "0x5372080", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154"),
        HookRow(build: "270090", uuid: "7cb8d056-ca85-3a26-9da5-0b3e45578559",
                arch: "x86_64", hook_off: "0x5374b80", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154"),
        HookRow(build: "270091", uuid: "259ae4b6-eca0-3685-8542-6a33807e1d1f",
                arch: "x86_64", hook_off: "0x5376320", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154"),
        HookRow(build: "270093", uuid: "2db576af-bb0e-3f47-a769-e522096ab8e3",
                arch: "x86_64", hook_off: "0x5378a10", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154"),
        HookRow(build: "270094", uuid: "d245ce13-a7eb-3f6b-98d9-9f820ba32518",
                arch: "x86_64", hook_off: "0x5378bc0", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270095", uuid: "4c586e00-1d9d-30dc-bd8f-5df4f1d8bebb",
                arch: "x86_64", hook_off: "0x537d2c0", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154"),
        HookRow(build: "270096", uuid: "46fe99c2-6fe3-34a5-a7de-6d3560d769e7",
                arch: "x86_64", hook_off: "0x537d2a0", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154"),
        HookRow(build: "270097", uuid: "c8c1dd52-27bb-39a3-912d-b0909ae3a198",
                arch: "x86_64", hook_off: "0x537d2b0", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270098", uuid: "3e57bc84-fe65-31c3-9d4f-c25237932211",
                arch: "x86_64", hook_off: "0x537dad0", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154"),
        HookRow(build: "270099", uuid: "97e21436-abda-3b79-bec0-ef2653c6b423",
                arch: "x86_64", hook_off: "0x537db40", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270100", uuid: "23350838-734b-3df6-a4ff-93cf2dd8c704",
                arch: "x86_64", hook_off: "0x537dcd0", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        // 270101/270102（4.1.15.21/.22，2026-10-20 补齐轮）：此前「无 dmg
        // 工件可派生」是 stale 结论——当日定点复核 CDN 两构建均在档（206；
        // 9-21 的「.21-.25 全 404」探测记录有误或其后上档）。x64 行照常
        // guard→parse 派生，序言门全过。
        HookRow(build: "270101", uuid: "b66498da-99d2-35de-b32a-3c757c7e1abd",
                arch: "x86_64", hook_off: "0x537de80", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270102", uuid: "0d57fc3a-ed9c-3266-a1a8-cdf77b732c0f",
                arch: "x86_64", hook_off: "0x537e070", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        // 270131/270132（4.1.15.51/.52，2026-10-17 CDN 缺口补齐轮）：zsbai 漏
        // 归档、watch CI 因此从未发现的构建——官方 CDN 构建归档直链按线性
        // 探测（4.1.15.23-.50 全 404，.51/.52 在档）补入。派生与序言门同
        // 270133-135 口径：x64 = parse-guard → FUNCTION_STARTS parse 入口；
        // arm64 = revoke 位点所在函数起点 + 切片 LC_UUID。
        HookRow(build: "270131", uuid: "255452e3-73fa-3682-8d06-6be7fe42352b",
                arch: "x86_64", hook_off: "0x54f7160", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270132", uuid: "281a9644-2629-34cb-82ee-8e58dc5eb5e7",
                arch: "x86_64", hook_off: "0x54f9340", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        // 270133-270135（4.1.15.53-.55，2026-10-14 派生轮）：x64 行 =
        // locate_x64_parse_guard → derive_runtime_hooks（序言门全过）；
        // arm64 行 = revoke 位点所在函数起点（LC_FUNCTION_STARTS）+ 切片
        // LC_UUID + 家族序言门。
        HookRow(build: "270133", uuid: "9a1ef201-c390-3412-a286-e629482602b2",
                arch: "x86_64", hook_off: "0x54f9c10", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270134", uuid: "c32fa6ee-bc41-399d-ae83-ee81512d7b57",
                arch: "x86_64", hook_off: "0x5502500", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270135", uuid: "661e436d-ae61-3413-a867-841f042ddc12",
                arch: "x86_64", hook_off: "0x5503730", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        // —— 4.2.0 线（270336+，2026-11-02 补齐；x64=derive_runtime_hooks
        // 守卫→FUNCTION_STARTS→parse 入口链，序言门+拓扑唯一性门全过；
        // fs 5216 与 270135 同值=家族布局指纹稳定）——
        HookRow(build: "270340", uuid: "50932a45-b19c-32f9-b5d3-179cbb5b5b74",
                arch: "x86_64", hook_off: "0x56777e0", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270341", uuid: "c17785b8-4e15-3fad-9312-a24b1cc979c3",
                arch: "x86_64", hook_off: "0x5682e50", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270342", uuid: "8f150537-bc82-3ae6-afc1-6fe226361324",
                arch: "x86_64", hook_off: "0x5684910", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270343", uuid: "4a9c4bdb-9a9e-3e31-8dd5-6f74f6ae25ff",
                arch: "x86_64", hook_off: "0x5689400", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270344", uuid: "aecd9409-945c-36ee-a99c-888e7d717dc1",
                arch: "x86_64", hook_off: "0x5689400", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270345", uuid: "ea02d7d7-53b0-3019-9b6c-e8649db39b59",
                arch: "x86_64", hook_off: "0x5689430", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270346", uuid: "7465e7af-dedb-3d7a-abfc-33d638144e85",
                arch: "x86_64", hook_off: "0x568cc70", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270348", uuid: "6fffcd9f-df24-3550-b9e8-846bb6a8238a",
                arch: "x86_64", hook_off: "0x568d760", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270349", uuid: "bc6222b8-c56a-3622-8c77-cbbd9cc84119",
                arch: "x86_64", hook_off: "0x568edd0", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270350", uuid: "20eeda52-6170-3e0d-95d9-93105968269a",
                arch: "x86_64", hook_off: "0x568f330", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270351", uuid: "dfa91bf9-0aa6-3963-9204-4947bd6af85a",
                arch: "x86_64", hook_off: "0x568ef90", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        // 270352 x64（2026-11-07 补齐，135 轮）：derive_runtime_hooks.py
        //（guard 0x56901b9 → parse 0x568fed0，fs 5216 家族指纹）。
        HookRow(build: "270352", uuid: "02f82d10-e6be-3df7-bfec-0a23ff577a7a",
                arch: "x86_64", hook_off: "0x568fed0", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        // —— 4.2.0 线 270353+270385-389（139 轮补齐）：x64=guard→
        // FUNCTION_STARTS→parse 链（isRevokemsg 与 catalog revoke VA 逐
        // 构建互证；序言家族门全过），arm64=revoke−0x270 几何（270389=
        // −0x278 变代，fs 4452）。
        HookRow(build: "270353", uuid: "329eae01-bf4d-3237-bfae-57265219e84e",
                arch: "x86_64", hook_off: "0x5690a80", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270385", uuid: "cc417e95-b506-35e1-9cb8-117bf7ff4d74",
                arch: "x86_64", hook_off: "0x4e15f80", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270386", uuid: "40ecd1d7-7365-3635-ba25-8b3fae45ed7e",
                arch: "x86_64", hook_off: "0x4e1a810", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270387", uuid: "a30451f4-f882-35d0-9ab4-867184c8e519",
                arch: "x86_64", hook_off: "0x4e1a800", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5216),
        HookRow(build: "270389", uuid: "b61e1c74-d6ee-3e4b-bd7b-4ab90005fb63",
                arch: "x86_64", hook_off: "0x4dd1d90", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5184),
        // —— 270390（4.2.0.54，143 轮补齐）：gen4 变代延续（keeptip store
        // +0x7C8 实证；x64 fs 5184 / arm64 −0x278+fs 4452 与 270389 同代）。
        HookRow(build: "270390", uuid: "7c7c2d29-07dc-37b5-b818-cd99382361b7",
                arch: "x86_64", hook_off: "0x4dd1910", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641554154", func_size: 5184),
        // —— 4.2.1 线 270601/270604（145 轮补齐，gen5 代）+ 270605（149 轮
        // 补齐）：函数体大重排——x64 parse 序言变代（4155 4154→41 54 53，
        // push r13/r15 消失=叶子化）fs 5184→3472；arm64 序言家族恒定、
        // fs 4452→2608、revoke−0x1B8（gen4=−0x278）。派生链：x64=短跳守卫
        // （84C074，4.2.1 新形）→ FUNCTION_STARTS；arm64=revoke 位点所在
        // 函数起点；切片 LC_UUID 双验。270605 与 270604 全 23 条逐字节同构
        //（148 轮实证）——位点/序言/fs 本机切片实测恒等后按同值入表
        //（uuid 独立派生；hook_off 字节+FUNCTION_STARTS 距离双核对）。
        HookRow(build: "270601", uuid: "4c4c440e-5555-3144-a1ba-e2cc83c7cabd",
                arch: "x86_64", hook_off: "0x4892ba0", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641545348", func_size: 3472),
        HookRow(build: "270604", uuid: "4c4c4411-5555-3144-a1cf-f7c450c96bbe",
                arch: "x86_64", hook_off: "0x4890680", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641545348", func_size: 3472),
        HookRow(build: "270605", uuid: "4c4c444e-5555-3144-a17e-2f2d21e22a31",
                arch: "x86_64", hook_off: "0x4890680", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641545348", func_size: 3472),
        // —— 4.2.1 线 270641-645/270688-690（150 轮 day-0 批量，gen5 代）：
        // 八构建 x64 序言/func_size 与 270604/605 恒等（3472，实测非同构
        // 假设——每构建本机 pristine 切片独立派生；guard→FUNCTION_STARTS
        // 链全过 E8 唯一调用者拓扑门）。arm64 revoke−0x1B8/fs 2608 同代。
        // 270689 官方 CDN 件体积异常 +8.7MB（对 270690）——位点/序言/fs
        // 实测仍与家族恒等，行按实值入表。
        HookRow(build: "270641", uuid: "4c4c448b-5555-3144-a146-0215d57f01ca",
                arch: "x86_64", hook_off: "0x499b8c0", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641545348", func_size: 3472),
        HookRow(build: "270642", uuid: "4c4c4474-5555-3144-a1c0-c83dee5cced7",
                arch: "x86_64", hook_off: "0x499b710", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641545348", func_size: 3472),
        HookRow(build: "270643", uuid: "4c4c44a3-5555-3144-a185-2da1b8f8e698",
                arch: "x86_64", hook_off: "0x49a2f60", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641545348", func_size: 3472),
        HookRow(build: "270644", uuid: "4c4c44e0-5555-3144-a17b-3839844cfd25",
                arch: "x86_64", hook_off: "0x499b710", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641545348", func_size: 3472),
        HookRow(build: "270645", uuid: "4c4c44fd-5555-3144-a168-9c37a7cfc83f",
                arch: "x86_64", hook_off: "0x49c01d0", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641545348", func_size: 3472),
        HookRow(build: "270688", uuid: "4c4c444b-5555-3144-a1fa-f7143c01ad1f",
                arch: "x86_64", hook_off: "0x49bfbf0", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641545348", func_size: 3472),
        HookRow(build: "270689", uuid: "4c4c448f-5555-3144-a170-926ead1d3d47",
                arch: "x86_64", hook_off: "0x499b710", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641545348", func_size: 3472),
        HookRow(build: "270690", uuid: "4c4c44b2-5555-3144-a187-643682f72257",
                arch: "x86_64", hook_off: "0x49c5f20", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641545348", func_size: 3472),
        // 270691（151 轮 day-0，gen5 代）：derive_runtime_hooks（guard
        // 0x49cb694 → FUNCTION_STARTS → parse 0x49cb450，E8 唯一调用者
        // 拓扑门 + 序言家族门全过，fs 3472 家族恒定）。
        HookRow(build: "270691", uuid: "4c4c44bc-5555-3144-a134-a99461f22420",
                arch: "x86_64", hook_off: "0x49cb450", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641545348", func_size: 3472),
        // 270692（153 轮 day-0，gen5 代）：derive_runtime_hooks（guard
        // 0x49cba54 → FUNCTION_STARTS → parse 0x49cb810，E8 唯一调用者
        // 拓扑门 + 序言家族门全过，fs 3472 家族恒定）。
        HookRow(build: "270692", uuid: "4c4c44fd-5555-3144-a13f-ed20af8b18df",
                arch: "x86_64", hook_off: "0x49cb810", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641545348", func_size: 3472),
        // 270851（153 轮 day-0，4.2.2 线首个构建——gen5 代几何跨线恒等）：
        // derive_runtime_hooks（guard 0x4b31004 → FUNCTION_STARTS →
        // parse 0x4b30dc0，拓扑门+序言家族门全过，fs 3472 家族恒定）。
        HookRow(build: "270851", uuid: "4c4c44f7-5555-3144-a193-09cc2671bbf6",
                arch: "x86_64", hook_off: "0x4b30dc0", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641545348", func_size: 3472),
        // 270852（153 轮 day-0，4.2.2 线）：derive_runtime_hooks（guard
        // 0x4b32bf4 → parse 0x4b329b0，全门过，fs 3472）。
        HookRow(build: "270852", uuid: "4c4c44ff-5555-3144-a172-9b9f7202a041",
                arch: "x86_64", hook_off: "0x4b329b0", msg_arg: 1, xml_sso_off: 0,
                expected: "554889E54157415641545348", func_size: 3472),
        HookRow(build: "270353", uuid: "8cb5f29e-fc1d-3d47-897a-272a4651e916",
                arch: "arm64", hook_off: "0x4e7d194", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270385", uuid: "711cd287-f12c-31ec-a18e-f1ff517ce7d2",
                arch: "arm64", hook_off: "0x464c780", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270386", uuid: "2256c137-4fd7-3f42-b735-77285e63003f",
                arch: "arm64", hook_off: "0x464f4a0", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270387", uuid: "d97d2381-409b-35d1-9df0-76cf8987f7e0",
                arch: "arm64", hook_off: "0x464f498", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270389", uuid: "3802854f-9ff3-3e4b-9852-b9f20761555c",
                arch: "arm64", hook_off: "0x46142b0", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4452),
        HookRow(build: "270390", uuid: "dcb33df7-9ebd-390f-a9be-0ad0eb3cdd80",
                arch: "arm64", hook_off: "0x4613ec4", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4452),
        HookRow(build: "270601", uuid: "4c4c44bc-5555-3144-a1bb-9855bf305f24",
                arch: "arm64", hook_off: "0x413bca8", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 2608),
        HookRow(build: "270604", uuid: "4c4c4478-5555-3144-a131-30f3f94d8ecc",
                arch: "arm64", hook_off: "0x41390a8", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 2608),
        HookRow(build: "270605", uuid: "4c4c447a-5555-3144-a1f1-697c7ee0a451",
                arch: "arm64", hook_off: "0x41390a8", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 2608),
        // —— 4.2.1 线 270641-645/270688-690（150 轮 day-0 批量，gen5 代）：
        // arm64 序言家族恒定（F85FBCA9…），revoke−0x1B8/fs 2608 每构建
        // LC_FUNCTION_STARTS 实测（derive_hooks_arm64.py，150 轮新工具）。
        HookRow(build: "270641", uuid: "4c4c44ab-5555-3144-a1a7-8c4163e197f1",
                arch: "arm64", hook_off: "0x4229bd8", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 2608),
        HookRow(build: "270642", uuid: "4c4c44d2-5555-3144-a1f4-dc90cc029b19",
                arch: "arm64", hook_off: "0x4229958", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 2608),
        HookRow(build: "270643", uuid: "4c4c449e-5555-3144-a137-461b9a2248e7",
                arch: "arm64", hook_off: "0x4230698", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 2608),
        HookRow(build: "270644", uuid: "4c4c443c-5555-3144-a1d6-b10dc612f392",
                arch: "arm64", hook_off: "0x4229958", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 2608),
        HookRow(build: "270645", uuid: "4c4c4463-5555-3144-a1f1-1d597db7759c",
                arch: "arm64", hook_off: "0x4249158", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 2608),
        HookRow(build: "270688", uuid: "4c4c4468-5555-3144-a1d3-8fc61562259e",
                arch: "arm64", hook_off: "0x4248e18", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 2608),
        HookRow(build: "270689", uuid: "4c4c443d-5555-3144-a12f-11b3c46595ca",
                arch: "arm64", hook_off: "0x4229958", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 2608),
        HookRow(build: "270690", uuid: "4c4c4466-5555-3144-a1c3-fcd934e93537",
                arch: "arm64", hook_off: "0x424e558", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 2608),
        // 270691（151 轮 day-0，gen5 代）：derive_hooks_arm64（revoke
        // 0x4253d90 → 所在函数起点 0x4253bd8 = −0x1B8 家族几何 ✓，fs 2608，
        // 序言家族门全过；LC_UUID 实取）。
        HookRow(build: "270691", uuid: "4c4c4409-5555-3144-a187-fd6b93754f19",
                arch: "arm64", hook_off: "0x4253bd8", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 2608),
        // 270692（153 轮 day-0，gen5 代）：derive_hooks_arm64（revoke
        // 0x4254110 → 所在函数起点 0x4253f58 = −0x1B8 家族几何 ✓，fs 2608，
        // 序言家族门全过；LC_UUID 实取）。
        HookRow(build: "270692", uuid: "4c4c4415-5555-3144-a138-f79917011e95",
                arch: "arm64", hook_off: "0x4253f58", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 2608),
        // 270851（153 轮 day-0，4.2.2 线——gen5 代 −0x1B8 家族几何跨线恒等）：
        // derive_hooks_arm64（revoke 0x438aa38 → 函数起点 0x438a880，
        // fs 2608，序言家族门全过；LC_UUID 实取）。
        HookRow(build: "270851", uuid: "4c4c4403-5555-3144-a144-a4b369ebf353",
                arch: "arm64", hook_off: "0x438a880", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 2608),
        // 270852（153 轮 day-0，4.2.2 线）：derive_hooks_arm64（revoke
        // 0x438c838 → 函数起点 0x438c680，fs 2608，全门过）。
        HookRow(build: "270852", uuid: "4c4c443f-5555-3144-a1d7-f7f134792e58",
                arch: "arm64", hook_off: "0x438c680", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 2608),
        HookRow(build: "270084", uuid: "a08e3e78-cc29-3927-9375-883c644d8ff8",
                arch: "arm64", hook_off: "0x4bb380c", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9"),
        HookRow(build: "270085", uuid: "f4572074-d11b-3316-969f-3804cfa55f7c",
                arch: "arm64", hook_off: "0x4bb74dc", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9"),
        HookRow(build: "270086", uuid: "77c16863-ccaf-31da-af2a-9ed8514939ab",
                arch: "arm64", hook_off: "0x4bba488", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9"),
        HookRow(build: "270088", uuid: "851a7d08-fed7-3cb8-86cb-a229d126a903",
                arch: "arm64", hook_off: "0x4bba8e8", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9"),
        HookRow(build: "270089", uuid: "72f09a88-cafb-3142-88a6-6c4c88c72d97",
                arch: "arm64", hook_off: "0x4bbae80", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9"),
        HookRow(build: "270090", uuid: "79b766ed-31d7-3bf9-a313-08b64d521c1d",
                arch: "arm64", hook_off: "0x4bbe5cc", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9"),
        HookRow(build: "270091", uuid: "640c0f43-c42d-3ba4-bee5-e5602a30f699",
                arch: "arm64", hook_off: "0x4bbe7b8", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9"),
        HookRow(build: "270093", uuid: "86525cee-eb28-3dd3-af6e-691ea9c62d76",
                arch: "arm64", hook_off: "0x4bc179c", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9"),
        HookRow(build: "270094", uuid: "1d482dab-78a6-323e-bf7e-f14e0a0fcf3e",
                arch: "arm64", hook_off: "0x4bc1a18", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270095", uuid: "05646a53-6683-3fb3-acbc-c680e911bda8",
                arch: "arm64", hook_off: "0x4bc44a0", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9"),
        HookRow(build: "270096", uuid: "60cd6a16-26f0-33d6-bb3e-41e28b7559fc",
                arch: "arm64", hook_off: "0x4bc4488", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9"),
        HookRow(build: "270097", uuid: "ae733a46-fff4-3d0e-9fee-40a510c84197",
                arch: "arm64", hook_off: "0x4bc44b4", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270098", uuid: "6b9c4c1a-e03b-33f3-a1a9-b522bd8462f7",
                arch: "arm64", hook_off: "0x4bc4bac", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9"),
        HookRow(build: "270099", uuid: "ed4dcbd2-4896-3a6d-8a70-7d8d88f74b0d",
                arch: "arm64", hook_off: "0x4bc4c20", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270100", uuid: "0b9929bb-e55e-3513-b439-32375760bca2",
                arch: "arm64", hook_off: "0x4bc4d34", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        // 270101/270102 arm64：函数起点 16B 序言门全过。270102 起点
        // 0x4bc5168 与 fzlzjerry 09-30 公布的 runtime-tip 解析器入口逐位
        // 一致（独立逆向互证；其 270100 入口 0x4bc4d34 亦与我们旧行同值）。
        HookRow(build: "270101", uuid: "d0729a8f-19af-3b62-b1c2-dd99ba580b83",
                arch: "arm64", hook_off: "0x4bc4f68", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270102", uuid: "3b7b6abb-2c36-3e58-a384-cdef05a57aa5",
                arch: "arm64", hook_off: "0x4bc5168", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270131", uuid: "825a26b5-c211-31d6-9e6f-9295865ae5c9",
                arch: "arm64", hook_off: "0x4d12b50", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270132", uuid: "15884091-e6a6-34a4-afe0-36c207a1a58b",
                arch: "arm64", hook_off: "0x4d16ce8", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270133", uuid: "ea1a57e3-4599-3365-9dc3-c69375798d73",
                arch: "arm64", hook_off: "0x4d15438", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270134", uuid: "8acf7a2f-517c-32b4-9dfb-47e8849cd444",
                arch: "arm64", hook_off: "0x4d1c880", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270135", uuid: "0c2f01c0-c197-3286-901d-70e1d007a1c0",
                arch: "arm64", hook_off: "0x4d1f8d8", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380,
                clone_hook_off: "0x4cd5e8c",
                // 108 轮 P0 修：12B 行=补丁态蹦床重放 4B 零（UDF#0）——扩为
                // pristine 切片实读的完整 16B（第 4 指令 = stp x24,x23,[sp,#0x70]，
                // 无 PC 相对编码）。
                clone_expected: "FFC302D1FC6F05A9FA6706A9F85F07A9", clone_func_size: 728,
                // R6 证据步（110 轮 RE 定案）：+0xb78 = consumer 成员 shared_ptr
                // （setter 0x3199f78 内联 new(0x90) 双 vtable 对象，主 vtable
                // 0x9dee000 页 +0xb48）。行带此字段 → 克隆 hook 体内核读
                // [x19+0xb78]→[svc+0] 与 base+0x9deeb48 比对，clsvc= 计数。
                clone_svc_vtable: "0x9deeb48",
                // R6 读路径直调表（111 轮接线，全部 270135 arm64 pristine 切片
                // 定点派生；ABI 合同见 RUNTIME-DESIGN 111 节）：配对事件异步
                // 重查 lookup→wrap→+0x278 命中门→getter→+0x6b0 证据，marker
                // clhit/clmissq/clget/clinner。lookup 双身份门=fs 8484
                //（0x32edaec..0x32efc10）+入口 16B 锚。
                clone_rd_lookup: "0x32edaec", clone_rd_lookup_fs: 8484,
                clone_rd_lookup_head: "E923B96DFC6F01A9FA6702A9F85F03A9",
                clone_rd_wrap: "0x309ac50", clone_rd_getter: "0x102b740",
                clone_rd_x2single: "0x571ce74",
                // x2desc 真值（138 轮 RE 重派生 + 140 冒烟实证武装）：初版
                // 0xa3de0a70 = 转写事故（超图 16 倍，136 范围门曾拦截）——
                // 本行是编译期 SSOT，install merge「新表胜出」会用此值覆盖
                // runtime.json，改错这里=全机器回退（140 实弹教训）。
                clone_rd_x2desc: "0xa3dea24",
                clone_rd_x2ctx: "0x5720308", clone_rd_key_slot: "0x3a0",
                // 136 轮身份门头锚（derive_rd_heads.py 从 pristine 切片派生）
                clone_rd_wrap_head: "FF0301D1F44F02A9FD7B03A9FDC30091",
                clone_rd_getter_head: "F44FBEA9FD7B01A9FD430091F40300AA",
                clone_rd_x2single_head: "F44FBEA9FD7B01A9FD430091080040F9",
                clone_rd_x2ctx_head: "080040F9280300B4090140F92A0D0012",
                // R11 parse 锚定（116 轮换锚）：keyctor=0x4a2b524（sret 24B
                // 串对象, x0=消息对象——consumer_main x20 直译），fs 640
                //（0x4a2b524..0x4a2b7a4）+ 入口 16B 锚。
                clone_rd_keyctor: "0x4a2b524", clone_rd_keyctor_fs: 640,
                clone_rd_keyctor_head: "FF0302D1F65705A9F44F06A9FD7B07A9",
                // M4 插入直调表（113 轮 R8 接线，270135 arm64 pristine 定点
                // 派生）：ctor=0x34597c8（fs 348）双身份门 + amr=0x33fd190
                //（fs 2788）双身份门 + msg_vt 0x9f24930。pub_vt 不带 =
                // 探针-only（clpub 证据位；publisher 认证值由该证据派生）。
                clone_ins_ctor: "0x34597c8", clone_ins_ctor_fs: 348,
                clone_ins_ctor_head: "FF0305D1FC6F10A9F65711A9F44F12A9",
                clone_ins_amr: "0x33fd190", clone_ins_amr_fs: 2788,
                clone_ins_amr_head: "F85FBCA9F65701A9F44F02A9FD7B03A9",
                clone_ins_msg_vt: "0x9f24930",
                // R14 第三 SLOT（116/117 轮写点缝与 parse 锚实弹证伪后的
                // 正锚）：consumer_main 0x31a96d8（唯一 BL 调用者
                // 0x45a5910；x0=consumer/x1=msg 同点全活）。
                clone_cm_hook_off: "0x31a96d8",
                clone_cm_expected: "FC6FBCA9F65701A9F44F02A9FD7B03A9"),
        // —— 4.2.0 线 arm64（同轮补齐；行=cbz 位点所在函数起点
        //（FUNCTION_STARTS），16B 序言门全过；cbz−entry=0x270 与 270135
        // 同偏移、fs 4380 同值=家族布局指纹稳定）——
        HookRow(build: "270340", uuid: "20a55092-adb5-3782-85b3-61c6f4498f69",
                arch: "arm64", hook_off: "0x4e6875c", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270341", uuid: "5a40ca20-0112-3742-bf68-610ec8845c81",
                arch: "arm64", hook_off: "0x4e6f170", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270342", uuid: "9ef91577-bf39-3982-8899-d93bfaf1c6c7",
                arch: "arm64", hook_off: "0x4e73650", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270343", uuid: "c41a5eab-1300-33c0-a87e-a64b5deb03f5",
                arch: "arm64", hook_off: "0x4e775f4", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270344", uuid: "8f40dff7-5dd0-38c7-833f-5583b279e08c",
                arch: "arm64", hook_off: "0x4e775fc", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270345", uuid: "9fab943b-d792-3aec-b7bf-612bccb65bb2",
                arch: "arm64", hook_off: "0x4e7760c", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270346", uuid: "a1748a08-4e2b-3440-b23f-9ab0edaad282",
                arch: "arm64", hook_off: "0x4e7a268", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270348", uuid: "a447d5ec-4b42-37af-90ef-7f6848ad780d",
                arch: "arm64", hook_off: "0x4e79f98", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270349", uuid: "d9b77b15-2310-3348-9ff7-b90f89243790",
                arch: "arm64", hook_off: "0x4e79334", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270350", uuid: "6d2f71f0-c07d-3935-b0f5-f83c7559dc24",
                arch: "arm64", hook_off: "0x4e7ca60", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        HookRow(build: "270351", uuid: "e0cc3ac1-baf2-35cd-ad60-80efb2ccbafa",
                arch: "arm64", hook_off: "0x4e797d4", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
        // 270352 arm64：revoke cbz 0x4e7d74c 所在函数起点 0x4e7d4dc
        //（LC_FUNCTION_STARTS，序言门 PASS，fs 4380；与 270351 的
        // cbz→entry delta=0x270 几何对齐）。
        HookRow(build: "270352", uuid: "a284d335-ae98-32f9-ab7c-900718f239e4",
                arch: "arm64", hook_off: "0x4e7d4dc", msg_arg: 1, xml_sso_off: 0,
                expected: "F85FBCA9F65701A9F44F02A9FD7B03A9", func_size: 4380),
    ]

    /// 微信的 App Group（与其 entitlements application-groups 同源）。
    /// Group Container 是 CLI（沙盒外）与 runtime dylib（沙盒内）唯一
    /// 双端可读写的数据通道——NSSearchPath 在沙盒内展开到微信容器，
    /// CLI 写的文件 dylib 读不到（2026-09-19 实证）。
    static let appGroupID = "5A4RE8SF68.com.tencent.xinWeChat"

    /// 微信沙盒容器的 bundle id（appGroupID 去团队前缀；与 appGroupID 同为
    /// 稳定常量的既有先例）。marker 读/清侧用它推容器 legacy 路径。
    static let wechatContainerBundleID = "com.tencent.xinWeChat"

    static func groupContainerURL() -> URL {
        // RealUser：sudo runtime install/hooks/tip 写进的必须是真实用户的
        // Group 容器——dylib 以微信用户身份读它；跟 euid 走 /var/root 时
        // install 报「✓ hooks: 66 行」而 dylib 实际读到的是空表（静默失效）。
        RealUser.homeURL()
            .appendingPathComponent("Library/Group Containers/\(appGroupID)/wxkeep",
                                    isDirectory: true)
    }

    /// runtime marker 的候选路径（读/写/清三侧共用，77 续对偶修复）。
    /// 序 = dylib write_marker_ex 的写序（首个可写者胜）：
    /// 1. Group 容器（正常装机双端可达的正位）
    /// 2. 微信沙盒容器的 legacy Application Support——沙盒微信 Group 写
    ///    被拒（containermanagerd 拒 ad-hoc 无 team）时 dylib 的回落位；
    ///    容器路径对同用户 CLI 可读，不是盲区
    /// 3. 真实 home 的 Application Support（非沙盒宿主的 legacy 位）
    static var markerURLs: [URL] {
        let home = RealUser.homeURL()
        return [
            groupContainerURL().appendingPathComponent("runtime.marker"),
            home.appendingPathComponent(
                "Library/Containers/\(wechatContainerBundleID)/Data/Library/Application Support/wxkeep/runtime.marker"),
            home.appendingPathComponent(
                "Library/Application Support/wxkeep/runtime.marker"),
        ]
    }

    /// 首个存在的 marker 文本（候选序探查；全都缺失返回 nil）。
    static func readMarkerText(at candidates: [URL] = markerURLs) -> String? {
        for url in candidates {
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                return text
            }
        }
        return nil
    }

    /// 清掉全部候选位的 marker（install/remove 的「新装周期从无记录起算」
    /// 用——只清 Group 会漏掉沙盒回落位的过期证据）。
    static func removeAllMarkers(at candidates: [URL] = markerURLs) {
        for url in candidates {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// runtime.json 现行位置（Group 容器）。
    static func url() -> URL {
        groupContainerURL().appendingPathComponent("runtime.json")
    }

    /// 微信沙盒容器内的 runtime.json——**ad-hoc 重签宿主进程内 Group 读写
    /// 被 containermanagerd 拒（无 team）时 dylib 的真读位**（98 轮实弹
    /// cfgdiag 实证；与 markerURLs 的沙盒回落位同机理同路径）。
    static func wechatContainerConfigURL() -> URL {
        RealUser.homeURL()
            .appendingPathComponent(
                "Library/Containers/\(wechatContainerBundleID)/Data/Library/Application Support/wxkeep/runtime.json")
    }

    /// 配置写目标（双份）：Group（CLI 正位）+ 微信沙盒容器（进程真读位，
    /// 同内容双写保证「进程读哪份哪份就对」——dylib 读首个可读者，两份
    /// 内容一致后选径不再影响语义）。
    static var configWriteTargets: [URL] {
        [url(), wechatContainerConfigURL()]
    }

    /// 配置读候选序 = dylib read_runtime_config 的回落序（Group → 容器 AS
    /// → 真 home legacy）；首个存在者 = 进程有效配置。
    static var configReadCandidates: [URL] {
        [url(), wechatContainerConfigURL(), legacyURL()]
    }

    /// 进程有效配置字典（146 轮 R-2：选径对齐 dylib read_runtime_config_at
    /// 的「首个可解析者胜出」——此前的叠加视图把 legacy 位也 merge 进来，
    /// 而 dylib 在沙盒微信进程内**从不读** legacy（NSSearchPath 落容器），
    /// status/tip 据此可展示进程不生效的值）。候选序 group → 容器 AS；
    /// legacy 仅保留迁移源语义（mergedWriteBaseSeeded）。全缺失/不可解析
    /// 返回 nil（与 dylib 同判）。
    static func effectiveConfigDict() -> [String: Any]? {
        for u in [url(), wechatContainerConfigURL()] {
            if let d = readDict(at: u) { return d }
        }
        return nil
    }

    /// 旧位置（NSSearchPath 语义；dylib 在沙盒内读不到它，仅作迁移源）。
    static func legacyURL() -> URL {
        Config.userDataURL.appendingPathComponent("runtime.json")
    }

    /// 当前生效配置文件的内容指纹（FNV-1a 64，与 runtime.m 的
    /// config_content_hash 同算法同选径：group → 容器 AS → legacy 回落）。
    /// `runtime status` 用它与 marker 的 cfgh= 对比做漂移告警（V4 需求 3）。
    /// 文件不可读返回 nil。at 参数供测试注入（缺省走真实选径）。
    static func currentConfigContentHash(at candidates: [URL]? = nil) -> UInt64? {
        configContentHashes(at: candidates).first?.hash
    }

    /// 逐候选实算指纹（98 轮：双文件语境下 marker 指纹可能对上任何一份——
    /// 进程 group 读被拒时读的是容器 AS，与 CLI 优先的 Group 不是同一份；
    /// status 的漂移告警按「任一候选匹配」判，不再拿首份单挑）。
    static func configContentHashes(at candidates: [URL]? = nil)
        -> [(url: URL, hash: UInt64)] {
        var out: [(URL, UInt64)] = []
        for u in candidates ?? configReadCandidates {
            guard let data = try? Data(contentsOf: u) else { continue }
            // 142 勘误注记：此常数 ≠ FNV-1a 规范 basis（…6037）——历史
            // 笔误但与 runtime.m:892 双侧同值，cfgh 漂移告警因此有效。
            // 改值必须同轮改两处，否则配置指纹恒失配。
            var h: UInt64 = 1_469_598_103_934_665_603
            for b in data {
                h ^= UInt64(b)
                h = h &* 1_099_511_628_211
            }
            out.append((u, h))
        }
        return out
    }

    /// plist 优先、JSON 兜底的读取（plist 是落盘格式；JSON 只为历史脏文件）。
    private static func readDict(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let loaded = (try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil)) as? [String: Any] {
            return loaded
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    // MARK: - tip 文案管理（`wxkeep runtime tip`）

    /// 布尔键解析（149 轮 lane4 P3）：与 dylib 侧 cfg_bool（147 轮加了手写
    /// 字符串容忍）同规——NSNumber 直读、NSString 走 boolValue（YES/1/true
    /// 等）、其余=缺省。此前 readTip 用 `as? Bool`：手写 `<string>YES</string>`
    /// 在进程里真实生效（rewrite_self=true），CLI 展示面却读 false——展示
    /// 与行为相反，排障反向误导。
    private static func cfgBool(_ dict: [String: Any], _ key: String, _ dflt: Bool) -> Bool {
        switch dict[key] {
        case let n as NSNumber: return n.boolValue
        case let s as String: return (s as NSString).boolValue
        default: return dflt
        }
    }

    /// 文案配置的当前值（候选序首个存在者；全缺失 → 全部缺省）。
    /// candidates 供测试注入（缺省 = 真实选径）。
    static func readTip(at candidates: [URL]? = nil) -> (text: String?, rewriteSelf: Bool, keepMessage: Bool) {
        let dict: [String: Any]? = candidates.map { cs in
            cs.lazy.compactMap { readDict(at: $0) }.first
        } ?? effectiveConfigDict()
        guard let dict else { return (nil, false, true) }
        let text = dict["tip_text"] as? String
        let rewriteSelf = cfgBool(dict, "rewrite_self", false)
        let keepMessage = cfgBool(dict, "keep_message", true)
        return (text?.isEmpty == true ? nil : text, rewriteSelf, keepMessage)
    }

    /// 校验结果：accepted / 带告警的接受 / 拒绝（原因人话化）。
    enum TipValidation {
        case ok
        case acceptedWithNotes([String])
        case rejected(String)
    }

    /// 0.2.0 实机验证的渲染契约（ROADMAP ㉒）：
    /// - 文案必须保持官方骨架 `"<X>" 撤回了一条消息`——渲染层按骨架匹配，
    ///   非规范形态显示为 Unsupported 占位；
    /// - 总长 ≤ 原提示内文（~31B）——超长 hook 逐次放弃保原文；
    /// - `<>&` 会被 dylib 剥除（XML 文本节点安全）——这里提前剥并告知；
    /// - `{from}` 占位符展开为撤回者昵称，实际长度随昵称变化，超长逐次放弃。
    static let skeletonSuffix = "\" 撤回了一条消息"

    static func validateTip(_ raw: String) -> (normalized: String, verdict: TipValidation) {
        var notes: [String] = []
        // 与 dylib apply_config_dict 同语义：剥除（非替换）会破坏 XML 的字符
        var stripped = ""
        for ch in raw {
            guard ch == "<" || ch == ">" || ch == "&" else { stripped.append(ch); continue }
            notes.append("已剥除会破坏 XML 的字符「\(ch)」（dylib 侧同规则）")
        }
        let data = stripped.data(using: .utf8) ?? Data()
        // 骨架 = `"` + 非空内文（不含引号）+ `" 撤回了一条消息`，到尾无多余字符
        guard stripped.hasPrefix("\""),
              let close = stripped.dropFirst().firstIndex(of: "\""),
              close > stripped.index(after: stripped.startIndex),
              String(stripped[close...]) == skeletonSuffix
        else {
            return (stripped, .rejected(
                "文案必须保持官方骨架 \"<X>\" 撤回了一条消息（渲染层按骨架匹配显示，"
                + "非规范形态会显示为 Unsupported 占位）。推荐：\"⚠️\" 撤回了一条消息"))
        }
        guard !data.isEmpty else {
            return (stripped, .rejected("文案为空"))
        }
        // 长度门按「展开后等效」评估：{from} 占位符 6B 会被昵称替换，模板
        // 原始字节数不能直接比对——静态等效部分超限才是真装不下。
        let phCount = stripped.components(separatedBy: "{from}").count - 1
        let staticEquivalent = data.count - phCount * 6
        if staticEquivalent > 31 || (phCount == 0 && data.count > 31) {
            return (stripped, .rejected(
                "文案展开后约 \(max(data.count, staticEquivalent))B，超过原提示内文长度（~31B）——"
                + "hook 会逐次放弃改写保原文。推荐 30B 实证形态：\"⚠️\" 撤回了一条消息，"
                + "或恒等长的 \"{from}\" 撤回了一条消息"))
        }
        // 纯 {from} 形态在数学上恒等长：骨架 = `"`+昵称+`"`+空格+7 字短语，
        // 展开后与原内文逐字节同构（昵称可解析时）——最稳形态。
        if stripped == "\"{from}\" 撤回了一条消息" {
            return (stripped, .ok)
        }
        if phCount > 0 {
            notes.append("{from} 展开为撤回者昵称：展开后长度 = 静态部分 + 昵称长度，"
                + "超过原内文时该次放弃保原文（安全方向）")
        } else if data.count > 30 {
            notes.append("31B 比实证形态（30B）长：撤回者昵称较短时原内文可能更短，该次放弃保原文")
        }
        return (stripped, notes.isEmpty ? .ok : .acceptedWithNotes(notes))
    }

    /// 双写基座：Group 与容器 AS 都在时按「容器 AS 优先」逐键叠加（分歧键
    /// 以容器值为准）。方向性理由：ad-hoc 装机（主流形态）进程内只读得到
    /// 容器，容器键=在役真值；反向叠加会让陈旧 Group 键（如 keep=false）
    /// 静默覆盖在役防护——灾难方向。容器缺失的机器（Group 可读的 team 签
    /// 装机）退化为纯 Group 基座，语义同旧版。from 供测试注入（[] = 全隔离）。
    static func mergedWriteBase(from candidates: [URL]? = nil) -> [String: Any] {
        var dict: [String: Any] = [:]
        for u in candidates ?? [url(), wechatContainerConfigURL()] {
            if let d = readDict(at: u) { for (k, v) in d { dict[k] = v } }
        }
        return dict
    }

    /// mergedWriteBase + 旧位置迁移种子：两目标全无文件而 legacy 在场时，
    /// legacy 内容并入基座。无种子的首写（tip/hooks）会产出只含新键的文件，
    /// 而 dylib 的「首个存在者」选径让新文件整体遮蔽 legacy——hooks 外部表
    /// 与 rewrite_self 静默降级（写专线必须与 mergeKnownHooks 同种子语义）。
    /// explicitBase 非 nil = 测试隔离（不种子）；nil = 缺省双目标路径。
    static func mergedWriteBaseSeeded(explicitBase: [URL]? = nil,
                                      defaultTargets: [URL]) -> [String: Any] {
        var dict = mergedWriteBase(from: explicitBase ?? defaultTargets)
        if dict.isEmpty,
           explicitBase == nil,
           FileManager.default.fileExists(atPath: legacyURL().path),
           let legacy = readDict(at: legacyURL()) {
            dict = legacy   // 迁移种子：旧位置的 tip/rewrite_self/自定义行并入新文件
        }
        return dict
    }

    /// 写 tip_text / rewrite_self（双目标写，见 configWriteTargets；基座=
    /// mergedWriteBaseSeeded——进程有效真源向两份副本收敛）。保留 hooks 与
    /// 其余键，原子写，plist 格式——与 mergeKnownHooks 同一格式契约。text 为
    /// nil = 不动文案；微信运行中也可写：30s 热重载生效。返回实写成功的
    /// 目标；全部失败抛末次错误。
    @discardableResult
    static func writeTip(text: String?, rewriteSelf: Bool?, keep: Bool? = nil,
                         at targets: [URL] = configWriteTargets,
                         base candidates: [URL]? = nil) throws -> [URL] {
        try writePlist(to: targets) {
            var dict = mergedWriteBaseSeeded(explicitBase: candidates, defaultTargets: targets)
            if let text { dict["tip_text"] = text }
            if let rewriteSelf { dict["rewrite_self"] = rewriteSelf }
            if let keep { dict["keep_message"] = keep }
            return dict
        }
    }

    /// 移除 tip_text（hook 仍武装：keep_message 通用 keeptip 不受影响）。
    /// 双目标写同 writeTip。
    @discardableResult
    static func removeTip(at targets: [URL] = configWriteTargets,
                          base candidates: [URL]? = nil) throws -> [URL] {
        try writePlist(to: targets) {
            var dict = mergedWriteBaseSeeded(explicitBase: candidates, defaultTargets: targets)
            dict.removeValue(forKey: "tip_text")
            return dict
        }
    }

    /// V3-M2 克隆实验开关（docs/V3-CHARTER.md M2）：clone_message 键，
    /// 默认关。写链与 writeTip 同款（mergedWriteBaseSeeded 进程有效真源
    /// 向双份收敛）。实验语义：克隆开启时撤回正常进行（推荐 keep_message
    /// 保持缺省开——克隆捕获先于清零，两键正交；真共存组合的裁决在 M3）。
    @discardableResult
    static func writeCloneMessage(_ on: Bool,
                                  at targets: [URL] = configWriteTargets,
                                  base candidates: [URL]? = nil) throws -> [URL] {
        try writePlist(to: targets) {
            var dict = mergedWriteBaseSeeded(explicitBase: candidates, defaultTargets: targets)
            dict["clone_message"] = on
            return dict
        }
    }

    /// plist 原子写多目标；至少一份成功即返回成功清单，全败抛末次错误。
    /// **部分失败如实告警**：单目标写失败（权限/容器缺失）会让双份从此分
    /// 歧——dylib 读到的一份可能仍是旧值，静默成功 = 配置面「看似写了没
    /// 生效」类问题的根源（98 轮 tip 三路陷阱同族）。
    // MARK: - 配置双份写互斥锁（141 引入，142 P0 重写）
    //
    // 并发写者（tip/hooks/clone 三命令并行、或 dylib 侧热重载窗）都是
    // 读-合-写整个 dict 的循环——两写者交错（W1A→W2A→W2B→W1B）会把
    // Group 份与容器份永久写分歧（dylib 按首个可读文件取值，行为取决于
    // 写序；configDivergenceDescription 只报不修）。
    //
    // **142 P0 勘误**：141 版用 FileManager.createFile 当 O_EXCL——实证
    // 它不是（open create|truncate，已存在文件照样返回 true 且覆盖内容），
    // 两并发进程都「拿锁成功」，互斥为零。改 POSIX open(O_CREAT|O_EXCL)：
    // EEXIST = 忙。等待上限（10s）/陈旧接管（60s）语义不变；dir 参数化
    // 供并发回归测试注入独立目录（M28 变异钉：O_EXCL 摘除即红）。
    private static let lockWaitLimit: TimeInterval = 10
    private static let lockStaleLimit: TimeInterval = 60
    /// mergeKnownHooks 最近一次实际写成的目标（CLI「hooks」只报这份——
    /// writePlist 部分失败时另一份的名字不再出现在成功块里）。
    /// nonisolated(unsafe)：写点在 withConfigWriteLock 内（互斥），读点在
    /// CLI 单线程调用返回后——无并发访问面。
    nonisolated(unsafe) static var hooksLastWrittenTargets: [URL] = []

    /// 生产入口（用户数据目录）。
    private static func withConfigWriteLock<T>(_ body: () throws -> T) throws -> T {
        try withConfigWriteLock(at: Config.userDataURL, body)
    }

    /// O_EXCL 锁本体（142 P0 重写；dir 参数化=测试注入面）。
    static func withConfigWriteLock<T>(at dir: URL,
                                       waitLimit: TimeInterval = lockWaitLimit,
                                       staleLimit: TimeInterval = lockStaleLimit,
                                       _ body: () throws -> T) throws -> T {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // 142 P1：sudo 首命令造目录 = root 属主（Backup.make 同病）——
        // 不 chown 则此后所有非 sudo 配置命令在不可写目录里永远「拿不到
        // 锁」且删不了任何东西（假超时误导为并发持有）。与 UpdateData
        // 的 chownToRealUser 同规。
        RealUser.chownToRealUser(dir)
        let lockURL = dir.appendingPathComponent(".runtimejson.lock")
        let started = Date()
        while true {
            let fd = open(lockURL.path, O_CREAT | O_EXCL | O_WRONLY,
                          S_IRUSR | S_IWUSR)   // 0600 恒定
            if fd >= 0 {
                close(fd)
                defer { try? fm.removeItem(at: lockURL) }
                return try body()
            }
            // 142 P1：目录不可写 ≠ 锁被持有——给出可执行修复而不是让
            // 用户在「幽灵并发进程」误导下删一个根本不存在的锁文件。
            if errno == EACCES || errno == EPERM {
                let owner = getenv("SUDO_USER").map { String(cString: $0) } ?? NSUserName()
                throw NSError(domain: "wxkeep.config", code: 2,
                              userInfo: [NSLocalizedDescriptionKey:
                                "配置目录不可写（\(dir.path)，errno \(errno)）——"
                                + "sudo 旧命令残留 root 属主目录。修复："
                                + "sudo chown -R \(owner) \(dir.path)"])
            }
            if Date().timeIntervalSince(started) > waitLimit {
                throw NSError(domain: "wxkeep.config", code: 1,
                              userInfo: [NSLocalizedDescriptionKey:
                                "runtime.json 写锁等待超时（另一 wxkeep 命令持有 \(lockURL.path) 超过 \(Int(waitLimit))s）——稍后重试；确认无其它 wxkeep 进程后可删除该锁文件"])
            }
            if let attrs = try? fm.attributesOfItem(atPath: lockURL.path),
               let mtime = attrs[.modificationDate] as? Date,
               Date().timeIntervalSince(mtime) > staleLimit {
                try? fm.removeItem(at: lockURL)   // 陈旧接管（见上：最坏=旧并发语义）
                continue
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    private static func writePlist(to targets: [URL],
                                   dict: () throws -> [String: Any]) throws -> [URL] {
        var written: [URL] = []
        var lastError: Error?
        // 141 轮 P2：两份的写循环整体持锁（读-合-写在调用方——锁窗口
        // 覆盖双份写段，收敛「W1A→W2A→W2B→W1B」交错）。
        // 150 轮 P3：读-合-写**整体**进锁——此前基座读取（mergedWriteBase
        // Seeded）在锁外完成，tip/hooks/clone 三命令并发时 W2 用锁外旧基
        // 座合成的 dict 顶掉 W1 刚并入的键（lost update；hooks 键被顶掉
        // = arm64 跳板装机退化为可崩形态）。dict 提供者在锁内求值：合并
        // 读到的即最新盘面。
        try withConfigWriteLock {
        let dict = try dict()
        let out = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        for target in targets {
            do {
                try FileManager.default.createDirectory(
                    at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try out.write(to: target, options: .atomic)
                // sudo 写入的容器目录交还真实用户：dylib 以微信用户身份回写
                // marker——root 属主目录会拒它的写，status 证据链断。
                RealUser.chownToRealUser(target.deletingLastPathComponent())
                written.append(target)
            } catch { lastError = error }
        }
        if written.isEmpty, let lastError { throw lastError }
        if !written.isEmpty, let lastError {
            let failed = targets.filter { !written.contains($0) }
            // 148 轮复核（P3）：失败警告走 stderr（124 轮规——stdout 是机读
            // 契约面，config --json 管道不得混入警告行）。
            Config.noteToStderr("⚠️ 配置部分写入失败: \(failed.map(\.path).joined(separator: ", "))"
                  + "——\(lastError.localizedDescription)")
            Config.noteToStderr("   双份配置已分歧：进程读到未更新的一份时新值不生效；重跑本命令或检查该路径权限。")
        }
        }   // withConfigWriteLock
        return written
    }

    /// Group 与容器 AS 两份配置的分歧检测（`runtime status` 展示用）。
    /// dylib 侧是「首个可读文件」选径而非逐键叠加——两份在受管键上不一致
    /// 时，进程行为取决于读径，叠加视图会掩盖这一点。返回人话描述；无分
    /// 歧返回 nil。
    static func configDivergenceDescription(at candidates: [URL]? = nil) -> String? {
        let targets = candidates ?? [url(), wechatContainerConfigURL()]
        guard targets.count == 2,
              let a = readDict(at: targets[0]),
              let b = readDict(at: targets[1]) else { return nil }
        let managedKeys = ["keep_message", "rewrite_self", "tip_text", "hooks", "clone_message"]
        var diffs: [String] = []
        for key in managedKeys where !isEqualValue(a[key], b[key]) {
            diffs.append("\(key): Group=\(summarize(a[key])) vs 容器=\(summarize(b[key]))")
        }
        guard !diffs.isEmpty else { return nil }
        return "双份配置在受管键上不一致（进程按首个可读文件取值，与叠加视图可能不同）——"
            + diffs.joined(separator: "; ") + "。修复：重跑 wxkeep runtime tip/hooks 写入使两份收敛。"
    }

    private static func isEqualValue(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (x as [Any], y as [Any]):
            guard let y2 = y as? [Any] else { return false }
            guard x.count == y2.count else { return false }
            // hooks 行数组做实质比较（uuid+hook_off 键对）：同条数不同内容
            // 的表（如手改过 hook_off 的旧份）按 count 判等会漏报——双份
            // 分歧正是要抓的态。行内其余字段（派生轮次备注类）不参与，
            // 避免无害差异噪音。
            func rowKey(_ row: Any) -> String {
                guard let dict = row as? [String: Any] else { return String(describing: row) }
                // 142 P3：expected 入键（同 uuid/off/build 而原像字节不同的
                // 行 = 实质漂移，分歧检测必须报）
                return "\(dict["uuid"] ?? "?")|\(dict["hook_off"] ?? "?")|\(dict["build"] ?? "?")|\(dict["expected"] ?? "?")"
            }
            let ka = x.map(rowKey).sorted(), kb = y2.map(rowKey).sorted()
            return ka == kb
        case let (x as Bool, y as Bool): return x == y
        case let (x as String, y as String): return x == y
        default:
            if let d1 = a as? [String: Any], let d2 = b as? [String: Any] {
                return d1.count == d2.count
            }
            return String(describing: a) == String(describing: b)
        }
    }

    private static func summarize(_ v: Any?) -> String {
        if v == nil { return "缺失" }
        if let arr = v as? [Any] { return "[\(arr.count) 行]" }
        return String(describing: v)
    }

    /// 把 knownHooks 合并进 runtime.json 的 "hooks" 数组：按 uuid 去重替换，
    /// 未知 uuid 的既有行保留（update-data 下发的新构建行不会被旧工具回退），
    /// 其余键（tip_text / rewrite_self / 用户自己的行）原样保留。
    /// 双目标写（configWriteTargets：Group + 微信沙盒容器——98 轮：ad-hoc
    /// 装机进程内只读得到容器份，hooks 地址表的 day-0 数据通道必须达它）；
    /// 基座 = mergedWriteBase（容器优先逐键叠加）；两目标全无文件而旧位置
    /// 有时，旧文件内容作为迁移种子并入。
    ///
    /// 格式契约：**XML property list**，不是 JSON——dylib 侧用
    /// `NSDictionary dictionaryWithContentsOfFile`（plist 语义）读取，
    /// JSON 文件会整体解析失败并静默回落内置表（tip_text 一起丢）。
    /// 本函数读写都走 PropertyListSerialization；JSON 仅作为历史脏文件的
    /// 只读迁移入口。
    @discardableResult
    static func mergeKnownHooks(into targets: [URL] = configWriteTargets,
                                base candidates: [URL]? = nil) throws -> [HookRow] {
        var rows: [[String: Any]] = []
        // 150 轮 P3：基座读取 + 合并整体进锁（writePlist 闭包形）——锁外
        // 读基座会让并发 tip 写者的键在本份合成时丢失（lost update）。
        let written = try writePlist(to: targets) {
            // 基座缺省 = 写目标自身（容器优先叠加）+ legacy 迁移种子——与
            // writeTip/removeTip 共用 mergedWriteBaseSeeded（同语义单点）；
            // 显式 base（含 []）供测试注入/隔离。
            var dict = candidates != nil
                ? mergedWriteBase(from: candidates)
                : mergedWriteBaseSeeded(defaultTargets: targets)

            var existing = (dict["hooks"] as? [[String: Any]]) ?? []
            let knownUUIDs = Set(knownHooks.map(\.uuid))
            // 扩展字段保全（136 轮体检 P1）：knownHooks 行的 uuid = wechat.dylib
            // 的 LC_UUID，与实验派生行**必然同源**——行上的 clone_*/锚字段是
            // 已知表不产出的研究面数据。此前按 uuid 去重替换会把增强行整个
            // 换成 pristine 行：任何一次 `runtime hooks` / `runtime install`
            // 都静默抹掉全部克隆字段（本机 270135 行 11-01 手工写入后从未跑过
            // 同步才存活——下次装机即丢）。修法：替换前捕获旧行键值；pristine
            // 行**没有的键**才回植（新旧都有 = 新表胜出，与 locate --append
            // 溯源刷新同哲学——管理面新知识优先，研究面独有数据不丢）。
            var extensions: [String: [String: Any]] = [:]
            for row in existing where (row["uuid"] as? String).map(knownUUIDs.contains) ?? false {
                guard let uuid = row["uuid"] as? String else { continue }
                extensions[uuid, default: [:]].merge(row) { _, new in new }
            }
            existing.removeAll { ($0["uuid"] as? String).map(knownUUIDs.contains) ?? false }
            let encoder = JSONEncoder()
            for hook in knownHooks {
                let data = try encoder.encode(hook)
                var fresh = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
                if let uuid = fresh["uuid"] as? String, let old = extensions[uuid] {
                    for (k, v) in old where fresh[k] == nil { fresh[k] = v }
                }
                existing.append(fresh)
            }
            dict["hooks"] = existing
            rows = existing   // 锁内产物带出（回读映射在锁外做，无并发面）
            return dict
        }
        hooksLastWrittenTargets = written   // 141 轮 P3：CLI 侧只报实际写成的份
        return rows.map { row in
            // 合并产物回读为 HookRow 只为计数/展示；不合法的自定义行会被
            // dylib 丢弃（宁可不挂也不挂错），这里不因此失败。
            (try? JSONDecoder().decode(HookRow.self, from: JSONSerialization.data(withJSONObject: row)))
                ?? HookRow(build: (row["build"] as? String) ?? "?",
                           uuid: (row["uuid"] as? String) ?? "?",
                           arch: (row["arch"] as? String) ?? "x86_64",
                           hook_off: (row["hook_off"] as? String) ?? "0",
                           msg_arg: (row["msg_arg"] as? Int) ?? 1,
                           xml_sso_off: (row["xml_sso_off"] as? Int) ?? 0,
                           expected: (row["expected"] as? String) ?? "",
                           func_size: row["func_size"] as? Int,
                           anchor_va: row["anchor_va"] as? String,
                           anchor_bytes: row["anchor_bytes"] as? String,
                           clone_hook_off: row["clone_hook_off"] as? String,
                           clone_expected: row["clone_expected"] as? String,
                           clone_func_size: row["clone_func_size"] as? Int,
                           clone_svc_vtable: row["clone_svc_vtable"] as? String,
                           clone_rd_lookup: row["clone_rd_lookup"] as? String,
                           clone_rd_lookup_fs: row["clone_rd_lookup_fs"] as? Int,
                           clone_rd_lookup_head: row["clone_rd_lookup_head"] as? String,
                           clone_rd_wrap: row["clone_rd_wrap"] as? String,
                           clone_rd_getter: row["clone_rd_getter"] as? String,
                           clone_rd_x2single: row["clone_rd_x2single"] as? String,
                           clone_rd_x2desc: row["clone_rd_x2desc"] as? String,
                           clone_rd_x2ctx: row["clone_rd_x2ctx"] as? String,
                           clone_rd_key_slot: row["clone_rd_key_slot"] as? String,
                           clone_rd_wrap_head: row["clone_rd_wrap_head"] as? String,
                           clone_rd_getter_head: row["clone_rd_getter_head"] as? String,
                           clone_rd_x2single_head: row["clone_rd_x2single_head"] as? String,
                           clone_rd_x2ctx_head: row["clone_rd_x2ctx_head"] as? String,
                           clone_rd_keyctor: row["clone_rd_keyctor"] as? String,
                           clone_rd_keyctor_fs: row["clone_rd_keyctor_fs"] as? Int,
                           clone_rd_keyctor_head: row["clone_rd_keyctor_head"] as? String,
                           clone_ins_ctor: row["clone_ins_ctor"] as? String,
                           clone_ins_ctor_fs: row["clone_ins_ctor_fs"] as? Int,
                           clone_ins_ctor_head: row["clone_ins_ctor_head"] as? String,
                           clone_ins_amr: row["clone_ins_amr"] as? String,
                           clone_ins_amr_fs: row["clone_ins_amr_fs"] as? Int,
                           clone_ins_amr_head: row["clone_ins_amr_head"] as? String,
                           clone_ins_msg_vt: row["clone_ins_msg_vt"] as? String,
                           clone_ins_pub_vt: row["clone_ins_pub_vt"] as? String,
                           clone_cm_hook_off: row["clone_cm_hook_off"] as? String,
                           clone_cm_expected: row["clone_cm_expected"] as? String)
        }
    }
}
