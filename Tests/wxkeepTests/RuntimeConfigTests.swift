import Testing

/// 142 P0 回归锁：配置写锁真互斥（141 版 createFile 非 O_EXCL 的复活面）。
/// 单线程确定性设计（142 首版双线程+信号量在 Swift Testing 协作池上死锁
/// 的教训入册）：持锁窗内的二次获取必须被拒（M28 变异 = O_EXCL 摘除后
/// 二次获取成功即红）；释放后重取成功（退锁语义）。
@Test func configWriteLockIsMutuallyExclusive() throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("wxkeep-locktest-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    var reentered = false
    try RuntimeConfig.withConfigWriteLock(at: dir, waitLimit: 5, staleLimit: 60) {
        do {
            _ = try RuntimeConfig.withConfigWriteLock(at: dir, waitLimit: 0.3, staleLimit: 60) {
                reentered = true
            }
        } catch { /* 预期：EEXIST 重试到 waitLimit 超时——互斥的本体证据 */ }
    }
    #expect(!reentered, "持锁期间二次获取必须被拒（锁无互斥）")
    // 释放后可重新获取（锁文件已清——退锁语义）
    try RuntimeConfig.withConfigWriteLock(at: dir, waitLimit: 5, staleLimit: 60) {}
}

import Foundation
@testable import wxkeep
@testable import WxkeepRuntime

/// RuntimeConfig.mergeKnownHooks：runtime.json 的 hooks 管理段合并语义。
/// 关键不变量：未知 uuid 的既有行保留（update-data 下发的新构建行不被旧
/// 工具回退）、已知 uuid 行被替换、用户键（tip_text 等）原样透传。
struct RuntimeConfigTests {

    private func tmpConfigPath() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-rtcfg-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("runtime.json")
    }

    @Test func mergeIntoMissingFileCreatesManagedSection() throws {
        let url = tmpConfigPath()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let rows = try RuntimeConfig.mergeKnownHooks(into: [url])
        #expect(rows.count == RuntimeConfig.knownHooks.count)
        #expect(rows.contains { $0.build == "270099" && $0.hook_off == "0x537db40" })

        // 落盘形态：hooks 在场且可回读（含 270099 实流行）
        let dict = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), options: [], format: nil) as? [String: Any]
        let hooks = dict?["hooks"] as? [[String: Any]]
        #expect(hooks?.count == RuntimeConfig.knownHooks.count)
        #expect(hooks?.contains { ($0["uuid"] as? String) == "97e21436-abda-3b79-bec0-ef2653c6b423" } == true)
        #expect(hooks?.contains { ($0["hook_off"] as? String) == "0x537db40" } == true)
    }

    @Test func mergePreservesUserKeysAndUnknownRows() throws {
        let url = tmpConfigPath()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        // 预置：用户文案 + 一行“未来构建”的 hooks 行（uuid 未知）+ 一行旧版 270099 行
        let future = RuntimeConfig.HookRow(
            build: "271000", uuid: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeffff0000",
            arch: "arm64", hook_off: "0x4000000", msg_arg: 1, xml_sso_off: 0x140,
            expected: "FD7BBFA9FD6F01A9F85FBCA9F44F02A9")
        let stale270099 = RuntimeConfig.HookRow(
            build: "270099", uuid: "97e21436-abda-3b79-bec0-ef2653c6b423",
            arch: "x86_64", hook_off: "0xDEADBEEF", msg_arg: 1, xml_sso_off: 0x130,
            expected: "AABBCCDDEEFF001122334455")
        var dict: [String: Any] = ["tip_text": "我的文案", "rewrite_self": true]
        let enc = JSONEncoder()
        dict["hooks"] = [try JSONSerialization.jsonObject(with: enc.encode(future)),
                         try JSONSerialization.jsonObject(with: enc.encode(stale270099))]
            as? [[String: Any]]
        try JSONSerialization.data(withJSONObject: dict).write(to: url)

        let rows = try RuntimeConfig.mergeKnownHooks(into: [url])
        // 旧 270099 行被替换为 knownHooks 版本（全表重写），future 行保留
        #expect(rows.count == RuntimeConfig.knownHooks.count + 1)
        #expect(rows.first { $0.build == "270099" }?.hook_off == "0x537db40")
        #expect(rows.contains { $0.uuid == future.uuid && $0.hook_off == future.hook_off })

        // 用户键透传
        let back = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), options: [], format: nil) as? [String: Any]
        #expect(back?["tip_text"] as? String == "我的文案")
        #expect(back?["rewrite_self"] as? Bool == true)
    }

    @Test func mergeIsIdempotent() throws {
        let url = tmpConfigPath()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        _ = try RuntimeConfig.mergeKnownHooks(into: [url])
        let first = try Data(contentsOf: url)
        _ = try RuntimeConfig.mergeKnownHooks(into: [url])
        #expect(try Data(contentsOf: url) == first)
    }

    /// marker 候选序（77 续对偶修复）：序 = dylib 写序，第 2 位必须是微信
    /// 沙盒容器的 legacy Application Support（沙盒 Group 写被拒时的回落位），
    /// 第 3 位 = 真实 home 的 legacy 位（非沙盒宿主）。
    @Test func markerURLsOrderMatchesDylibWriteOrder() {
        let urls = RuntimeConfig.markerURLs
        #expect(urls.count == 3)
        #expect(urls[0].path.contains("Group Containers/\(RuntimeConfig.appGroupID)/wxkeep/runtime.marker"))
        #expect(urls[1].path.contains(
            "Containers/\(RuntimeConfig.wechatContainerBundleID)/Data/Library/Application Support/wxkeep/runtime.marker"))
        #expect(urls[2].path == FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/wxkeep/runtime.marker").path)
    }

    /// readMarkerText 按候选序探查：首位缺失时必须落到次位——沙盒微信场景
    /// （Group 无 marker、容器 legacy 位有）status/doctor 不再「无记录」。
    @Test func readMarkerTextFallsThroughCandidates() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-mk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let miss = dir.appendingPathComponent("missing.marker")
        let hit = dir.appendingPathComponent("hit.marker")
        try "loaded ts=1 mr2=hook-armed status=8 enc=2".write(to: hit, atomically: true, encoding: .utf8)
        #expect(RuntimeConfig.readMarkerText(at: [miss, hit]) == "loaded ts=1 mr2=hook-armed status=8 enc=2")
        #expect(RuntimeConfig.readMarkerText(at: [miss]) == nil)
        #expect(RuntimeConfig.readMarkerText(at: []) == nil)
    }

    /// HookRow wire format（77 续②补键名漂移修复锁）：mergeKnownHooks 经
    /// JSONEncoder 写 runtime.json，新字段的 wire 键必须是 snake_case
    /// （dylib hook_row_parse 读 func_size/anchor_va/anchor_bytes）——合成键
    /// 会写成 camelCase 而门静默失效（68 轮 verify_variants 同坑）。
    @Test func hookRowWireKeysAreSnakeCase() throws {
        let row = RuntimeConfig.HookRow(
            build: "270100", uuid: "0b9929bb-e55e-3513-b439-32375760bca2",
            arch: "arm64", hook_off: "0x4bc4d34", msg_arg: 1, xml_sso_off: 0,
            expected: "F85FBCA9F65701A9F44F02A9FD7B03A9",
            func_size: 4380, anchor_va: "0x4bc4e00", anchor_bytes: "AABB")
        let obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(row)) as! [String: Any]
        #expect(obj["func_size"] as? Int == 4380)
        #expect(obj["anchor_va"] as? String == "0x4bc4e00")
        #expect(obj["anchor_bytes"] as? String == "AABB")
        #expect(obj["funcSize"] == nil, "合成键 camelCase 混入 wire format = dylib 读不到")
        // 解码回读（update-data 旧数据含新键时的兼容面）
        let back = try JSONDecoder().decode(RuntimeConfig.HookRow.self, from: JSONEncoder().encode(row))
        #expect(back == row)
    }

    /// funcSize 数据契约（77 续②补 16 行；⑫zsbai 三构建回填至 22 行；
    /// 123 轮 4.2.0 线补齐至 44 行；135 轮补 270352 至 46 行；139 轮补
    /// 270353+270385-389 至 56 行；143 轮补 270390 至 58 行；145 轮补
    /// 270601/270604 至 62 行）：带门行值域合法、家族值分代恒定（主代
    /// x64=5216/arm64=4380；gen4 变代 270389/270390 x64=5184/arm64=4452；
    /// gen5 变代 270601/270604/270605 x64=3472/arm64=2608——4.2.1 函数体大重排
    /// x64 序言变代 554889E541574156415453，pristine 切片三重校验派生——
    /// hook_off 必为 FUNCTION_STARTS 起点、切片 UUID 与行一致、距离=到
    /// 下一函数起点）。
    @Test func knownHooksFuncSizeContract() {
        // 150 轮 SSOT 收敛（150 轮四路深审 P3）：分代/全集构建名单点维护，
        // 行数断言派生自集合（此前 5 处散布数字随每次 day-0 手工同步）。
        // gen5 = 4.2.1 线（145 轮 270601/604/605 + 150 轮 270641-645/270688-690
        // + 151 轮 270691 + 153 轮 270692）+ 4.2.2 线（153 轮 270851/270852，
        // gen5 几何跨营销线恒等）。
        let gen5Builds: Set<String> = ["270601", "270604", "270605",
                                       "270641", "270642", "270643", "270644",
                                       "270645", "270688", "270689", "270690",
                                       "270691", "270692", "270851", "270852"]
        let gen4Builds: Set<String> = ["270389", "270390"]
        let gated = RuntimeConfig.knownHooks.filter { $0.func_size != nil }
        #expect(gated.count == 88, "本地有 pristine 切片的 44 构建 × 双架构应全带门")
        let inRange = gated.allSatisfy { row in
            let v = row.func_size!
            return v > 0 && v <= 1 << 21
        }
        #expect(inRange, "C 侧 func_size 门值域（0, 2MB]")
        // 分代家族锁：主代值恒定；gen4 变代值只许出现在 270389/270390；
        // gen5 变代值只许出现在 4.2.1 线
        let x64 = gated.filter { $0.arch == "x86_64" }
        let arm64 = gated.filter { $0.arch == "arm64" }
        let mainGen = gated.filter { !gen4Builds.contains($0.build) && !gen5Builds.contains($0.build) }
        let gen4 = gated.filter { gen4Builds.contains($0.build) }
        let gen5 = gated.filter { gen5Builds.contains($0.build) }
        #expect(mainGen.allSatisfy { $0.func_size == ($0.arch == "x86_64" ? 5216 : 4380) })
        #expect(gen4.allSatisfy { $0.func_size == ($0.arch == "x86_64" ? 5184 : 4452) })
        #expect(gen5.allSatisfy { $0.func_size == ($0.arch == "x86_64" ? 3472 : 2608) })
        // gen5 x64 序言变代锁（叶子化：push r13/r15 消失）
        #expect(gen5.filter { $0.arch == "x86_64" }.allSatisfy {
            $0.expected == "554889E54157415641545348" })
        #expect(x64.count == 44 && arm64.count == 44)
        let builds = Set(gated.map { row in row.build })
        let want = Set(["270094", "270097", "270099",
                        "270100", "270101", "270102",
                        "270131", "270132", "270133", "270134", "270135",
                        // 4.2.0 线（123 轮补齐；270347 无归档=CDN 缺口；
                        // 270352 于 135 轮补齐；270353+270385-389 于
                        // 139 轮补齐；270390 于 143 轮补齐）
                        "270340", "270341", "270342", "270343", "270344",
                        "270345", "270346", "270348", "270349",
                        "270350", "270351", "270352",
                        "270353", "270385", "270386", "270387", "270389",
                        "270390"])
            .union(gen5Builds)   // 4.2.1 线（145/150 轮 day-0，SSOT 单点）
        #expect(builds == want)
    }

    /// knownHooks 表结构契约（77 续⑮）：编译期表是 runtime.json hooks 行的
    /// 唯一来源（install/hooks 全量写入），表自身的形态错误会让 dylib 侧
    /// hook_row_parse **静默丢行**（宁可不挂也不挂错）——丢行 = 该构建 hook
    /// 永不武装且无任何报错。把 dylib 侧接受域镜像成 Swift 侧断言，行加错
    /// 在编译期测试即红，而不是装机后「未武装」排障：
    /// - 44 行 = 22 构建 × {x86_64, arm64} 对称（每构建恰一行/架构）
    /// - UUID 全表唯一（身份门键）；hook_off 合法 hex 且 ∈ (0, 2^32)
    /// - msg_arg ≤ 5、xml_sso_off ≤ 0x1000（hook_row_parse 的行拒绝界）
    /// - expected 长度匹配架构（x64 12B / arm64 16B）
    /// - anchor 字段成对出现（半个锚点 = 行拒绝）
    /// M4 插入直调表 270135 现值锁（113 轮体检 P3）：R8 定案数字「值即
    /// 合同」——形态锁防不了手改笔误（0x34597c7 形态全绿），照
    /// knownHooksFuncSizeContract 家族值锁先例锁死现值。
    @Test func knownHooks270135InsertValuesLocked() {
        guard let row = RuntimeConfig.knownHooks.first(where: {
            $0.build == "270135" && $0.arch == "arm64"
        }) else {
            Issue.record("270135 arm64 行缺失"); return
        }
        #expect(row.clone_ins_ctor == "0x34597c8")
        #expect(row.clone_ins_ctor_fs == 348)
        #expect(row.clone_ins_ctor_head == "FF0305D1FC6F10A9F65711A9F44F12A9")
        #expect(row.clone_ins_amr == "0x33fd190")
        #expect(row.clone_ins_amr_fs == 2788)
        #expect(row.clone_ins_amr_head == "F85FBCA9F65701A9F44F02A9FD7B03A9")
        #expect(row.clone_ins_msg_vt == "0x9f24930")
        #expect(row.clone_ins_pub_vt == nil, "270135 现役=探针-only（pub_vt 待 clpub 证据派生）")
        // R14 cm 第三挂点对
        #expect(row.clone_cm_hook_off == "0x31a96d8")
        #expect(row.clone_cm_expected == "FC6FBCA9F65701A9F44F02A9FD7B03A9")
        // x2desc 真值锁（140 轮实弹教训：本行 SSOT 旧值经 install merge
        // 「新表胜出」覆盖 runtime.json 的真值修复——改错这里=全机器回退）
        #expect(row.clone_rd_x2desc == "0xa3dea24",
                "138 轮重派生真值（0xa3de0a70=超图转写事故，禁回退）")
        // 136 身份门头锚四件套
        #expect(row.clone_rd_wrap_head == "FF0301D1F44F02A9FD7B03A9FDC30091")
        #expect(row.clone_rd_getter_head == "F44FBEA9FD7B01A9FD430091F40300AA")
        #expect(row.clone_rd_x2single_head == "F44FBEA9FD7B01A9FD430091080040F9")
        #expect(row.clone_rd_x2ctx_head == "080040F9280300B4090140F92A0D0012")
    }

    @Test func knownHooksTableContract() {
        let rows = RuntimeConfig.knownHooks
        #expect(rows.count == 110, "4.1.15 全家族（除未发布 270087/092）+ 270131-135 + 4.2.0 线 270340-353+270385-390 + 4.2.1 线 270601/604/605（145/149 轮）+ 270641-645/270688-690（150 轮 day-0 批量）+ 270691（151 轮）+ 270692 与 4.2.2 线 270851/270852（153 轮 day-0）× 双架构")
        // 每构建恰好双架构各一行
        var byBuild: [String: Set<String>] = [:]
        for row in rows { byBuild[row.build, default: []].insert(row.arch) }
        #expect(byBuild.count == 55)
        #expect(byBuild.values.allSatisfy { $0 == ["x86_64", "arm64"] })
        // UUID 唯一 + 形制（dylib uuid_str_valid：36 字符连字符小写 hex）
        let uuids = rows.map(\.uuid)
        #expect(Set(uuids).count == rows.count, "UUID 重复 = 身份门歧义")
        #expect(uuids.allSatisfy { $0.count == 36 && $0.allSatisfy { c in
            c == "-" || c.isHexDigit && !c.isUppercase } })
        // hook_row_parse 的行拒绝界（越界行被静默丢弃）
        #expect(rows.allSatisfy { row in
            guard row.hook_off.hasPrefix("0x"),
                  let va = UInt64(row.hook_off.dropFirst(2), radix: 16)
            else { return false }
            return va > 0 && va < (1 << 32)
        }, "hook_off 必须是 (0, 2^32) 内的 0x hex——strtoull 解析失败的行 dylib 侧整行丢弃")
        #expect(rows.allSatisfy { $0.msg_arg >= 1 && $0.msg_arg <= 5 && $0.xml_sso_off <= 0x1000 })
        #expect(rows.allSatisfy { row in
            let want = row.arch == "arm64" ? 32 : 24   // hex 字符数 = 16B / 12B
            return row.expected.count == want && row.expected.allSatisfy(\.isHexDigit)
        }, "expected 长度/字符必须匹配架构——parse_hex 产出长度不符即整行拒绝")
        #expect(rows.allSatisfy { ($0.anchor_va != nil) == ($0.anchor_bytes != nil) },
                "anchor_va/anchor_bytes 必须成对——半个锚点字段整行拒绝")
        // R6 读路径直调表（111 轮）：九字段成组——任一在场则全组完整且形制
        // 合法（hex/16B 头锚/fs 界），否则 dylib 侧整行拒绝（该构建 hook
        // 静默不武装）。现役仅 270135 arm64 携带。
        for row in rows {
            let rdFields: [String?] = [row.clone_rd_lookup, row.clone_rd_wrap,
                                       row.clone_rd_getter, row.clone_rd_x2single,
                                       row.clone_rd_x2desc, row.clone_rd_x2ctx,
                                       row.clone_rd_key_slot]
            let anyPresent = rdFields.contains { $0 != nil }
                || row.clone_rd_lookup_fs != nil || row.clone_rd_lookup_head != nil
            if !anyPresent { continue }
            #expect(row.arch == "arm64", "rd 组仅 arm64（x64 行带字段=坏行）")
            #expect(row.clone_rd_lookup_fs != nil && row.clone_rd_lookup_head != nil,
                    "rd 组身份门字段必选（\(row.build)）")
            #expect(row.clone_rd_lookup_head?.count == 32
                    && row.clone_rd_lookup_head?.allSatisfy(\.isHexDigit) == true,
                    "lookup 头锚恰 16B hex（\(row.build)）")
            for f in rdFields {
                #expect(f?.hasPrefix("0x") == true, "rd 组 hex 字段必须 0x 前缀（\(row.build)）")
                #expect(f.flatMap { UInt64($0.dropFirst(2), radix: 16) } != nil,
                        "rd 组 hex 必须可解析（\(row.build)）")
            }
        }
        // R14 cm 对：成对出现且仅 arm64（克隆对同纪律）
        for row in rows {
            let cmAny = row.clone_cm_hook_off != nil || row.clone_cm_expected != nil
            if cmAny {
                #expect(row.clone_cm_hook_off != nil && row.clone_cm_expected != nil,
                        "cm 对缺一（\(row.build)）")
                #expect(row.arch == "arm64", "cm 对仅 arm64（\(row.build)）")
            }
        }
        // M4 插入直调表（113 轮 R8）：七字段成组（ctor/amr 各带 fs+head 双
        // 身份门 + msg_vt），pub_vt 可选。现役仅 270135 arm64 携带（探针-only
        // 形态——不带 pub_vt）。
        for row in rows {
            let insFields: [String?] = [row.clone_ins_ctor, row.clone_ins_amr,
                                        row.clone_ins_msg_vt]
            let anyPresent = insFields.contains { $0 != nil }
                || row.clone_ins_ctor_fs != nil || row.clone_ins_ctor_head != nil
                || row.clone_ins_amr_fs != nil || row.clone_ins_amr_head != nil
            if !anyPresent {
                // pub_vt 单独在场而组不在场 = 认证门脱离组（dylib 侧整行拒绝）
                #expect(row.clone_ins_pub_vt == nil,
                        "pub_vt 不得脱离 ins 组单独出现（\(row.build)）")
                continue
            }
            #expect(row.arch == "arm64", "ins 组仅 arm64（x64 行带字段=坏行）")
            #expect(row.clone_ins_ctor_fs != nil && row.clone_ins_ctor_head != nil
                    && row.clone_ins_amr_fs != nil && row.clone_ins_amr_head != nil,
                    "ins 组身份门字段必选（\(row.build)）")
            #expect(row.clone_ins_ctor_head?.count == 32
                    && row.clone_ins_ctor_head?.allSatisfy(\.isHexDigit) == true
                    && row.clone_ins_amr_head?.count == 32
                    && row.clone_ins_amr_head?.allSatisfy(\.isHexDigit) == true,
                    "ctor/amr 头锚恰 16B hex（\(row.build)）")
            for f in insFields.compactMap({ $0 }) + [row.clone_ins_pub_vt].compactMap({ $0 }) {
                #expect(f.hasPrefix("0x"), "ins 组 hex 字段必须 0x 前缀（\(row.build)）")
                #expect(UInt64(f.dropFirst(2), radix: 16) != nil,
                        "ins 组 hex 必须可解析（\(row.build)）")
            }
        }
    }
}

/// 端到端格式回归：mergeKnownHooks 落盘的文件必须被 dylib 生产路径
/// （dictionaryWithContentsOfFile 的 plist 语义）解析——锁死
/// 「CLI 写 JSON / dylib 读 plist」的跨格式静默回落（2026-09-19 实测
/// 旧行为：runtime install 的 hooks 写入对 plist 存量文件直接失败，
/// dylib 连 tip_text 一起丢）。
extension RuntimeConfigTests {
    @Test func mergedFileIsReadableByDylibProductionPath() throws {
        let url = tmpConfigPath()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        // 预置 plist 形态的存量文件（用户已配置的 tip_text）
        let existing: [String: Any] = ["tip_text": "⚠️ 已拦截撤回 · 原文已保留"]
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: existing, format: .xml, options: 0)
        try plistData.write(to: url)

        _ = try RuntimeConfig.mergeKnownHooks(into: [url])

        // 落盘仍是 plist（XML 头），且 dylib 生产路径能读到全部行 + tip
        let head = try String(contentsOf: url, encoding: .utf8)
        #expect(head.contains("<!DOCTYPE plist"))
        let path = url.path.withCString { p -> Int32 in
            wxkeep_runtime_test_load_config_file(p)
        }
        #expect(path == Int32(RuntimeConfig.knownHooks.count),
                "dylib 生产路径必须读到全部 knownHooks 行（got \(path)）")
        let tipLen = Int(wxkeep_runtime_test_tip_len())
        #expect(tipLen == "⚠️ 已拦截撤回 · 原文已保留".utf8.count)
    }
}

/// dylibSearchOrder：runtime dylib 解析序（显式 > env > brew lib > exe 同目录 > .build）。
/// brew 用户流程（Cellar lib 命中）是 0.2.0 分发的关键路径，锁死顺序防回归。
extension RuntimeConfigTests {
    @Test func dylibSearchOrderPrefersExplicitThenBrewLib() {
        let order = Wxkeep.RuntimeCommand.dylibSearchOrder(
            explicit: "/explicit/lib.dylib", env: "/env/lib.dylib",
            exePath: "/usr/local/Cellar/wxkeep/0.2.0/bin/wxkeep", cwd: "/tmp")
        #expect(order.count == 5)
        #expect(order[0] == "/explicit/lib.dylib")
        #expect(order[1] == "/env/lib.dylib")
        #expect(order[2] == "/usr/local/Cellar/wxkeep/0.2.0/lib/libwxkeep_runtime.dylib",
                "brew 布局：符号链接解析到 Cellar 后取 ../lib")
        #expect(order[3] == "/usr/local/Cellar/wxkeep/0.2.0/bin/libwxkeep_runtime.dylib")
        #expect(order[4] == "/tmp/.build/release/libwxkeep_runtime.dylib")
    }

    @Test func dylibSearchOrderSkipsEmptyExplicitAndEnv() {
        let order = Wxkeep.RuntimeCommand.dylibSearchOrder(
            explicit: nil, env: "",
            exePath: "/opt/cli/wxkeep", cwd: "/work")
        #expect(order.count == 3)
        #expect(order[0] == "/opt/lib/libwxkeep_runtime.dylib")
    }
}

/// `wxkeep runtime tip` 的校验与读写（0.2.0 实机验证的渲染契约，ROADMAP ㉒）：
/// 文案必须保持官方骨架 `"…" 撤回了一条消息`，总长 ≤ ~31B，`<>&` 剥除。
extension RuntimeConfigTests {

    @Test func tipValidationAcceptsVerifiedSkeleton() {
        let (n, v) = RuntimeConfig.validateTip("\"⚠️\" 撤回了一条消息")
        #expect(n == "\"⚠️\" 撤回了一条消息")
        if case .ok = v {} else { Issue.record("verified form must pass clean") }
    }

    @Test func tipValidationAcceptsFromPlaceholder() {
        // 纯 {from} 形态：展开后与原内文逐字节同构（昵称可解析时恒等长）
        let (_, v) = RuntimeConfig.validateTip("\"{from}\" 撤回了一条消息")
        if case .ok = v {} else { Issue.record("pure {from} form is the exact-fit form") }
    }

    @Test func tipValidationNotesMixedFromForm() {
        // ⚠️ + {from} 混合：骨架合法但展开长度随昵称增长——带告警接受
        let (_, v) = RuntimeConfig.validateTip("\"⚠️{from}\" 撤回了一条消息")
        guard case .acceptedWithNotes(let notes) = v else {
            Issue.record("mixed {from} form passes with note")
            return
        }
        #expect(notes.contains { $0.contains("{from}") })
    }

    @Test func tipValidationRejectsBrokenSkeleton() {
        // 空昵称 / 缺后缀 / 多尾巴 / 缺引号——渲染层会显示 Unsupported 占位
        for bad in ["\"\" 撤回了一条消息", "\"⚠️\" 撤回了", "\"⚠️\" 撤回了一条消息 啊",
                    "撤回了一条消息", "\"⚠️ 撤回了一条消息"] {
            if case .rejected = RuntimeConfig.validateTip(bad).1 {} else {
                Issue.record("must reject: \(bad)")
            }
        }
    }

    @Test func tipValidationRejectsOverlong() {
        // 34B 实机实证被拒（㉒ 第 2 条）——超 ~31B 的静态文案直接拒绝
        let long = "\"" + String(repeating: "警", count: 8) + "\" 撤回了一条消息"
        #expect(long.utf8.count > 31)
        if case .rejected = RuntimeConfig.validateTip(long).1 {} else {
            Issue.record("34B tip must be rejected")
        }
    }

    @Test func tipValidationStripsXmlBreakingChars() {
        let (n, v) = RuntimeConfig.validateTip("\"<a&b>\" 撤回了一条消息")
        #expect(!n.contains("<") && !n.contains(">") && !n.contains("&"))
        guard case .acceptedWithNotes(let notes) = v else {
            Issue.record("stripped skeleton still valid")
            return
        }
        #expect(notes.contains { $0.contains("剥除") })
    }

    @Test func tipWriteReadRoundTripPreservesHooks() throws {
        let url = tmpConfigPath()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        // 目标文件必须预建：mergeKnownHooks 对缺失目标会以真 home 配置为
        // 迁移种子（by design），策略键（keep_message 等）会随之渗入——
        // 本用例断言的是缺省值语义，与环境配置解耦（2026-10-28 实弹暴露）。
        let seed = try PropertyListSerialization.data(fromPropertyList: ["hooks": []],
                                                      format: .xml, options: 0)
        try seed.write(to: url)
        _ = try RuntimeConfig.mergeKnownHooks(into: [url])   // 预置 hooks 管理段

        try RuntimeConfig.writeTip(text: "\"⚠️\" 撤回了一条消息", rewriteSelf: true, at: [url])
        let tip = RuntimeConfig.readTip(at: [url])
        #expect(tip.text == "\"⚠️\" 撤回了一条消息")
        #expect(tip.rewriteSelf == true)
        #expect(tip.keepMessage == true, "未触碰 keep_message（缺省开）")
        // hooks 不被 tip 写入清掉
        let dict = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: url), options: [], format: nil) as? [String: Any]
        #expect((dict?["hooks"] as? [[String: Any]])?.count == RuntimeConfig.knownHooks.count)

        try RuntimeConfig.removeTip(at: [url])
        #expect(RuntimeConfig.readTip(at: [url]).text == nil)
        #expect(RuntimeConfig.readTip(at: [url]).rewriteSelf == true, "removeTip 只动 tip_text")
    }

    /// 123 轮 P1-1 回归锁：`runtime tip '文案' --keep off` 标准实验动作——
    /// writeTip 带 text 时 keep 必须随写（此前 CLI 分支漏传 = 开关静默丢弃、
    /// keep_message 保持缺省开 → V3 克隆实验写点链永不触发）。
    @Test func tipTextWriteCarriesKeepSwitch() throws {
        let url = tmpConfigPath()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let seed = try PropertyListSerialization.data(fromPropertyList: ["hooks": []],
                                                      format: .xml, options: 0)
        try seed.write(to: url)
        // 文案 + keep off 同写（CLI 757 行修复后的调用形态）
        try RuntimeConfig.writeTip(text: "\"⚠️\" 撤回了一条消息", rewriteSelf: nil,
                                   keep: false, at: [url])
        let tip = RuntimeConfig.readTip(at: [url])
        #expect(tip.text == "\"⚠️\" 撤回了一条消息")
        #expect(tip.keepMessage == false, "带文案写必须透传 keep（克隆实验门）")
        // 再写文案不带 keep：显式 nil 不触碰既有开关（非破坏性）
        try RuntimeConfig.writeTip(text: "新文案", rewriteSelf: nil, at: [url])
        #expect(RuntimeConfig.readTip(at: [url]).keepMessage == false,
                "keep=nil 不回改既有开关")
        #expect(RuntimeConfig.readTip(at: [url]).text == "新文案")
    }

    /// CLI 写完的 tip 文件必须是 plist 格式（dylib dictionaryWithContentsOfFile
    /// 语义；跨端到端读取回归由 mergedFileIsReadableByDylibProductionPath 锁死）
    @Test func tipWriteProducesPlist() throws {
        let url = tmpConfigPath()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try RuntimeConfig.writeTip(text: "\"⚠️\" 撤回了一条消息", rewriteSelf: nil, at: [url])
        let head = try String(contentsOf: url, encoding: .utf8)
        #expect(head.contains("<!DOCTYPE plist"))
        #expect(head.contains("tip_text"))
    }

    /// cfg_hash（V4 需求 3）：CLI 侧指纹算法与 runtime.m 的 FNV-1a 64 同构，
    /// 空文件有确定值、内容变化指纹变化（touch -r 还原 mtime 也还原不了内容）。
    @Test func configContentHashStableAndSensitive() throws {
        let url = tmpConfigPath()
        try Data().write(to: url)
        let empty = RuntimeConfig.currentConfigContentHash(at: [url])
        #expect(empty == 1_469_598_103_934_665_603)   // FNV offset basis（空输入）

        try Data("keep_message = true".utf8).write(to: url)
        let a = RuntimeConfig.currentConfigContentHash(at: [url])
        #expect(a != empty && a != nil)

        try Data("keep_message = false".utf8).write(to: url)
        let b = RuntimeConfig.currentConfigContentHash(at: [url])
        #expect(b != a)   // 一字节之差指纹必变
        try FileManager.default.removeItem(at: url)
        #expect(RuntimeConfig.currentConfigContentHash(at: [url]) == nil)   // 不可读 = nil
    }

    // MARK: - 98 轮：双路径面（Group + 微信沙盒容器 AS）回归

    /// 双写收敛：writeTip 双目标各落一份同内容；基座分歧键按「容器优先」
    /// 裁决——Group 陈旧 keep=false 不得覆盖容器在役 keep=true（灾难方向
    /// 防线，98 轮实弹前的手工镜像即为此）。
    @Test func dualWriteConvergesAndContainerWins() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-cfgtest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let group = dir.appendingPathComponent("group.json")
        let container = dir.appendingPathComponent("container.json")
        let enc = try PropertyListSerialization.data(fromPropertyList:
            ["keep_message": false, "tip_text": "旧"], format: .xml, options: 0)
        try enc.write(to: group)
        try PropertyListSerialization.data(fromPropertyList:
            ["keep_message": true, "hooks": [["build": "270135"]]],
            format: .xml, options: 0).write(to: container)

        let written = try RuntimeConfig.writeTip(
            text: "\"⚠️\" 撤回了一条消息", rewriteSelf: nil,
            at: [group, container])   // 基座缺省=targets（容器优先叠加）
        #expect(written.count == 2)

        for u in [group, container] {
            let d = try PropertyListSerialization.propertyList(
                from: Data(contentsOf: u), options: [], format: nil) as? [String: Any]
            #expect(d?["keep_message"] as? Bool == true,
                    "容器优先：Group 陈旧 keep=false 不得外溢")
            #expect(d?["tip_text"] as? String == "\"⚠️\" 撤回了一条消息")
            #expect((d?["hooks"] as? [[String: Any]])?.count == 1, "基座键透传")
        }
    }

    /// 读回落序：Group 缺失时读容器 AS（ad-hoc 装机的进程真读形态）。
    @Test func readTipFallsBackToContainer() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-cfgtest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let missing = dir.appendingPathComponent("absent.json")
        let container = dir.appendingPathComponent("container.json")
        try PropertyListSerialization.data(fromPropertyList:
            ["tip_text": "\"{from}\" 撤回了一条消息", "keep_message": true],
            format: .xml, options: 0).write(to: container)

        let tip = RuntimeConfig.readTip(at: [missing, container])
        #expect(tip.text == "\"{from}\" 撤回了一条消息")
        #expect(tip.keepMessage == true)
    }

    /// status 漂移面：marker 指纹对上任一候选即一致（进程读 Group 或容器
    /// AS 都算）；全部不匹配才算漂移。
    @Test func contentHashesCoverEveryCandidate() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-cfgtest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.json")
        let b = dir.appendingPathComponent("b.json")
        try Data("keep=true".utf8).write(to: a)
        try Data("keep=false".utf8).write(to: b)

        let hashes = RuntimeConfig.configContentHashes(at: [a, b])
        #expect(hashes.count == 2)
        #expect(hashes[0].url == a)   // 候选序保持
        #expect(hashes[0].hash != hashes[1].hash)
        #expect(RuntimeConfig.currentConfigContentHash(at: [a, b]) == hashes[0].hash)
        #expect(RuntimeConfig.configContentHashes(at: [dir.appendingPathComponent("x.json")]).isEmpty)
    }
}

/// 93 轮：能力探针纯函数——输出解析/判定/entitlements 过滤。
/// 背景：T4/T5 三轮机械工程的根因是「机制工程先于机制探针」——探针把
/// go/no-go 提前到 install 之前，这里锁死判定语义。
struct WxProbeTests {
    @Test func probeOutputParsing() {
        let out = "mprotect_direct=13\nremap_cow=4\njit_write=0\n"
        let p = Wxkeep.RuntimeCommand.parseProbeOutput(out)
        #expect(p.mprotect == 13)
        #expect(p.remap == 4)
        #expect(p.jit == 0)
        let empty = Wxkeep.RuntimeCommand.parseProbeOutput("garbage")
        #expect(empty.mprotect == nil && empty.remap == nil && empty.jit == nil)
    }

    @Test func probeVerdictSemantics() {
        // 可武装 = 既有签名代码页存在可写化路径（mprotect 或 remap 任一为 0）
        #expect(Wxkeep.RuntimeCommand.probeVerdict(mprotect: 0, remap: 4) == "writable")
        #expect(Wxkeep.RuntimeCommand.probeVerdict(mprotect: 13, remap: 0) == "writable")
        #expect(Wxkeep.RuntimeCommand.probeVerdict(mprotect: 13, remap: 4) == "blocked")
        // 缺项（探针运行异常）= 不可判定，不是 blocked（保守——让装后 marker 定案）
        #expect(Wxkeep.RuntimeCommand.probeVerdict(mprotect: nil, remap: 4) == "inconclusive")
        #expect(Wxkeep.RuntimeCommand.probeVerdict(mprotect: nil, remap: nil) == "inconclusive")
    }

    @Test func csOnlyEntitlementFilter() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>com.apple.application-identifier</key><string>5A4RE8SF68.com.tencent.xinWeChat</string>
        <key>com.apple.security.app-sandbox</key><true/>
        <key>com.apple.security.cs.allow-jit</key><true/>
        <key>com.apple.security.cs.disable-library-validation</key><true/>
        <key>com.apple.security.get-task-allow</key><true/>
        <key>com.apple.security.application-groups</key><array><string>5A4RE8SF68.x</string></array>
        </dict></plist>
        """
        let filtered = try #require(Wxkeep.RuntimeCommand.csOnlyEntitlements(xml))
        #expect(filtered.contains("allow-jit"))
        #expect(filtered.contains("disable-library-validation"))
        #expect(filtered.contains("get-task-allow"))
        #expect(!filtered.contains("app-sandbox"))
        #expect(!filtered.contains("application-identifier"))
        #expect(!filtered.contains("application-groups"))
        // 全被剥光的极端 = nil（调用方回落无 entitlements 重签）
        let bare = """
        <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
        <key>com.apple.security.app-sandbox</key><true/></dict></plist>
        """
        #expect(Wxkeep.RuntimeCommand.csOnlyEntitlements(bare) == nil)
    }
}

// MARK: - 102 轮：双份分歧检测对 hooks 行做实质比较（同条数不同内容此前漏报）

extension RuntimeConfigTests {
    private func writePlist(_ dict: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: url)
    }

    @Test func divergenceDetectsSameCountDifferentContentHooks() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-div-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("group.json")
        let b = dir.appendingPathComponent("container.json")

        // 同 uuid 同条数、hook_off 不同（手改旧份的形态）——按 count 判等漏报
        try writePlist(["hooks": [["uuid": "u1", "build": "270100", "arch": "arm64",
                                  "hook_off": "0x100"]]], to: a)
        try writePlist(["hooks": [["uuid": "u1", "build": "270100", "arch": "arm64",
                                  "hook_off": "0x200"]]], to: b)
        #expect(RuntimeConfig.configDivergenceDescription(at: [a, b]) != nil,
                "同条数不同内容的 hooks 表必须报分歧")

        // 内容一致 → 不报
        try writePlist(["hooks": [["uuid": "u1", "build": "270100", "arch": "arm64",
                                  "hook_off": "0x100"]]], to: b)
        #expect(RuntimeConfig.configDivergenceDescription(at: [a, b]) == nil)
    }

    /// tilde 展开单点（PathUtil）：引号传入的 ~/ 路径展开后再落盘/校验。
    @Test func pathUtilExpandsTildePrefix() {
        let expanded = PathUtil.expandTilde("~/wxkeep-test-102")
        #expect(!expanded.hasPrefix("~"))
        #expect(expanded.hasPrefix("/"))
        #expect(PathUtil.expandTilde("/absolute/path") == "/absolute/path")
        #expect(PathUtil.expandTilde(nil as String?) == nil)
    }
}

extension RuntimeConfigTests {
    /// V3-M2：writeCloneMessage 写链往返（mergedWriteBaseSeeded 真源收敛，
    /// 既有键原样保留）。
    @Test func writeCloneMessageRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-clonecfg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent("runtime.json")
        _ = try RuntimeConfig.writeCloneMessage(true, at: [target])
        var d = try PropertyListSerialization.propertyList(from: Data(contentsOf: target), format: nil) as! [String: Any]
        #expect(d["clone_message"] as? Bool == true)
        // 第二写不丢既有键（tip 同链语义）
        _ = try RuntimeConfig.writeTip(text: "「⚠️」撤回了一条消息", rewriteSelf: nil, at: [target])
        _ = try RuntimeConfig.writeCloneMessage(false, at: [target])
        d = try PropertyListSerialization.propertyList(from: Data(contentsOf: target), format: nil) as! [String: Any]
        #expect(d["clone_message"] as? Bool == false)
        #expect(d["tip_text"] as? String == "「⚠️」撤回了一条消息")
    }
}

extension RuntimeConfigTests {
    // MARK: - 136 轮：扩展字段保全（P1）+ rd 头锚字段透传

    /// P1 回归锁：knownUUID 行上的研究面字段（clone_*/锚——knownHooks 不
    /// 产出的键）必须在 uuid 去重替换后**存活**。此前任何一次 mergeKnownHooks
    /// （runtime hooks / runtime install 都调）会把增强行整个换成 pristine
    /// 行——本机 270135 克隆字段靠「装完后再手写、不再跑 sync」侥幸存活，
    /// 下次装机即静默全丢。新语义：pristine 行没有的键回植；新旧都有 = 新
    /// 表胜出（locate --append 溯源刷新同哲学）。
    @Test func mergePreservesResearchFieldsOnKnownUUIDRows() throws {
        let url = tmpConfigPath()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        // 旧 270099 行：hook_off 故意写错值（模拟手改/研究态），带全套克隆字段
        var stale: [String: Any] = [
            "build": "270099",
            "uuid": "97e21436-abda-3b79-bec0-ef2653c6b423",
            "arch": "x86_64",
            "hook_off": "0xDEADBEEF",            // 与 knownHooks 不同 → 新表胜出
            "msg_arg": 1, "xml_sso_off": 0, "expected": "AABB",
            "clone_hook_off": "0x4cd5e8c",
            "clone_expected": "FFC302D1FC6F05A9FA6706A9",
            "clone_svc_vtable": "0x9deeb48",
            "clone_rd_lookup": "0x32edaec",
            "clone_rd_wrap": "0x309ac50",
            "clone_rd_wrap_head": "FF0301D1F44F02A9FD7B03A9FDC30091",
            "custom_research_field": "keep-me",  // 未知键同保全（用户数据）
        ]
        var dict: [String: Any] = [:]
        dict["hooks"] = [stale]
        try JSONSerialization.data(withJSONObject: dict).write(to: url)

        let rows = try RuntimeConfig.mergeKnownHooks(into: [url])
        let back = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: url), options: [], format: nil) as? [String: Any]
        let hooks = back?["hooks"] as? [[String: Any]]
        let merged = hooks?.first { ($0["uuid"] as? String) == "97e21436-abda-3b79-bec0-ef2653c6b423" }

        // 管理面：新表胜出（hook_off 回到 knownHooks 派生值）
        #expect(rows.first { $0.build == "270099" }?.hook_off == "0x537db40")
        #expect((merged?["hook_off"] as? String) == "0x537db40")
        // 研究面：knownHooks 不产出的键全部存活
        #expect((merged?["clone_hook_off"] as? String) == "0x4cd5e8c")
        #expect((merged?["clone_expected"] as? String) == "FFC302D1FC6F05A9FA6706A9")
        #expect((merged?["clone_svc_vtable"] as? String) == "0x9deeb48")
        #expect((merged?["clone_rd_lookup"] as? String) == "0x32edaec")
        #expect((merged?["clone_rd_wrap_head"] as? String) == "FF0301D1F44F02A9FD7B03A9FDC30091")
        #expect((merged?["custom_research_field"] as? String) == "keep-me")
    }

    /// rd 头锚四字段：编码/解码/合并回读全链透传（CodingKeys 防漂移钉死）。
    @Test func rdHeadFieldsRoundTripThroughMerge() throws {
        let url = tmpConfigPath()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var row: [String: Any] = [
            "build": "270099",
            "uuid": "97e21436-abda-3b79-bec0-ef2653c6b423",
            "arch": "x86_64",
            "hook_off": "0x537db40", "msg_arg": 1, "xml_sso_off": 0,
            "expected": "554889E54157415641554154",
            "clone_rd_wrap_head": "FF0301D1F44F02A9FD7B03A9FDC30091",
            "clone_rd_getter_head": "F44FBEA9FD7B01A9FD430091F40300AA",
            "clone_rd_x2single_head": "F44FBEA9FD7B01A9FD430091080040F9",
            "clone_rd_x2ctx_head": "080040F9280300B4090140F92A0D0012",
        ]
        var dict: [String: Any] = ["hooks": [row]]
        try JSONSerialization.data(withJSONObject: dict).write(to: url)
        _ = try RuntimeConfig.mergeKnownHooks(into: [url])   // JSON 脏文件经迁移种子并入后落 plist
        let back = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: url), options: [], format: nil) as? [String: Any]
        let hooks = back?["hooks"] as? [[String: Any]]
        let merged = hooks?.first { ($0["uuid"] as? String) == "97e21436-abda-3b79-bec0-ef2653c6b423" }
        #expect((merged?["clone_rd_wrap_head"] as? String) == "FF0301D1F44F02A9FD7B03A9FDC30091")
        #expect((merged?["clone_rd_getter_head"] as? String) == "F44FBEA9FD7B01A9FD430091F40300AA")
        #expect((merged?["clone_rd_x2single_head"] as? String) == "F44FBEA9FD7B01A9FD430091080040F9")
        #expect((merged?["clone_rd_x2ctx_head"] as? String) == "080040F9280300B4090140F92A0D0012")
        _ = row  // 保持命名一致性
        _ = dict
    }
}

// MARK: - 150 轮回归锁：catalog ↔ knownHooks 配对不变量

extension RuntimeConfigTests {
    /// 自动定位入目（update-data/watcher）使「catalog 先入、hooks 行后补」
    /// 的 day-0 窗口常态化——窗口内 399 测全绿，该构建 runtime hook 永不
    /// 武装，唯一检出面被后置到装机 doctor（149 lane4 P2 同根因）。本锁：
    /// hooks 机制范围（270084 起，㉙ 定案「4.1.15 家族口径」）内的 catalog
    /// 构建，revoke 面带 arm64 条目者必须有 hooks 行（双架构对称由
    /// knownHooksTableContract 另锁）。豁免清单为空——未来合法缺口必须
    /// 在此具名 + 说明理由，不许静默漂移。
    @Test func catalogArm64RevokeBuildsAllHaveHooksRows() throws {
        let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: repoRoot.appendingPathComponent("config.json"))
        let catalog = try Config(data: data, origin: "test").versions
        let hookBuilds = Set(RuntimeConfig.knownHooks.map(\.build))
        // 豁免清单（空 = 无豁免；新豁免必须带理由注释）
        let exempt: Set<String> = []
        let missing = catalog.filter { entry in
            guard let n = Int(entry.version), n >= 270084, !exempt.contains(entry.version)
            else { return false }
            return entry.targets.contains { target in
                target.identifier == "revoke"
                    && target.entries.contains { $0.arch == .arm64 }
            }
        }.map(\.version).filter { !hookBuilds.contains($0) }
        #expect(missing.isEmpty)
        if !missing.isEmpty {
            Issue.record("revoke 面带 arm64 的 270084+ 构建缺 hooks 行（day-0 须同轮补）：\(missing.joined(separator: ", "))")
        }
        // 反向：hooks 表不得有 catalog 之外孤儿行（148 轮 archIdx 形态
        // 教训的配对面：行领先数据 = 无人可武装的幽灵行）。
        let catalogBuilds = Set(catalog.map(\.version))
        let orphans = hookBuilds.subtracting(catalogBuilds).sorted()
        #expect(orphans.isEmpty)
        if !orphans.isEmpty {
            Issue.record("hooks 行不在 catalog（孤儿行）: \(orphans.joined(separator: ", "))")
        }
    }
}
