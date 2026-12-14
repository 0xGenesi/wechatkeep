import Testing
import Foundation
@testable import WxkeepRuntime
@testable import wxkeep   // RuntimeConfig.knownHooks（跨边界回归用）

// M-R2 runtime hook 核心纯逻辑：<replacemsg> 内文等长改写。
// hook 点 = 撤回解析入口 parse 直挂（0x537db40@270099，drive25 地面真值——
// ㉒ 定案；0x537d910 只是 parse 的上游 wrapper 区间起点，勿作挂点层级），
// XML SSO 直读 rsi（drive25 口径；rsi+0x130 是 wrapper 时代的旧读位）。
// 规则：内文须含「撤回」needle；文案 ≤ 内文才改写，差额空格填充——
// SSO 结构与分配器零接触。SSO 构造在 C 侧完成（wxkeep_runtime_test_rewrite），
// 返回内文长度；-1 = 未命中/放弃。
// serialized：测试缝会临时改写 C 侧全局（g_tip_text/g_tip_len），
// 并行执行会互相踩——必须串行。

@Suite(.serialized) struct RuntimeHookTests {

    private func run(_ xml: [UInt8], tip: [UInt8]) -> Int {
        var data = xml
        let r: Int = data.withUnsafeMutableBufferPointer { d -> Int in
            tip.withUnsafeBufferPointer { t -> Int in
                wxkeep_runtime_test_rewrite(
                    d.baseAddress, CUnsignedLong(d.count),
                    UnsafeRawPointer(t.baseAddress!).assumingMemoryBound(to: CChar.self),
                    CUnsignedLong(t.count))
            }
        }
        return r
    }

    /// 私聊撤回 sysmsg：内文整体替换为固定文案，短则空格填充，XML 其余部分不动
    @Test func replacesInnerTextSpacePadded() throws {
        let inner = "\"张三\" 撤回了一条消息"
        let xml = Array(("<sysmsg type=\"revokemsg\"><revokemsg><session>wxid_z</session>"
                         + "<replacemsg>" + inner + "</replacemsg>"
                         + "</revokemsg></sysmsg>").utf8)
        let tip = Array("🔒 已拦截撤回".utf8)
        var data = xml
        let innerLen: Int = data.withUnsafeMutableBufferPointer { d -> Int in
            tip.withUnsafeBufferPointer { t -> Int in
                wxkeep_runtime_test_rewrite(
                    d.baseAddress, CUnsignedLong(d.count),
                    UnsafeRawPointer(t.baseAddress!).assumingMemoryBound(to: CChar.self),
                    CUnsignedLong(t.count))
            }
        }
        #expect(innerLen == Array(inner.utf8).count)
        let got = Array(data)
        let openTag = Array("<replacemsg>".utf8)
        let closeTag = Array("</replacemsg>".utf8)
        let openIdx = got.firstRange(of: openTag)!.upperBound
        let closeIdx = got.firstRange(of: closeTag)!.lowerBound
        #expect(Array(got[openIdx..<openIdx + tip.count]) == tip)
        #expect(Array(got[(openIdx + tip.count)..<closeIdx])
                == Array(repeating: UInt8(ascii: " "), count: closeIdx - openIdx - tip.count))
        // 标签与外层 XML（含 <session> 等兄弟元素）保持原样
        #expect(Array(got[0..<openIdx])
                == Array(("<sysmsg type=\"revokemsg\"><revokemsg><session>wxid_z</session><replacemsg>").utf8))
        #expect(Array(got[closeIdx...]) == Array(("</replacemsg></revokemsg></sysmsg>").utf8))
    }

    /// 线上实测形态（drive25，270099 推送撤回 XML）：<content> 承载提示文本
    /// `<?xml version="1.0"?><sysmsg type="revokemsg"><revokemsg><content>"joy👀" 撤回…`
    @Test func contentElementLiveSchemaRewrite() {
        let inner = "\"joy👀\" 撤回了一条消息"
        let xml = Array(("<?xml version=\"1.0\"?><sysmsg type=\"revokemsg\">"
                         + "<revokemsg><content>" + inner + "</content>"
                         + "</revokemsg></sysmsg>").utf8)
        let tip = Array("🔒wxkeep M-R2 hook OK".utf8)
        var data = xml
        let innerLen: Int = data.withUnsafeMutableBufferPointer { d -> Int in
            tip.withUnsafeBufferPointer { t -> Int in
                wxkeep_runtime_test_rewrite(
                    d.baseAddress, CUnsignedLong(d.count),
                    UnsafeRawPointer(t.baseAddress!).assumingMemoryBound(to: CChar.self),
                    CUnsignedLong(t.count))
            }
        }
        #expect(innerLen == Array(inner.utf8).count)
        let got = Array(data)
        let openIdx = got.firstRange(of: Array("<content>".utf8))!.upperBound
        let closeIdx = got.firstRange(of: Array("</content>".utf8))!.lowerBound
        #expect(Array(got[openIdx..<openIdx + tip.count]) == tip)
        #expect(Array(got[(openIdx + tip.count)..<closeIdx])
                == Array(repeating: UInt8(ascii: " "), count: closeIdx - openIdx - tip.count))
    }

    /// CDATA 包裹形态（<content><![CDATA[…]]></content>）：跳过前缀改写内文
    @Test func cdataWrappedRewrite() {
        let inner = "\"张三\" 撤回了一条消息"
        let xml = Array(("<sysmsg type=\"revokemsg\"><revokemsg>"
                         + "<content><![CDATA[" + inner + "]]></content>"
                         + "</revokemsg></sysmsg>").utf8)
        let tip = Array("已拦截".utf8)
        var data = xml
        let innerLen: Int = data.withUnsafeMutableBufferPointer { d -> Int in
            tip.withUnsafeBufferPointer { t -> Int in
                wxkeep_runtime_test_rewrite(
                    d.baseAddress, CUnsignedLong(d.count),
                    UnsafeRawPointer(t.baseAddress!).assumingMemoryBound(to: CChar.self),
                    CUnsignedLong(t.count))
            }
        }
        #expect(innerLen == Array(inner.utf8).count)
        let got = Array(data)
        let openIdx = got.firstRange(of: Array("<![CDATA[".utf8))!.upperBound
        let closeIdx = got.firstRange(of: Array("</content>".utf8))!.lowerBound
        #expect(Array(got[openIdx..<openIdx + tip.count]) == tip)
        _ = closeIdx
    }

    /// 内文未含「撤回」针（如普通系统提示复用该标签）不得被改写
    @Test func nonRevokeInnerUntouched() {
        let xml = Array("<sysmsg type=\"revokemsg\"><revokemsg><replacemsg>\"李四\" 邀请你加入了群聊</replacemsg></revokemsg></sysmsg>".utf8)
        let snapshot = xml
        #expect(run(xml, tip: Array("test".utf8)) == -1)
        #expect(xml == snapshot)
    }

    /// 文案比内文长 → 放弃（返回 -1，数据不动）
    @Test func longerTipRejected() {
        let xml = Array("<revokemsg><replacemsg>王五撤回了</replacemsg></revokemsg>".utf8)
        let snapshot = xml
        #expect(run(xml, tip: [UInt8](repeating: 0x41, count: 64)) == -1)
        #expect(xml == snapshot)
    }

    /// 无 <replacemsg> 标签的普通消息 XML → 不动
    @Test func plainXmlUntouched() {
        let xml = Array("<sysmsg type=\"delchatroommember\"><op>10000</op></sysmsg>".utf8)
        let snapshot = xml
        #expect(run(xml, tip: Array("test".utf8)) == -1)
        #expect(xml == snapshot)
    }

    /// 标签截断（有开无闭）→ 放弃
    @Test func truncatedTagDeclined() {
        let xml = Array("<revokemsg><replacemsg>张三撤回了一条消息".utf8)
        let snapshot = xml
        #expect(run(xml, tip: Array("ok".utf8)) == -1)
        #expect(xml == snapshot)
    }

    /// 超过 128B 配置缓冲的文案在测试缝入口就被拒（load_config 同上限）
    @Test func tipLengthLimit() {
        let xml = Array("<revokemsg><replacemsg>\"张三\" 撤回了一条消息，内容比较长用于填充内文长度</replacemsg></revokemsg>".utf8)
        let snapshot = xml
        #expect(run(xml, tip: [UInt8](repeating: 0x42, count: 200)) == -1)
        #expect(xml == snapshot)
    }

    /// UUID 身份门回归：构造 32B mach_header_64 + LC_UUID 的伪头，目标构建
    /// 必须判匹配、异构建必须判不匹配。锁死「比对恒假 → hook 永不安装」的
    /// 静默失效（buf+'----' 填充实现曾对相同 UUID 也返回 0）。
    private func machHeaderWith(uuid: [UInt8]) -> [UInt8] {
        var h = [UInt8]()
        func le32(_ v: UInt32) {
            h += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF),
                  UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
        }
        le32(0xFEEDFACF)              // MH_MAGIC_64
        le32(0x01000007)              // cputype x86_64
        le32(3); le32(6)              // cpusubtype / filetype MH_DYLIB
        le32(1); le32(24)             // ncmds / sizeofcmds
        le32(0); le32(0)              // flags / reserved
        le32(0x1B); le32(24)          // LC_UUID / cmdsize
        h += uuid
        return h
    }

    @Test func uuidGateMatchesTargetBuildOnly() {
        let target: [UInt8] = [0x97,0xe2,0x14,0x36,0xab,0xda,0x3b,0x79,
                               0xbe,0xc0,0xef,0x26,0x53,0xc6,0xb4,0x23]
        let hit = machHeaderWith(uuid: target)
        #expect(hit.withUnsafeBufferPointer {
            wxkeep_runtime_test_uuid_match(UnsafeRawPointer($0.baseAddress!),
                                           CUnsignedLong($0.count))
        } == 1)
        let miss = machHeaderWith(uuid: Array(target[0..<15]) + [0x24])   // 末字节漂移
        #expect(miss.withUnsafeBufferPointer {
            wxkeep_runtime_test_uuid_match(UnsafeRawPointer($0.baseAddress!),
                                           CUnsignedLong($0.count))
        } == 0)
    }

    /// L3⑤ 模糊测试实锤的越界回归：病态 sizeofcmds（远超缓冲）+ 巨型
    /// cmdsize 不得让命令区游走冲出缓冲（旧实现在 ASan 下 SIGBUS，
    /// runtime_random 种子可复现）。缓冲长度就是硬边界。
    @Test func uuidGateSurvivesPathologicalSizeofcmds() {
        func header(sizeofcmds: UInt32, cmd: UInt32, cmdsize: UInt32) -> [UInt8] {
            var h = [UInt8]()
            func le32(_ v: UInt32) {
                h += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF),
                      UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
            }
            le32(0xFEEDFACF); le32(0x01000007); le32(3); le32(6)
            le32(1); le32(sizeofcmds); le32(0); le32(0)
            le32(cmd); le32(cmdsize)
            h += [UInt8](repeating: 0x97, count: 16)   // 伪 UUID 载荷
            return h
        }
        let cases = [
            header(sizeofcmds: 0xFFFFFFF, cmd: 0x19, cmdsize: 0x7FFFFFFF), // 巨型段命令
            header(sizeofcmds: 0xFFFFFFF, cmd: 0x1B, cmdsize: 24),         // LC_UUID 紧贴缓冲尾
            header(sizeofcmds: 0xFFFFFFFF, cmd: 0x1B, cmdsize: 0xFFFFFFF), // 双巨
            header(sizeofcmds: 40, cmd: 0x1B, cmdsize: 0x1000),            // cmdsize 越 sizeofcmds
        ]
        for h in cases {
            #expect(h.withUnsafeBufferPointer {
                wxkeep_runtime_test_uuid_match(UnsafeRawPointer($0.baseAddress!),
                                               CUnsignedLong($0.count))
            } == 0)
        }
        // 不足 32B 的头：读都不读，直接 0
        #expect([UInt8](repeating: 0, count: 16).withUnsafeBufferPointer {
            wxkeep_runtime_test_uuid_match(UnsafeRawPointer($0.baseAddress!),
                                           CUnsignedLong($0.count))
        } == 0)
    }

    // ---- {from} 占位符（M-R3-lite：昵称取自原内文首对引号） ----

    /// tip 写 {from} → 以原内文 `"张三" 撤回了一条消息` 的昵称展开
    @Test func fromPlaceholderSubstituted() {
        let inner = "\"张三\" 撤回了一条消息"
        var xml = Array(("<revokemsg><replacemsg>" + inner + "</replacemsg></revokemsg>").utf8)
        let tip = Array("{from} 想撤回已拦截".utf8)
        let r: Int = xml.withUnsafeMutableBufferPointer { d -> Int in
            tip.withUnsafeBufferPointer { t -> Int in
                wxkeep_runtime_test_rewrite(
                    d.baseAddress, CUnsignedLong(d.count),
                    UnsafeRawPointer(t.baseAddress!).assumingMemoryBound(to: CChar.self),
                    CUnsignedLong(t.count))
            }
        }
        #expect(r == Array(inner.utf8).count)
        let got = Array(xml)
        let openIdx = got.firstRange(of: Array("<replacemsg>".utf8))!.upperBound
        let expect = Array("张三 想撤回已拦截".utf8)
        #expect(Array(got[openIdx..<openIdx + expect.count]) == expect)
        #expect(Array(got[(openIdx + expect.count)..<got.firstRange(of: Array("</replacemsg>".utf8))!.lowerBound]
                .filter { $0 != UInt8(ascii: " ") }) == [])
    }

    /// 内文无引号形态（昵称不可解析）→ 占位符展开为空，不放弃改写
    @Test func fromPlaceholderWithoutQuotesExpandsEmpty() {
        var xml = Array("<revokemsg><replacemsg>张三撤回了一条消息</replacemsg></revokemsg>".utf8)
        let tip = Array("已拦截{from}".utf8)
        let r: Int = xml.withUnsafeMutableBufferPointer { d -> Int in
            tip.withUnsafeBufferPointer { t -> Int in
                wxkeep_runtime_test_rewrite(
                    d.baseAddress, CUnsignedLong(d.count),
                    UnsafeRawPointer(t.baseAddress!).assumingMemoryBound(to: CChar.self),
                    CUnsignedLong(t.count))
            }
        }
        #expect(r == Array("张三撤回了一条消息".utf8).count)
        let got = Array(xml)
        let openIdx = got.firstRange(of: Array("<replacemsg>".utf8))!.upperBound
        let expect = Array("已拦截".utf8)
        #expect(Array(got[openIdx..<openIdx + expect.count]) == expect)
        #expect(got[openIdx + expect.count] == UInt8(ascii: " "))   // {from} → 空，紧跟填充空格
    }

    /// 展开后超内文长 → 放弃保原文（截断昵称会切碎 UTF-8，宁可不写）
    @Test func fromExpansionTooLongDeclined() {
        let xml = Array("<revokemsg><replacemsg>\"李\" 撤回</replacemsg></revokemsg>".utf8)
        let snapshot = xml
        #expect(run(xml, tip: Array("{from}的这条消息被拦截保留展示".utf8)) == -1)
        #expect(xml == snapshot)
    }

    // ---- 自发撤回门（默认不改写「你撤回了一条消息」） ----

    @Test func selfRevokeTipSkippedByDefault() {
        let xml = Array("<revokemsg><replacemsg>你撤回了一条消息</replacemsg></revokemsg>".utf8)
        let snapshot = xml
        #expect(run(xml, tip: Array("已拦截".utf8)) == -1)
        #expect(xml == snapshot)   // 自发撤回保持诚实反馈
    }

    @Test func selfRevokeRewrittenWhenPolicyEnabled() {
        defer { wxkeep_runtime_test_set_policy(0) }
        wxkeep_runtime_test_set_policy(1)
        var xml = Array("<revokemsg><replacemsg>你撤回了一条消息</replacemsg></revokemsg>".utf8)
        let tip = Array("已拦截".utf8)
        let r: Int = xml.withUnsafeMutableBufferPointer { d -> Int in
            tip.withUnsafeBufferPointer { t -> Int in
                wxkeep_runtime_test_rewrite(
                    d.baseAddress, CUnsignedLong(d.count),
                    UnsafeRawPointer(t.baseAddress!).assumingMemoryBound(to: CChar.self),
                    CUnsignedLong(t.count))
            }
        }
        #expect(r == Array("你撤回了一条消息".utf8).count)
    }

    // ---- 外部 hooks 地址表（runtime.json 数据通道） ----

    private func parseHooks(_ json: String) -> Int32 {
        json.withCString { p -> Int32 in
            wxkeep_runtime_test_parse_hooks(p, CUnsignedLong(strlen(p)))
        }
    }

    /// 合法行（270099 wrapper 形态）被接受，字段逐一可回读
    @Test func hooksParseValidRow() {
        let n = parseHooks("""
        {"hooks":[{"build":"270099","uuid":"97e21436-abda-3b79-bec0-ef2653c6b423",
        "arch":"x86_64","hook_off":"0x537d910","msg_arg":1,"xml_sso_off":304,
        "expected":"554889E54157415641554154"}]}
        """)
        #expect(n == 1)
        var off: CUnsignedLong = 0, marg: CUnsignedLong = 0, soff: CUnsignedLong = 0
        var arm: CInt = 0, elen: CInt = 0
        #expect(wxkeep_runtime_test_hook_row(0, &off, &marg, &soff, &arm, &elen) == 0)
        #expect(off == 0x537d910)
        #expect(marg == 1)
        #expect(soff == 0x130)
        #expect(arm == 0)
        #expect(elen == 12)
        #expect(wxkeep_runtime_test_hook_row(1, &off, &marg, &soff, &arm, &elen) == -1)
    }

    /// 坏行整表拒绝（宁可不挂也不挂错）：坏 hex / expected 长度不符 /
    /// arm64 序言含 ADRP（PC 相对，换址即崩）。每行都带合法 xml_sso_off——
    /// 缺字段门（见 hooksRejectRowMissingXmlSsoOff）不得掩盖各自被测的门。
    @Test func hooksRejectBadRows() {
        #expect(parseHooks("""
        {"hooks":[{"uuid":"97e21436-abda-3b79-bec0-ef2653c6b423","hook_off":"0x1",
        "xml_sso_off":0,"expected":"ZZGG"}]}
        """) == 0)
        #expect(parseHooks("""
        {"hooks":[{"uuid":"97e21436-abda-3b79-bec0-ef2653c6b423","hook_off":"0x1",
        "arch":"x86_64","xml_sso_off":0,"expected":"554889E5"}]}
        """) == 0)   // x64 必须 12B
        // ADRP x0, #0（字 0x90000000，LE 字节 00 00 00 90）+ 合法栈序言凑 16B → 必须被拒
        #expect(parseHooks("""
        {"hooks":[{"uuid":"97e21436-abda-3b79-bec0-ef2653c6b423","hook_off":"0x1",
        "arch":"arm64","xml_sso_off":0,"expected":"00000090A9BF7BFDFD7BBFA9FD6F01A9"}]}
        """) == 0)
        // 108 轮补门三族：b.cond(0x54)/LDRSW-literal(0x98)/PRFM-literal(0xD8)
        // ——旧 mask 漏判，换址重放即跳错目标。
        #expect(parseHooks("""
        {"hooks":[{"uuid":"97e21436-abda-3b79-bec0-ef2653c6b423","hook_off":"0x1",
        "arch":"arm64","xml_sso_off":0,"expected":"020A0054A9BF7BFDFD7BBFA9FD6F01A9"}]}
        """) == 0)   // b.eq（0x54000A02，imm19 PC 相对）
        #expect(parseHooks("""
        {"hooks":[{"uuid":"97e21436-abda-3b79-bec0-ef2653c6b423","hook_off":"0x1",
        "arch":"arm64","xml_sso_off":0,"expected":"00000098A9BF7BFDFD7BBFA9FD6F01A9"}]}
        """) == 0)   // LDRSW literal（0x98000000）
        #expect(parseHooks("""
        {"hooks":[{"uuid":"97e21436-abda-3b79-bec0-ef2653c6b423","hook_off":"0x1",
        "arch":"arm64","xml_sso_off":0,"expected":"000000D8A9BF7BFDFD7BBFA9FD6F01A9"}]}
        """) == 0)   // PRFM literal（0xD8000000）
        // 非法 UUID 形制
        #expect(parseHooks("""
        {"hooks":[{"uuid":"not-a-uuid","hook_off":"0x1","xml_sso_off":0,
        "expected":"554889E54157415641554154"}]}
        """) == 0)
        // 72·L3④ x64 可换址门：expected 含 PC 相对转移编码（E8 call rel32 /
        // 0F8x jcc rel32 / FF /2 间接 call）→ 换址重放即跳错目标，整行拒绝。
        // runtime.json 在微信 App Group 容器（腾讯可写）——行作者可自选
        // expected 指向任意函数，此门压掉「换址破坏控制流」的随意性。
        #expect(parseHooks("""
        {"hooks":[{"uuid":"97e21436-abda-3b79-bec0-ef2653c6b423","arch":"x86_64",
        "hook_off":"0x100","xml_sso_off":0,"expected":"E84889E54157415641554154"}]}
        """) == 0)   // E8 call rel32
        #expect(parseHooks("""
        {"hooks":[{"uuid":"97e21436-abda-3b79-bec0-ef2653c6b423","arch":"x86_64",
        "hook_off":"0x100","xml_sso_off":0,"expected":"554889E50F84112233445566"}]}
        """) == 0)   // 0F 84 jcc rel32
        #expect(parseHooks("""
        {"hooks":[{"uuid":"97e21436-abda-3b79-bec0-ef2653c6b423","arch":"x86_64",
        "hook_off":"0x100","xml_sso_off":0,"expected":"554889E54157415641FF1554"}]}
        """) == 0)   // FF /2 间接 call
        // 家族序言（纯栈操作）不受影响——既有 accepted 用例覆盖（hooksMixed
        // RowsKeepGood 等）。
        // 非 JSON / hooks 缺失 → -1 / 0
        #expect(parseHooks("not-json") == -1)
        #expect(parseHooks("{\"tip_text\":\"x\"}") == 0)
    }

    /// 缺 xml_sso_off 的行整行拒绝：该字段决定 hook 从哪个地址读 SSO 头，
    /// 旧缺省 0x130 是被 ㉒ 证伪的 wrapper 模型残值（parse 直挂语义下是
    /// 错误偏移）——静默读错位置不如不挂。
    @Test func hooksRejectRowMissingXmlSsoOff() {
        #expect(parseHooks("""
        {"hooks":[{"uuid":"97e21436-abda-3b79-bec0-ef2653c6b423","arch":"x86_64",
        "hook_off":"0x537d910","msg_arg":1,"expected":"554889E54157415641554154"}]}
        """) == 0)
    }

    /// 容量回归锁：外部表必须全收 128 行合法数据。knownHooks 现量随新
    /// 构建适配轮增长（143 轮 80 行；分发通道=brew upgrade 后重跑
    /// `runtime hooks`，135 轮更正：update-data 不含 hooks 表）；旧上限 32 时越限行（追加在
    /// 尾部的新构建行——恰是未来最需要武装的）被 parse 循环静默丢弃。
    @Test func hooksTableAccepts128Rows() {
        var rows = ""
        for i in 0..<128 {
            if !rows.isEmpty { rows += "," }
            let uuid = String(format: "%08d-0000-0000-0000-000000000000", i)
            rows += "{\"uuid\":\"\(uuid)\",\"arch\":\"x86_64\",\"hook_off\":\"0x537d910\","
                + "\"msg_arg\":1,\"xml_sso_off\":0,\"expected\":\"554889E54157415641554154\"}"
        }
        #expect(parseHooks("{\"hooks\":[\(rows)]}") == 128)
    }

    /// 好坏混合：只收好行
    @Test func hooksMixedRowsKeepGood() {
        let n = parseHooks("""
        {"hooks":[
          {"uuid":"bad","hook_off":"0x1","expected":"554889E54157415641554154"},
          {"build":"270099","uuid":"97e21436-abda-3b79-bec0-ef2653c6b423",
           "arch":"x86_64","hook_off":"0x537d910","msg_arg":1,"xml_sso_off":304,
           "expected":"554889E54157415641554154"}]}
        """)
        #expect(n == 1)
    }

    /// 合法 arm64 行（纯栈序言 16B，无 PC 相对）被接受
    @Test func hooksAcceptRelocatableArm64Row() {
        let n = parseHooks("""
        {"hooks":[{"build":"x","uuid":"97e21436-abda-3b79-bec0-ef2653c6b423",
        "arch":"arm64","hook_off":"0x4000000","msg_arg":1,"xml_sso_off":304,
        "expected":"FD7BBFA9FD6F01A9F85FBCA9F44F02A9"}]}
        """)
        #expect(n == 1)
        var off: CUnsignedLong = 0, marg: CUnsignedLong = 0, soff: CUnsignedLong = 0
        var arm: CInt = 0, elen: CInt = 0
        #expect(wxkeep_runtime_test_hook_row(0, &off, &marg, &soff, &arm, &elen) == 0)
        #expect(arm == 1)
        #expect(elen == 16)
    }

    // ---- 函数级身份门（77 续）：行字段解析 ----

    /// 行带 func_size + anchor 对 → 接受；坏值（0/超界/半对/垃圾 hex）整行拒绝
    @Test func hooksParseFuncIdentityFields() {
        let good = """
        {"uuid":"97e21436-abda-3b79-bec0-ef2653c6b423","arch":"x86_64",
        "hook_off":"0x537d910","msg_arg":1,"xml_sso_off":0,
        "expected":"554889E54157415641554154",
        "func_size":560,"anchor_va":"0x537da00","anchor_bytes":"4889F0"}
        """
        #expect(parseHooks("""
{"hooks":[\(good)]}
""") == 1)
        // func_size 坏值：0 / 超 2MB 界
        #expect(parseHooks("{\"hooks\":[" + good.replacingOccurrences(
            of: "\"func_size\":560", with: "\"func_size\":0") + "]}") == 0)
        #expect(parseHooks("{\"hooks\":[" + good.replacingOccurrences(
            of: "\"func_size\":560", with: "\"func_size\":3000000") + "]}") == 0)
        // anchor 半对（缺 bytes / 缺 va）
        #expect(parseHooks("{\"hooks\":[" + good.replacingOccurrences(
            of: ",\"anchor_bytes\":\"4889F0\"", with: "") + "]}") == 0)
        #expect(parseHooks("{\"hooks\":[" + good.replacingOccurrences(
            of: "\"anchor_va\":\"0x537da00\",", with: "") + "]}") == 0)
        // anchor_va 垃圾 hex（strtoull 会静默吞尾——严格门必须拒）
        #expect(parseHooks("{\"hooks\":[" + good.replacingOccurrences(
            of: "\"anchor_va\":\"0x537da00\"", with: "\"anchor_va\":\"zz\"") + "]}") == 0)
        // anchor_bytes 坏 hex
        #expect(parseHooks("{\"hooks\":[" + good.replacingOccurrences(
            of: "\"anchor_bytes\":\"4889F0\"", with: "\"anchor_bytes\":\"XX\"") + "]}") == 0)
    }

    // ---- 函数级身份门：安装期核对（与 machutil 派生侧同语义锁） ----

    /// 伪镜像构造：__TEXT 段（vmaddr 0）+ 可选 LC_FUNCTION_STARTS +
    /// 可选锚点字节。deltas 为相邻函数起点间距（首项 = 布局原点到首函数）。
    private func identityGateImage(deltas: [Int]?, anchorVa: Int = 0x3000,
                                   anchorBytes: [UInt8]? = nil) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: 0x3800)
        func le32(_ v: UInt32, _ o: Int) {
            buf[o] = UInt8(v & 0xFF); buf[o + 1] = UInt8((v >> 8) & 0xFF)
            buf[o + 2] = UInt8((v >> 16) & 0xFF); buf[o + 3] = UInt8((v >> 24) & 0xFF)
        }
        func le64(_ v: UInt64, _ o: Int) {
            le32(UInt32(truncatingIfNeeded: v), o)
            le32(UInt32(truncatingIfNeeded: v >> 32), o + 4)
        }
        let blobOff = 0x100
        var blob = [UInt8]()
        if let deltas {
            for d in deltas {
                var v = d
                repeat {
                    var b = UInt8(v & 0x7F); v >>= 7
                    if v != 0 { b |= 0x80 }
                    blob.append(b)
                } while v != 0
            }
        }
        let ncmds: UInt32 = deltas == nil ? 1 : 2
        let cmdsSize: UInt32 = deltas == nil ? 72 : 88
        le32(0xFEEDFACF, 0)                 // MH_MAGIC_64
        le32(0x01000007, 4)                 // cputype x86_64
        le32(3, 8); le32(6, 12)             // cpusubtype / MH_DYLIB
        le32(ncmds, 16); le32(cmdsSize, 20)
        le32(0x19, 32); le32(72, 36)        // LC_SEGMENT_64
        let segName = Array("__TEXT".utf8)
        for (i, b) in segName.enumerated() where i < 16 { buf[40 + i] = b }
        le64(0, 56)                         // vmaddr
        le64(0x10000, 64)                   // vmsize
        le64(0, 72)                         // fileoff（0 = __TEXT 即布局原点）
        le64(0x10000, 80)                   // filesize
        if deltas != nil {
            le32(0x26, 104); le32(16, 108)  // LC_FUNCTION_STARTS
            le32(UInt32(blobOff), 112); le32(UInt32(blob.count), 116)
            for (i, b) in blob.enumerated() { buf[blobOff + i] = b }
        }
        if let anchorBytes {
            for (i, b) in anchorBytes.enumerated() { buf[anchorVa + i] = b }
        }
        return buf
    }

    private func funcSizeVerify(_ img: [UInt8], hook: Int, size: Int) -> Int32 {
        img.withUnsafeBufferPointer {
            wxkeep_runtime_test_func_size_verify(
                UnsafeRawPointer($0.baseAddress!), CUnsignedLong($0.count),
                CUnsignedLong(hook), CUnsignedLong(size))
        }
    }

    private func anchorVerify(_ img: [UInt8], va: Int, bytes: [UInt8]) -> Int32 {
        img.withUnsafeBufferPointer { b in
            bytes.withUnsafeBufferPointer { x in
                wxkeep_runtime_test_anchor_verify(
                    UnsafeRawPointer(b.baseAddress!), CUnsignedLong(b.count),
                    CUnsignedLong(va), x.baseAddress, CUnsignedLong(x.count))
            }
        }
    }

    /// 门①语义锁：func_size = 函数起点到下一函数起点的距离（不是函数
    /// 字节数）。派生侧（machutil）与安装侧必须同定义。
    @Test func funcSizeVerifyMatchesNextStartDistance() {
        // 函数起点 0x1000 / 0x2000 / 0x2800
        let img = identityGateImage(deltas: [0x1000, 0x1000, 0x800])
        #expect(funcSizeVerify(img, hook: 0x1000, size: 0x1000) == 1)   // 0x2000-0x1000
        #expect(funcSizeVerify(img, hook: 0x1000, size: 0x800) == 0)
        #expect(funcSizeVerify(img, hook: 0x2000, size: 0x800) == 1)    // 0x2800-0x2000
        // 末条目无下一函数：无法定大小 → 失配（fail closed）
        #expect(funcSizeVerify(img, hook: 0x2800, size: 0x800) == 0)
        // 非函数起点 → 失配
        #expect(funcSizeVerify(img, hook: 0x1500, size: 0x1000) == 0)
        // 镜像缺 LC_FUNCTION_STARTS → -1（无法核对；生产路径带字段即拒）
        let noFs = identityGateImage(deltas: nil)
        #expect(funcSizeVerify(noFs, hook: 0x1000, size: 0x1000) == -1)
    }

    /// 门②：锚点字节比对 + 越段 fail closed
    @Test func anchorVerifyMatchesBytes() {
        let anchor: [UInt8] = [0xAA, 0xBB, 0xCC, 0xDD]
        let img = identityGateImage(deltas: [0x1000], anchorBytes: anchor)
        #expect(anchorVerify(img, va: 0x3000, bytes: anchor) == 1)
        #expect(anchorVerify(img, va: 0x3000, bytes: [0xAA, 0xBB, 0xCC, 0xDE]) == 0)
        #expect(anchorVerify(img, va: 0x3001, bytes: anchor) == 0)
        // 越段（vmsize 0x10000 之外）→ 失配而非崩溃
        #expect(anchorVerify(img, va: 0x20000, bytes: anchor) == 0)
    }

    // ---- marker 候选目录回落（77 续缺陷修复：沙盒微信 Group 写被拒时
    //      legacy 接管——「只认 Group」旧行为 = marker 永久盲区，台账 T4）----

    @Test func markerDirsFallBackWhenFirstFails() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-marker-fb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        // 坏目录（路径中段被文件占位 → withIntermediateDirectories 建不出）在前
        let blocker = tmp.appendingPathComponent("blocker")
        try Data().write(to: blocker)
        let bad = blocker.appendingPathComponent("sub").path
        let good = tmp.appendingPathComponent("ok").path
        let r1: Int32 = bad.withCString { b in
            good.withCString { g in wxkeep_runtime_test_marker_dirs(b, g) }
        }
        #expect(r1 == 1, "Group（首位）写失败必须回落 legacy（次位）")
        let r2: Int32 = good.withCString { g in
            bad.withCString { b in wxkeep_runtime_test_marker_dirs(g, b) }
        }
        #expect(r2 == 0, "首位成功即用首位")
        let r3: Int32 = bad.withCString { b in wxkeep_runtime_test_marker_dirs(b, b) }
        #expect(r3 == -1, "全败 -1")
        // 回落真的写出了 marker（不只是返回序号）
        #expect(FileManager.default.fileExists(
            atPath: tmp.appendingPathComponent("ok/runtime.marker").path))
    }
}

/// 跨边界回归：RuntimeConfig.knownHooks（Swift 管理面）必须被 C 侧
/// hook_row_parse 全数接受——两侧行 schema 漂移（字段改名/形制不符/
/// 序言含 PC 相对编码）在此锁死，而不是等 runtime install 后 hook 静默不装。
/// （本测试通过 RuntimeConfig 常量驱动；RuntimeHookTests 文件内
/// @testable WxkeepRuntime + wxkeep 双模块可用。）
extension RuntimeHookTests {
    @Test func knownHooksRowsAllPassCParser() throws {
        #if canImport(wxkeep)
        let rows = RuntimeConfig.knownHooks
        try #require(!rows.isEmpty)
        let enc = JSONEncoder()
        var json = "{\"hooks\":["
        for (i, row) in rows.enumerated() {
            if i > 0 { json += "," }
            json += String(decoding: try enc.encode(row), as: UTF8.self)
        }
        json += "]}"
        let accepted = json.withCString { p -> Int32 in
            wxkeep_runtime_test_parse_hooks(p, CUnsignedLong(strlen(p)))
        }
        #expect(accepted == Int32(rows.count),
                "knownHooks 必须全数通过 C 侧解析门（accepted=\(accepted), rows=\(rows.count)）")
        // 唯一性：uuid 不得重复（重复行会静默覆盖 match_target 的先后序）；
        // 同一构建 x64/arm64 双切片各一行，(build, arch) 亦须唯一
        #expect(Set(rows.map(\.uuid)).count == rows.count)
        #expect(Set(rows.map { "\($0.build)/\($0.arch)" }).count == rows.count)
        #endif
    }
}

/// 通用 keeptip（runtime XML 清零）：parse 前把 <newmsgid> 数字等长清零
/// → 撤回删除按目标查不到 → 消息保留。跨构建通用（不依赖指令地址）。
extension RuntimeHookTests {
    @Test func zeroNewmsgidDigits() {
        var xml = Array("<msg><newmsgid>467688165590285950</newmsgid><msgid>720</msgid></msg>".utf8)
        var copy = xml
        let n = copy.withUnsafeMutableBufferPointer { b -> Int32 in
            wxkeep_runtime_test_zero(b.baseAddress, CUnsignedLong(b.count))
        }
        #expect(n == 16, "18 位中 16 位非零数字清零（已有 0 不计）")
        let expect = Array("<msg><newmsgid>000000000000000000</newmsgid><msgid>720</msgid></msg>".utf8)
        #expect(copy == expect, "数字等长替换为 0，其余（含 msgid）不动")
        _ = xml
    }

    @Test func zeroNewmsgidEdgeCases() {
        // 无 newmsgid 标签 → 0
        var xml = Array("<msg><content>x</content></msg>".utf8)
        let n1 = xml.withUnsafeMutableBufferPointer { b -> Int32 in
            wxkeep_runtime_test_zero(b.baseAddress, CUnsignedLong(b.count))
        }
        #expect(n1 == 0)
        // 已是 0 的数字不改（幂等）
        var zeroed = Array("<newmsgid>000</newmsgid>".utf8)
        let n2 = zeroed.withUnsafeMutableBufferPointer { b -> Int32 in
            wxkeep_runtime_test_zero(b.baseAddress, CUnsignedLong(b.count))
        }
        #expect(n2 == 0)
        #expect(zeroed == Array("<newmsgid>000</newmsgid>".utf8))
        // 数字后紧跟非数字字符即停
        var mixed = Array("<newmsgid>12x34</newmsgid>".utf8)
        let n3 = mixed.withUnsafeMutableBufferPointer { b -> Int32 in
            wxkeep_runtime_test_zero(b.baseAddress, CUnsignedLong(b.count))
        }
        #expect(n3 == 2)
        #expect(mixed == Array("<newmsgid>00x34</newmsgid>".utf8))
    }

    /// T4 实验（2026-10-25）：清 <msgid> 保 newmsgid——裁决原生删除键与
    /// tip 锚是否同字段。缝语义与 newmsgid 清零同构（等长数字清零）。
    @Test func zeroMsgidDigits() {
        var xml = Array("<msg><newmsgid>467688165590285950</newmsgid><msgid>720421</msgid></msg>".utf8)
        let n = xml.withUnsafeMutableBufferPointer { b -> Int32 in
            wxkeep_runtime_test_zero_msgid(b.baseAddress, CUnsignedLong(b.count))
        }
        #expect(n == 5, "非零数字清零计数（'0' 跳过不计——与 newmsgid 缝同语义）")
        #expect(xml == Array("<msg><newmsgid>467688165590285950</newmsgid><msgid>000000</msgid></msg>".utf8),
                "newmsgid 不动，msgid 等长清零")
    }

    @Test func zeroMsgidDoesNotMatchNewmsgidTag() {
        // "<msgid>" 7 字节 needle 不得命中 <newmsgid> 内部（前缀是 new 非更有 '<'）
        var xml = Array("<newmsgid>123</newmsgid>".utf8)
        let n = xml.withUnsafeMutableBufferPointer { b -> Int32 in
            wxkeep_runtime_test_zero_msgid(b.baseAddress, CUnsignedLong(b.count))
        }
        #expect(n == 0)
        #expect(xml == Array("<newmsgid>123</newmsgid>".utf8))
    }

    // ---- per-arch 串对象头布局（77 续⑧：arm64 变体布局 flag=[0x17] 符号/
    //      data@[0]/size@[8]——T4 取证 + 参考切片反汇编双证）----

    /// arm64 变体布局端到端：layout=1 时改写必须命中。判定器若读错
    /// （x64 byte0&1 门 / ptr@0x10）会取到 cap|flag 常量当指针解引用
    /// （崩溃或失败）——通过即证明门与 ptr 偏移都按变体布局读取。
    @Test func arm64LayoutRewriteFires() {
        defer { wxkeep_runtime_test_set_arm64_layout(0) }
        wxkeep_runtime_test_set_arm64_layout(1)
        let inner = "\"张三\" 撤回了一条消息"
        let xml = Array(("<sysmsg type=\"revokemsg\"><revokemsg><content>"
                        + inner + "</content></revokemsg></sysmsg>").utf8)
        let tip = Array("🔒 arm64".utf8)
        var data = xml
        let innerLen: Int = data.withUnsafeMutableBufferPointer { d -> Int in
            tip.withUnsafeBufferPointer { t -> Int in
                wxkeep_runtime_test_rewrite(
                    d.baseAddress, CUnsignedLong(d.count),
                    UnsafeRawPointer(t.baseAddress!).assumingMemoryBound(to: CChar.self),
                    CUnsignedLong(t.count))
            }
        }
        #expect(innerLen == Array(inner.utf8).count)
        let got = Array(data)
        let openIdx = got.firstRange(of: Array("<content>".utf8))!.upperBound
        #expect(Array(got[openIdx..<openIdx + tip.count]) == tip)
    }

    /// 布局复位回归：layout=0 恢复 x64 标准头读取（缝按布局构造头）。
    @Test func x64LayoutStillFiresAfterLayoutReset() {
        wxkeep_runtime_test_set_arm64_layout(0)
        let inner = "\"李四\" 撤回了一条消息"
        let xml = Array(("<revokemsg><replacemsg>" + inner + "</replacemsg></revokemsg>").utf8)
        let tip = Array("ok".utf8)
        var data = xml
        let r: Int = data.withUnsafeMutableBufferPointer { d -> Int in
            tip.withUnsafeBufferPointer { t -> Int in
                wxkeep_runtime_test_rewrite(
                    d.baseAddress, CUnsignedLong(d.count),
                    UnsafeRawPointer(t.baseAddress!).assumingMemoryBound(to: CChar.self),
                    CUnsignedLong(t.count))
            }
        }
        #expect(r == Array(inner.utf8).count)
    }

    /// 77 续⑨：hook 链透传契约——arm64：8 个整型寄存器参 + 1 个栈参 +
    /// 2 个 FP 参经生产蹦床/stub 公共路径挂钩后必须逐位穿透；x86_64（124
    /// 轮缝落地，CI Rosetta 腿执行）：6 个整型参寄存器（rdi..r9，行契约
    /// 无 FP/栈参——-O0 下尾跳非保证，栈参面如实不入契约）+ 12B stub 写
    /// + 蹦床重放端到端。定位 = 对「签名未知的目标行」的结构保证（77 续⑩
    /// 静态裁决：现行 270100 arm64 目标只消费 x0-x2；但 6 参 C 形态的草稿
    /// 寄存器清坏与手写帧槽重叠都是真实 bug 类——本测试两者都抓出过）。
    @Test func hookChainPassesAllArgumentRegistersThrough() {
        #if arch(arm64) || arch(x86_64)
        #expect(wxkeep_runtime_test_hook_transparency() == 1)
        #else
        #expect(wxkeep_runtime_test_hook_transparency() == -2)
        #endif
    }

    /// 77 续⑩：线程静默写窗的生命线回归——安装（含挂起全部线程的写窗）
    /// 之后并发线程必须仍在推进（resume 全恢复，无停摆）。顺带断言静默
    /// 机制真实运行（枚举成功而非退化直写）。x86_64：无静默机械（直写），
    /// 断言 hook 链可用（透传缝 1）即本测试在 x64 侧的等价收口。
    @Test func quiescedInstallResumesAllThreads() {
        #if arch(arm64)
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            private var stopped = false
            func run() {
                while true {
                    lock.lock()
                    if stopped { lock.unlock(); return }
                    value += 1
                    lock.unlock()
                    sched_yield()
                }
            }
            func sample() -> Int { lock.lock(); defer { lock.unlock() }; return value }
            func stop() { lock.lock(); stopped = true; lock.unlock() }
        }
        let counter = Counter()
        let probe = Thread { counter.run() }
        probe.name = "wxkeep-liveness-probe"
        probe.start()
        Thread.sleep(forTimeInterval: 0.1)
        let before = counter.sample()
        let r = wxkeep_runtime_test_hook_transparency()
        Thread.sleep(forTimeInterval: 0.2)
        let after = counter.sample()
        counter.stop()
        #expect(r == 1)
        #expect(after > before)   // 静默窗后探针线程仍在推进 = resume 全恢复
        #expect(wxkeep_runtime_test_quiesce_count() >= 0)   // 枚举成功，非退化直写
        #else
        #expect(wxkeep_runtime_test_hook_transparency() == 1)
        #endif
    }

    /// 97 轮：SLOT 链回归——96 轮真机 fires=0 的机械根因 = SLOT 指了蹦床
    /// 本体（控制流绕过 hook 逻辑：武装成功、消息管线正常、fires 恒 0）。
    /// 本缝用生产 entry patch 形态 + 生产 try_slot_fill 实参（slot_arm_target，
    /// 与安装路共用一源）架哨兵端到端：SLOT 语义回退成蹦床时 g_hook_calls
    /// 不增（-4）即刻红；链任何一环断则返回值失配（0）红。x86_64 宿主
    /// 缝自报 -2。
    @Test func slotChainFiresHookLogicEndToEnd() {
        let r = wxkeep_runtime_test_slot_chain()
        #if arch(arm64)
        #expect(r == 1)
        #else
        #expect(r == -2)
        #endif
    }
}

// MARK: - V3-M2 克隆原型缝（R1 骨架：捕获/派发/证据；宿主直调=M2-R2）

extension RuntimeHookTests {
    /// newmsgid 只读提取的正负例：与 zero 同形态门（非数字停）、全零=无。
    @Test func cloneExtractNewmsgidPositiveAndNegative() {
        var msgid: UInt64 = 0
        let xml = Array("<msg><newmsgid>467688165590285950</newmsgid><fromusr>wxid_abc</fromusr></msg>".utf8)
        #expect(wxkeep_runtime_test_extract_newmsgid(xml, UInt(xml.count), &msgid) == 1)
        #expect(msgid == 467688165590285950)
        // 全零（已被 keep_message 清零的形态）= 提取失败（克隆放行——撤回态）
        let zeroed = Array("<msg><newmsgid>000000</newmsgid></msg>".utf8)
        #expect(wxkeep_runtime_test_extract_newmsgid(zeroed, UInt(zeroed.count), &msgid) == 0)
        // 无 tag（普通消息形态）
        let plain = Array("<msg><content>hello</content></msg>".utf8)
        #expect(wxkeep_runtime_test_extract_newmsgid(plain, UInt(plain.count), &msgid) == 0)
        // 截断数字（>19 位高位丢弃不崩）
        let long = Array("<newmsgid>123456789012345678901234567890</newmsgid>".utf8)
        #expect(wxkeep_runtime_test_extract_newmsgid(long, UInt(long.count), &msgid) == 1)
    }

    /// 捕获入口端到端：提取→快照（派发前可见）→计数推进；负例走 skips。
    @Test func cloneCaptureEndToEndAndCounts() {
        var captures: Int32 = 0, skips: Int32 = 0, nomethods: Int32 = 0
        wxkeep_runtime_test_clone_counts(&captures, &skips, &nomethods)
        let xml = Array("<msg><newmsgid>467688165590285951</newmsgid><fromusr>wxid_cap</fromusr></msg>".utf8)
        var msgid: UInt64 = 0
        var from = [CChar](repeating: 0, count: 64)
        #expect(wxkeep_runtime_test_clone_capture(xml, UInt(xml.count), &msgid, &from, 64) == 1)
        #expect(msgid == 467688165590285951)
        #expect(String(cString: from) == "wxid_cap")
        // 负例：无 newmsgid → skips 推进、快照不动
        let plain = Array("<msg><content>x</content></msg>".utf8)
        #expect(wxkeep_runtime_test_clone_capture(plain, UInt(plain.count), nil, nil, 0) == 0)
        var after: (Int32, Int32, Int32) = (0, 0, 0)
        wxkeep_runtime_test_clone_counts(&after.0, &after.1, &after.2)
        #expect(after.0 == captures + 1, "捕获计数 +1")
        #expect(after.1 == skips + 1, "跳过计数 +1")
        #expect(after.2 >= nomethods, "R1 无方法表：worker 计数单调（异步时序不承载语义）")
    }

    /// 配置端到端：clone_message 键经生产 load 路径应用（plist 语义）。
    /// 断言面=证据计数可从外部观测（开启→捕获推进；R1 恒无方法表）。
    @Test func cloneConfigKeyEndToEnd() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-clone-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cfgURL = dir.appendingPathComponent("runtime.json")
        // 生产同格式：XML plist（JSON 不是 plist——dictionaryWithContentsOfFile
        // 会拒，返回 -1；本断言顺带锁住「跨格式静默回落」契约）
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["clone_message": true, "keep_message": false],
            format: .xml, options: 0)
        try plist.write(to: cfgURL)
        #expect(wxkeep_runtime_test_load_config_file(cfgURL.path) == 0,
                "无 hooks 行的配置合法接受 0 行")
        var msgid: UInt64 = 0
        let xml = Array("<msg><newmsgid>42</newmsgid></msg>".utf8)
        #expect(wxkeep_runtime_test_clone_capture(xml, UInt(xml.count), &msgid, nil, 0) == 1)
        #expect(msgid == 42)
    }
}

// MARK: - V3-M2-R4 克隆第二挂点（行解析门 + 写点捕获体）

extension RuntimeHookTests {
    /// 行解析门：clone_* 成对接受；单边整行拒绝（宁可不挂也不挂错）。
    /// 108 轮 P0 回归：clone_expected 必须恰 16B——12B 行在补丁态蹦床重放
    /// 里是 4B 零（UDF#0=首次撤回写点调用即 SIGILL）。
    @Test func cloneRowParseGate() throws {
        let row = #"{"build":"270135","uuid":"0c2f01c0-c197-3286-901d-70e1d007a1c0","arch":"arm64","hook_off":"0x4d1f8d8","msg_arg":1,"xml_sso_off":0,"expected":"F85FBCA9F65701A9F44F02A9FD7B03A9""#
        // 成对 + 恰 16B + func_size：接受（parse_hooks 外层 = {"hooks":[...]}）
        let full = #"{"hooks":["# + row
            + #","clone_hook_off":"0x4cd5e8c","clone_expected":"FFC302D1FC6F05A9FA6706A9F85F07A9","clone_func_size":728}]}"#
        #expect(wxkeep_runtime_test_parse_hooks(full, UInt(full.utf8.count)) == 1)
        // 单边（只有 hook_off）：整行拒绝
        let half = #"{"hooks":["# + row + #","clone_hook_off":"0x4cd5e8c"}]}"#
        #expect(wxkeep_runtime_test_parse_hooks(half, UInt(half.utf8.count)) == 0)
        // 12B clone_expected（P0 形态：蹦床重放 4B 零）：整行拒绝
        let twelve = #"{"hooks":["# + row
            + #","clone_hook_off":"0x4cd5e8c","clone_expected":"FFC302D1FC6F05A9FA6706A9"}]}"#
        #expect(wxkeep_runtime_test_parse_hooks(twelve, UInt(twelve.utf8.count)) == 0,
                "12B 行=补丁态蹦床重放 4B 零（UDF#0）——必须整行拒绝")
    }

    /// 写点事件端到端（109 轮合同修正版，合成 shared_ptr 对走真实内核读
    /// 路径）：inner 可读 → 事件（1）；inner=0 → skips（0）。content 采集
    /// 不在本缝（109 勘误：行枚举需宿主调用，content 源=R6 工作函数）。
    @Test func cloneRowsCaptureEndToEnd() {
        let cap = wxkeep_runtime_test_clone_rows(100, nil, nil, nil)
        #expect(cap == 1, "inner 可读的写点事件应处理（1）")
        var skips: Int32 = 0
        wxkeep_runtime_test_clone_counts(nil, &skips, nil)
        // 坏形态（inner=0）→ skips 计，不崩：内核读兜底
        #expect(wxkeep_runtime_test_clone_rows(0, nil, nil, nil) == 0,
                "inner=0 的写点事件走 skips（0）")
    }
}

// MARK: - V3-M2-R5 配对通路（XML 暂存 → 写点消费）

extension RuntimeHookTests {
    /// 真实 XML 捕获暂存 msgid → 写点捕获消费 → clpair 推进。
    /// 陈旧槽防串绑语义由 30s 时窗保证（真机时间尺度，单测不模拟时钟）。
    @Test func clonePairingEndToEnd() {
        _ = wxkeep_runtime_test_clone_pair_count(1)   // 清槽隔离
        // 1. 真实 XML 捕获（R1 路径，暂存 msgid=467688165590285977）
        let xml = Array("<msg><newmsgid>467688165590285977</newmsgid><fromusr>wxid_pair</fromusr></msg>".utf8)
        var msgid: UInt64 = 0
        #expect(wxkeep_runtime_test_clone_capture(xml, UInt(xml.count), &msgid, nil, 0) == 1)
        #expect(msgid == 467688165590285977)
        let before = wxkeep_runtime_test_clone_pair_count(0)
        // 2. 写点捕获消费（R4 路径）
        #expect(wxkeep_runtime_test_clone_rows(88, nil, nil, nil) == 1)
        #expect(wxkeep_runtime_test_clone_pair_count(0) == before + 1,
                "配对完整记录 +1")
        // 3. 槽已消费：再驱动一次写点不重复配对
        _ = wxkeep_runtime_test_clone_rows(77, nil, nil, nil)
        #expect(wxkeep_runtime_test_clone_pair_count(0) == before + 1,
                "CAS 消费后槽空——不重复配对")
        _ = wxkeep_runtime_test_clone_pair_count(1)   // 清场
    }
}

// MARK: - 124 轮事件池（预分配 + 原子序票据队列：零 malloc 契约 + 健康计数）

extension RuntimeHookTests {
    private func poolStats() -> (drops: Int, gaps: Int,
                                 evtConsumed: UInt64, evtTicket: UInt64,
                                 fullConsumed: UInt64, fullTicket: UInt64) {
        var drops: CInt = 0, gaps: CInt = 0
        var ec: UInt64 = 0, et: UInt64 = 0, fc: UInt64 = 0, ft: UInt64 = 0
        wxkeep_runtime_test_clone_pool_stats(&drops, &gaps, &ec, &et, &fc, &ft)
        return (Int(drops), Int(gaps), ec, et, fc, ft)
    }

    /// 事件池压测：200 连发捕获（< 256 槽——drain 全程不被调度也零丢弃的
    /// 确定性上界），零丢弃零票洞，最终消费追平开票。
    @Test func cloneEventPoolStressNoDropNoGap() {
        let base = poolStats()
        var captures: CInt = 0, skips: CInt = 0, nomethods0: CInt = 0
        wxkeep_runtime_test_clone_counts(&captures, &skips, &nomethods0)
        let xml = Array("<msg><newmsgid>467688165590299900</newmsgid><fromusr>wxid_pool</fromusr></msg>".utf8)
        for _ in 0..<200 {
            #expect(wxkeep_runtime_test_clone_capture(xml, UInt(xml.count), nil, nil, 0) == 1)
        }
        var now = poolStats()
        #expect(now.drops == base.drops, "200 连发 < 256 槽——即使 drain 未跑也不得丢弃")
        #expect(now.evtTicket == base.evtTicket + 200, "每捕获恰一票")
        // 追平等待（串行队列异步；rd 表未武装 → nomethods 路径，微秒级）
        let ok = waitUntil { [base] in
            self.poolStats().evtConsumed == base.evtTicket + 200
        }
        now = poolStats()
        #expect(ok, "drain 最终追平（5s 超时）")
        #expect(now.gaps == base.gaps, "无票洞")
        #expect(now.drops == base.drops, "全程零丢弃")
        var captures2: CInt = 0, skips2: CInt = 0, nomethods2: CInt = 0
        wxkeep_runtime_test_clone_counts(&captures2, &skips2, &nomethods2)
        #expect(Int(captures2) == Int(captures) + 200, "captures 与票同步推进")
        #expect(Int(nomethods2) >= Int(nomethods0), "未武装态消费走 nomethods（可证惰性）")
    }

    /// full 池压测：200 组配对流（capture→rows 交替），配对记录零丢失入池、
    /// 零丢弃零票洞、消费追平——写点路径零 malloc 契约的等价断言面。
    @Test func cloneFullPoolStressPairedRecords() {
        let base = poolStats()
        let pairs0 = wxkeep_runtime_test_clone_pair_count(1)   // 清槽 + 基线
        let xml = Array("<msg><newmsgid>467688165590299901</newmsgid><fromusr>wxid_fpool</fromusr></msg>".utf8)
        for _ in 0..<200 {
            #expect(wxkeep_runtime_test_clone_capture(xml, UInt(xml.count), nil, nil, 0) == 1)
            #expect(wxkeep_runtime_test_clone_rows(64, nil, nil, nil) == 1)
        }
        #expect(wxkeep_runtime_test_clone_pair_count(0) == pairs0 + 200,
                "200 组配对全部成立（capture→rows 交替=每轮槽位即时消费）")
        var now = poolStats()
        #expect(now.drops == base.drops, "full 池 200 记录 < 256 槽——零丢弃")
        #expect(now.fullTicket == base.fullTicket + 200, "每配对恰一票")
        let ok = waitUntil { [base] in
            self.poolStats().fullConsumed == base.fullTicket + 200
        }
        now = poolStats()
        #expect(ok, "full drain 最终追平（5s 超时）")
        #expect(now.gaps == base.gaps, "无票洞")
        #expect(now.drops == base.drops, "全程零丢弃")
        _ = wxkeep_runtime_test_clone_pair_count(1)   // 清场
    }

    /// 条件等待（默认 5s；事件池测试专用——drain 异步追平面）。
    private func waitUntil(_ timeout: TimeInterval = 5, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return true }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return cond()
    }
}

// MARK: - V3-M3 负控（108 轮：charter M3「坏 XML 不触发插入」的捕获/配对段）

extension RuntimeHookTests {
    /// 确定性畸形语料（LCG 字节流 + 真实撤回 XML 的结构化变异）驱动克隆
    /// 捕获/配对通路，钉死两条不变量：
    /// ① **捕获判定 ≡ 提取判定**——capture==1 当且仅当缓冲确有可解析的
    ///    非零 `<newmsgid>`（同一 extract_tag_u64 语义；坏 XML 永不进
    ///    捕获/派发链，R6 插入直调表接入后断言面自然延伸为「不入队不插入」）；
    /// ② **提取失败的语料绝不暂存配对槽**——随后写点事件 clpair 零推进
    ///    （配对=完整记录的唯一起点，负控即「坏输入造不出记录」）。
    @Test func cloneCaptureFuzzNegativeControl() {
        // 语料 1：真实撤回 XML 的结构化变异（截断/翻位/空值/全零/非数字）
        let real = "<sysmsg type=\"revokemsg\"><revokemsg><newmsgid>467688165590285900</newmsgid>"
            + "<fromusr>wxid_fuzz</fromusr><replacemsg>\"张三\" 撤回了一条消息</replacemsg>"
            + "</revokemsg></sysmsg>"
        var corpus: [[UInt8]] = []
        let realBytes = Array(real.utf8)
        for frac in [0, 5, 21, 22, 40, 60, 90, 99, 100] {   // 截断（含 <newmsgid> 前后各点）
            corpus.append(Array(realBytes.prefix(max(0, realBytes.count * frac / 100))))
        }
        corpus.append(Array(("<msg><newmsgid></newmsgid></msg>").utf8))          // 空值
        corpus.append(Array(("<msg><newmsgid>000000</newmsgid></msg>").utf8))    // 全零
        corpus.append(Array(("<msg><newmsgid>abcdef</newmsgid></msg>").utf8))    // 非数字
        corpus.append(Array(("<msg><newmsgid>-42</newmsgid></msg>").utf8))       // 符号形态
        corpus.append(Array(("<msg><newmsgid>123</new-msgid></msg>").utf8))      // 闭标签畸形
        corpus.append(Array(("<msg><newmsgid>467688165590285900</newmsgid>"
            + "<newmsgid>1</newmsgid></msg>").utf8))                              // 双 tag（取首段）
        // 语料 2：LCG 随机字节（大多无 tag；偶发命中由不变量①约束——不预判）
        var state: UInt64 = 0xF00D_BEEF_CAFE_2026
        for _ in 0..<400 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let n = Int((state >> 33) % 96)
            corpus.append((0..<n).map { _ in UInt8(truncatingIfNeeded: state &* 2654435761 >> 24) })
        }
        // 语料 3：正控（合法可提取——不变量①的双向采样，防「全负例假绿」）
        corpus.append(Array(("<msg><newmsgid>7</newmsgid></msg>").utf8))
        corpus.append(realBytes)

        // 分类（提取判定 = 权威）+ 提取确定性（同缓冲两次同果）
        var extractable = 0
        for buf in corpus {
            var v1: UInt64 = 0, v2: UInt64 = 0
            let e1 = wxkeep_runtime_test_extract_newmsgid(buf, UInt(buf.count), &v1)
            let e2 = wxkeep_runtime_test_extract_newmsgid(buf, UInt(buf.count), &v2)
            #expect(e1 == e2 && (e1 == 0 || v1 == v2), "提取必须确定")
            if e1 == 1 { extractable += 1 }
        }
        #expect(extractable >= 3, "正控必须采样到可提取形态（防全负例假绿）")

        // ① 捕获 ≡ 提取（逐缓冲断言——含随机语料偶发命中面）
        for buf in corpus {
            var v: UInt64 = 0
            let ext = wxkeep_runtime_test_extract_newmsgid(buf, UInt(buf.count), &v)
            let cap = wxkeep_runtime_test_clone_capture(buf, UInt(buf.count), nil, nil, 0)
            #expect(Int(cap) == Int(ext), "捕获判定必须与提取判定一致（len=\(buf.count)）")
        }
        // ② 配对负控：每条提取失败的语料单独归因——清槽 → 喂坏语料 →
        // 写点事件 → clpair 不得推进（坏输入造不出完整记录）。clpair 是
        // 进程生命周期计数器，判据=相对基线零推进。
        let baseline = wxkeep_runtime_test_clone_pair_count(1)   // 清槽 + 基线
        for buf in corpus {
            var v: UInt64 = 0
            guard wxkeep_runtime_test_extract_newmsgid(buf, UInt(buf.count), &v) == 0 else {
                continue
            }
            _ = wxkeep_runtime_test_clone_capture(buf, UInt(buf.count), nil, nil, 0)
            _ = wxkeep_runtime_test_clone_rows(64, nil, nil, nil)
            #expect(wxkeep_runtime_test_clone_pair_count(0) == baseline,
                    "坏 XML（len=\(buf.count)）不得暂存配对槽——写点事件后 clpair 零推进")
        }
        _ = wxkeep_runtime_test_clone_pair_count(1)   // 清场
    }
}

// MARK: - 110 轮回归（SLOT 落点门 / R6 clsvc 证据步 / wire 字段）

extension RuntimeHookTests {
    /// P0 落点双门：SLOT 预置非零 → 生产 try_slot_fill 必须拒装（真零门）；
    /// 预置零 → 照常武装。同 UUID 漂移下入口 12B 恰为 __objc_stubs 原生
    /// 三连时，解码出的 slot 指向非零引用槽——无门直写 = 野写/只读页崩。
    @Test func slotGateRejectsNonZeroSlot() {
        #if arch(arm64)
        #expect(wxkeep_runtime_test_slot_gate(1) == 1,
                "SLOT 非零 → 真零门拒装（返回 1）")
        #expect(wxkeep_runtime_test_slot_gate(0) == 0,
                "SLOT 为零 → 照常武装（返回 0，与 slot_chain 互证）")
        #else
        #expect(wxkeep_runtime_test_slot_gate(1) == -2)
        #endif
    }

    /// R6 证据步：clsvc 身份门——vtable 词与 base+行偏移一致才命中。
    /// 非零 clsvc = 「x19=consumer this + 成员服务对象」运行时假设成立的
    /// 真机证据位（R6 接线按 msgid 重查的钥匙）。
    @Test func cloneSvcEvidenceGate() {
        #expect(wxkeep_runtime_test_clone_svc(0, nil) == 1,
                "vtable 匹配 → clsvc 命中 +1")
        #expect(wxkeep_runtime_test_clone_svc(1, nil) == 0,
                "vtable 失配 → 不命中（垃圾寄存器值不放大为任何动作）")
    }

    /// wire 字段：clone_svc_vtable 合法 hex 接受；坏值整行拒绝（假门比没门糟）。
    @Test func cloneSvcVtableRowParse() {
        let row = #"{"build":"270135","uuid":"0c2f01c0-c197-3286-901d-70e1d007a1c0","arch":"arm64","hook_off":"0x4d1f8d8","msg_arg":1,"xml_sso_off":0,"expected":"F85FBCA9F65701A9F44F02A9FD7B03A9","clone_hook_off":"0x4cd5e8c","clone_expected":"FFC302D1FC6F05A9FA6706A9F85F07A9""#
        let good = #"{"hooks":["# + row + #","clone_svc_vtable":"0x9deeb48"}]}"#
        #expect(wxkeep_runtime_test_parse_hooks(good, UInt(good.utf8.count)) == 1)
        let bad = #"{"hooks":["# + row + #","clone_svc_vtable":"9deeb4ZZ"}]}"#
        #expect(wxkeep_runtime_test_parse_hooks(bad, UInt(bad.utf8.count)) == 0,
                "坏 hex 的 clone_svc_vtable 必须整行拒绝（位置/比对基准字段宽严一致）")
    }

    /// hook_off 尾部垃圾静默吞修正：严格 hex 解析（与 anchor_va 同规）。
    @Test func hookOffStrictHexParse() {
        func row(_ off: String) -> String {
            #"{"hooks":[{"build":"270135","uuid":"0c2f01c0-c197-3286-901d-70e1d007a1c0","arch":"arm64","hook_off":"\#(off)","msg_arg":1,"xml_sso_off":0,"expected":"F85FBCA9F65701A9F44F02A9FD7B03A9"}]}"#
        }
        #expect(wxkeep_runtime_test_parse_hooks(row("0x4d1f8d8"), UInt(row("0x4d1f8d8").utf8.count)) == 1)
        let junk = row("0x4d1f8d8ZZ")
        #expect(wxkeep_runtime_test_parse_hooks(junk, UInt(junk.utf8.count)) == 0,
                "尾部垃圾的 hook_off 必须整行拒绝（strtoull 静默吞=错址落地）")
    }
}

// MARK: - 111 轮：R6 读路径接线（直调表行门 + key 快照 + worker ABI）

extension RuntimeHookTests {
    /// 九字段成组门：全组在场 → 接受且字段可回读；缺任一/坏 hex/头锚长度
    /// 不符 → 整行拒绝。直调面是最重的放宽，组不完整 = 行作者笔误。
    @Test func cloneRdRowParseGate() {
        let base = #"{"build":"270135","uuid":"0c2f01c0-c197-3286-901d-70e1d007a1c0","arch":"arm64","hook_off":"0x4d1f8d8","msg_arg":1,"xml_sso_off":0,"expected":"F85FBCA9F65701A9F44F02A9FD7B03A9","clone_hook_off":"0x4cd5e8c","clone_expected":"FFC302D1FC6F05A9FA6706A9F85F07A9""#
        let rd = #","clone_rd_lookup":"0x32edaec","clone_rd_lookup_fs":8484,"clone_rd_lookup_head":"E923B96DFC6F01A9FA6702A9F85F03A9","clone_rd_wrap":"0x309ac50","clone_rd_getter":"0x102b740","clone_rd_x2single":"0x571ce74","clone_rd_x2desc":"0xa3de0a70","clone_rd_x2ctx":"0x5720308","clone_rd_key_slot":"0x3a0""#
        func parse(_ s: String) -> Int32 {
            wxkeep_runtime_test_parse_hooks(s, UInt(s.utf8.count))
        }
        // 全组在场：接受 + 字段回读
        let full = #"{"hooks":["# + base + rd + #"}]}"#
        #expect(parse(full) == 1)
        var lookup: CUnsignedLong = 0, wrap: CUnsignedLong = 0, getter: CUnsignedLong = 0
        var x2s: CUnsignedLong = 0, x2d: CUnsignedLong = 0, x2c: CUnsignedLong = 0
        var keyslot: CUnsignedLong = 0, fs: CUnsignedLong = 0
        #expect(wxkeep_runtime_test_hook_row_rd(0, &lookup, &wrap, &getter,
                                                &x2s, &x2d, &x2c, &keyslot, &fs) == 0)
        #expect(lookup == 0x32edaec)
        #expect(wrap == 0x309ac50)
        #expect(getter == 0x102b740)
        #expect(x2s == 0x571ce74)
        #expect(x2d == 0xa3de0a70)
        #expect(x2c == 0x5720308)
        #expect(keyslot == 0x3a0)
        #expect(fs == 8484)
        // 缺任一字段（去掉 x2ctx）：整组拒绝 → 整行拒绝
        let partial = #"{"hooks":["# + base
            + #","clone_rd_lookup":"0x32edaec","clone_rd_lookup_fs":8484,"clone_rd_lookup_head":"E923B96DFC6F01A9FA6702A9F85F03A9","clone_rd_wrap":"0x309ac50","clone_rd_getter":"0x102b740","clone_rd_x2single":"0x571ce74","clone_rd_x2desc":"0xa3de0a70","clone_rd_key_slot":"0x3a0"}]}"#
        #expect(parse(partial) == 0, "九字段缺一（x2ctx）→ 整行拒绝")
        // 坏 hex（lookup 带尾部垃圾）：拒绝
        #expect(parse(#"{"hooks":["# + base + rd.replacingOccurrences(
            of: "\"clone_rd_lookup\":\"0x32edaec\"", with: "\"clone_rd_lookup\":\"0x32edaecZZ\"")
            + #"}]}"#) == 0)
        // 头锚长度不符（12B）：拒绝
        #expect(parse(#"{"hooks":["# + base + rd.replacingOccurrences(
            of: "E923B96DFC6F01A9FA6702A9F85F03A9", with: "E923B96DFC6F01")
            + #"}]}"#) == 0)
        // lookup_fs 缺失（组内必选，非可选）：拒绝
        #expect(parse(#"{"hooks":["# + base + rd.replacingOccurrences(
            of: "\"clone_rd_lookup_fs\":8484,", with: "")
            + #"}]}"#) == 0)
        // rd 组不在场的行照常接受（向后兼容——旧行不受影响）
        #expect(parse(#"{"hooks":["# + base + #"}]}"#) == 1)
    }

    /// M4 插入直调表七字段组门（113 轮 R8）：全组在场 → 接受且回读；
    /// 缺任一/坏 hex/头锚长度不符 → 整行拒绝。pub_vt 可选（在/不在均接受，
    /// 回读 pub_gated 区分）。直调面与 rd 组同强度——组不完整 = 行作者笔误。
    @Test func cloneInsRowParseGate() {
        let base = #"{"build":"270135","uuid":"0c2f01c0-c197-3286-901d-70e1d007a1c0","arch":"arm64","hook_off":"0x4d1f8d8","msg_arg":1,"xml_sso_off":0,"expected":"F85FBCA9F65701A9F44F02A9FD7B03A9","clone_hook_off":"0x4cd5e8c","clone_expected":"FFC302D1FC6F05A9FA6706A9F85F07A9""#
        let ins = #","clone_ins_ctor":"0x34597c8","clone_ins_ctor_fs":348,"clone_ins_ctor_head":"FF0305D1FC6F10A9F65711A9F44F12A9","clone_ins_amr":"0x33fd190","clone_ins_amr_fs":2788,"clone_ins_amr_head":"F85FBCA9F65701A9F44F02A9FD7B03A9","clone_ins_msg_vt":"0x9f24930""#
        func parse(_ s: String) -> Int32 {
            wxkeep_runtime_test_parse_hooks(s, UInt(s.utf8.count))
        }
        // 全组在场（pub_vt 不带 = 探针-only 形态，270135 现役）：接受 + 回读
        let full = #"{"hooks":["# + base + ins + #"}]}"#
        #expect(parse(full) == 1)
        var ctorOff: CUnsignedLong = 0, amrOff: CUnsignedLong = 0, msgVt: CUnsignedLong = 0
        var pubVt: CUnsignedLong = 0, ctorFs: CUnsignedLong = 0, amrFs: CUnsignedLong = 0
        var pubGated: Int32 = 0
        #expect(wxkeep_runtime_test_hook_row_ins(0, &ctorOff, &amrOff, &msgVt,
                                                 &pubVt, &ctorFs, &amrFs, &pubGated) == 0)
        #expect(ctorOff == 0x34597c8)
        #expect(amrOff == 0x33fd190)
        #expect(msgVt == 0x9f24930)
        #expect(ctorFs == 348)
        #expect(amrFs == 2788)
        #expect(pubGated == 0, "pub_vt 不带 = 探针-only（认证门关闭）")
        // pub_vt 带上（认证门形态）：同样接受，回读 pub_gated=1
        let gated = #"{"hooks":["# + base + ins + #","clone_ins_pub_vt":"0x9deeb48"}]}"#
        #expect(parse(gated) == 1)
        #expect(wxkeep_runtime_test_hook_row_ins(0, nil, nil, nil,
                                                 &pubVt, nil, nil, &pubGated) == 0)
        #expect(pubVt == 0x9deeb48 && pubGated == 1)
        // 缺任一字段（去掉 amr_head 带尾逗号）：整组拒绝 → 整行拒绝
        let partial = #"{"hooks":["# + base + ins.replacingOccurrences(
            of: "\"clone_ins_amr_head\":\"F85FBCA9F65701A9F44F02A9FD7B03A9\",", with: "")
            + #"}]}"#
        #expect(parse(partial) == 0, "七字段缺一（amr_head）→ 整行拒绝")
        // 坏 hex（ctor 带尾部垃圾）：拒绝
        #expect(parse(#"{"hooks":["# + base + ins.replacingOccurrences(
            of: "\"clone_ins_ctor\":\"0x34597c8\"", with: "\"clone_ins_ctor\":\"0x34597c8ZZ\"")
            + #"}]}"#) == 0)
        // 头锚长度不符（ctor_head 8B）：拒绝
        #expect(parse(#"{"hooks":["# + base + ins.replacingOccurrences(
            of: "FF0305D1FC6F10A9F65711A9F44F12A9", with: "FF0305D1FC6F10A9")
            + #"}]}"#) == 0)
        // amr_fs 缺失（组内必选）：拒绝
        #expect(parse(#"{"hooks":["# + base + ins.replacingOccurrences(
            of: "\"clone_ins_amr_fs\":2788,", with: "")
            + #"}]}"#) == 0)
        // pub_vt 单独在场而组不在场：拒绝（认证门不脱离组存在）
        #expect(parse(#"{"hooks":["# + base + #","clone_ins_pub_vt":"0x9deeb48"}]}"#) == 0)
        // 体检第六轮 P2：克隆套件顶层门——完整 ins 组而无克隆对（缝缺失/
        // 键名笔误形态）此前被静默接受+丢字段（能力丧失零信号），现整行拒
        #expect(parse(#"{"hooks":[{"build":"270135","uuid":"0c2f01c0-c197-3286-901d-70e1d007a1c0","arch":"arm64","hook_off":"0x4d1f8d8","msg_arg":1,"xml_sso_off":0,"expected":"F85FBCA9F65701A9F44F02A9FD7B03A9","# + ins.dropFirst() + #"}]}"#) == 0,
                   "ins 组在场而克隆对缺失 → 整行拒绝（孤儿字段静默丢弃已修）")
        // rd 组同构洞（111 轮遗留，一并收口）——单键即可触发顶层门
        #expect(parse(#"{"hooks":[{"build":"270135","uuid":"0c2f01c0-c197-3286-901d-70e1d007a1c0","arch":"arm64","hook_off":"0x4d1f8d8","msg_arg":1,"xml_sso_off":0,"expected":"F85FBCA9F65701A9F44F02A9FD7B03A9","clone_rd_wrap":"0x309ac50"}]}"#) == 0,
                   "rd 组在场而克隆对缺失 → 整行拒绝")
        // x64 行带克隆套件字段（有对/无对两种形态）：均拒
        let x64base = #"{"build":"270135","uuid":"661e436d-ae61-3413-a867-841f042ddc12","arch":"x86_64","hook_off":"0x5503730","msg_arg":1,"xml_sso_off":0,"expected":"554889E54157415641554154""#
        #expect(parse(#"{"hooks":["# + x64base + #","clone_svc_vtable":"0x9deeb48"}]}"#) == 0,
                   "x64 行带套件字段（无对形态）→ 整行拒绝")
        #expect(parse(#"{"hooks":["# + x64base + #","clone_hook_off":"0x4cd5e8c","clone_expected":"FFC302D1FC6F05A9FA6706A9F85F07A9","clone_ins_msg_vt":"0x9f24930"}]}"#) == 0,
                   "x64 行带套件字段（有对形态）→ 整行拒绝")
        // fs 值域负例：0 与越 2MB 上界
        #expect(parse(#"{"hooks":["# + base + ins.replacingOccurrences(
            of: "\"clone_ins_ctor_fs\":348", with: "\"clone_ins_ctor_fs\":0")
            + #"}]}"#) == 0)
        #expect(parse(#"{"hooks":["# + base + ins.replacingOccurrences(
            of: "\"clone_ins_amr_fs\":2788", with: "\"clone_ins_amr_fs\":2097153")
            + #"}]}"#) == 0)
        // fs 字符串形态按 hex（与 rd 组同款双形态；Swift 侧只产数字，
        // 手写行 hex 串合法——348 的 hex 串 = "0x15c"）
        #expect(parse(#"{"hooks":["# + base + ins.replacingOccurrences(
            of: "\"clone_ins_ctor_fs\":348", with: "\"clone_ins_ctor_fs\":\"0x15c\"")
            + #"}]}"#) == 1)
        // pub_vt 坏 hex / 零值：拒绝
        #expect(parse(#"{"hooks":["# + base + ins + #","clone_ins_pub_vt":"0x9deeb4ZZ"}]}"#) == 0)
        #expect(parse(#"{"hooks":["# + base + ins + #","clone_ins_pub_vt":"0x0"}]}"#) == 0)
        // 头锚大小写混用：hex 解码双形态均收（钉死行为，防将来误收紧）
        #expect(parse(#"{"hooks":["# + base + ins.replacingOccurrences(
            of: "FF0305D1FC6F10A9F65711A9F44F12A9", with: "ff0305d1fc6f10a9f65711a9f44f12a9")
            + #"}]}"#) == 1)
        // 回读缝负例：无 ins 组的行 → -1；idx 越界 → -1
        parse(#"{"hooks":["# + base + #"}]}"#)
        #expect(wxkeep_runtime_test_hook_row_ins(0, nil, nil, nil, nil, nil, nil, nil) == -1,
               "无 ins 组的行回读 → -1")
        #expect(wxkeep_runtime_test_hook_row_ins(99, nil, nil, nil, nil, nil, nil, nil) == -1,
               "idx 越界 → -1")
        // 恢复含组行供后续测试（保持 fixture 状态一致）
        parse(full)
    }

    /// R11 parse 锚定三件套组门（116 轮）：keyctor/fs/head 可选加订——
    /// 任一在场则全三必须完整且合法（缺一/坏 hex/头锚长度不符/fs 域外
    /// → 整行拒绝；rd 组不在场而 keyctor 在场 → 拒绝——加订不脱离主组）。
    @Test func cloneKeyctorRowParseGate() {
        let base = #"{"build":"270135","uuid":"0c2f01c0-c197-3286-901d-70e1d007a1c0","arch":"arm64","hook_off":"0x4d1f8d8","msg_arg":1,"xml_sso_off":0,"expected":"F85FBCA9F65701A9F44F02A9FD7B03A9","clone_hook_off":"0x4cd5e8c","clone_expected":"FFC302D1FC6F05A9FA6706A9F85F07A9""#
        let rd = #","clone_rd_lookup":"0x32edaec","clone_rd_lookup_fs":8484,"clone_rd_lookup_head":"E923B96DFC6F01A9FA6702A9F85F03A9","clone_rd_wrap":"0x309ac50","clone_rd_getter":"0x102b740","clone_rd_x2single":"0x571ce74","clone_rd_x2desc":"0xa3de0a70","clone_rd_x2ctx":"0x5720308","clone_rd_key_slot":"0x3a0""#
        let kc = #","clone_rd_keyctor":"0x4a2b524","clone_rd_keyctor_fs":640,"clone_rd_keyctor_head":"FF0302D1F65705A9F44F06A9FD7B07A9""#
        func parse(_ s: String) -> Int32 {
            wxkeep_runtime_test_parse_hooks(s, UInt(s.utf8.count))
        }
        // 全组 + 三件套：接受（270135 现役形态）
        #expect(parse(#"{"hooks":["# + base + rd + kc + #"}]}"#) == 1)
        var off: CUnsignedLong = 0, fs: CUnsignedLong = 0
        #expect(wxkeep_runtime_test_hook_row_rd(0, nil, nil, nil, nil, nil, nil,
                                               nil, nil) == 0)
        // 三缺一（去掉 head 整对）：整行拒绝
        #expect(parse(#"{"hooks":["# + base + rd + kc.replacingOccurrences(
            of: ",\"clone_rd_keyctor_head\":\"FF0302D1F65705A9F44F06A9FD7B07A9\"", with: "")
            + #"}]}"#) == 0, "keyctor 三件套缺 head → 整行拒绝")
        // 坏 hex：拒绝
        #expect(parse(#"{"hooks":["# + base + rd + kc.replacingOccurrences(
            of: "\"clone_rd_keyctor\":\"0x4a2b524\"", with: "\"clone_rd_keyctor\":\"0x4a2b52Z\"")
            + #"}]}"#) == 0)
        // 头锚长度不符（8B）：拒绝
        #expect(parse(#"{"hooks":["# + base + rd + kc.replacingOccurrences(
            of: "FF0302D1F65705A9F44F06A9FD7B07A9", with: "FF0302D1F65705A9")
            + #"}]}"#) == 0)
        // fs 域外（0 与越 2MB）：拒绝
        #expect(parse(#"{"hooks":["# + base + rd + kc.replacingOccurrences(
            of: "\"clone_rd_keyctor_fs\":640", with: "\"clone_rd_keyctor_fs\":0")
            + #"}]}"#) == 0)
        #expect(parse(#"{"hooks":["# + base + rd + kc.replacingOccurrences(
            of: "\"clone_rd_keyctor_fs\":640", with: "\"clone_rd_keyctor_fs\":2097153")
            + #"}]}"#) == 0)
        // keyctor 在场而 rd 组不在场：拒绝（加订不脱离主组）
        #expect(parse(#"{"hooks":["# + base + kc + #"}]}"#) == 0,
                "keyctor 无 rd 主组 → 整行拒绝")
        // rd 组在而 keyctor 不在：照常接受（向后兼容）
        #expect(parse(#"{"hooks":["# + base + rd + #"}]}"#) == 1)
    }

    /// R14 cm 第三挂点对组门：成对（单边拒）/x64 拒/坏 hex 拒/头锚长度拒/
    /// 不可重定位序言拒；270135 现役值回读。
    @Test func cloneCmRowParseGate() {
        let base = #"{"build":"270135","uuid":"0c2f01c0-c197-3286-901d-70e1d007a1c0","arch":"arm64","hook_off":"0x4d1f8d8","msg_arg":1,"xml_sso_off":0,"expected":"F85FBCA9F65701A9F44F02A9FD7B03A9","clone_hook_off":"0x4cd5e8c","clone_expected":"FFC302D1FC6F05A9FA6706A9F85F07A9""#
        let cm = #","clone_cm_hook_off":"0x31a96d8","clone_cm_expected":"FC6FBCA9F65701A9F44F02A9FD7B03A9""#
        func parse(_ s: String) -> Int32 {
            wxkeep_runtime_test_parse_hooks(s, UInt(s.utf8.count))
        }
        #expect(parse(#"{"hooks":["# + base + cm + #"}]}"#) == 1)
        // 单边拒
        #expect(parse(#"{"hooks":["# + base + #","clone_cm_hook_off":"0x31a96d8"}]}"#) == 0)
        #expect(parse(#"{"hooks":["# + base + #","clone_cm_expected":"FC6FBCA9F65701A9F44F02A9FD7B03A9"}]}"#) == 0)
        // x64 带对拒
        let x64 = #"{"build":"270135","uuid":"661e436d-ae61-3413-a867-841f042ddc12","arch":"x86_64","hook_off":"0x5503730","msg_arg":1,"xml_sso_off":0,"expected":"554889E54157415641554154""#
        #expect(parse(#"{"hooks":["# + x64 + cm + #"}]}"#) == 0)
        // 坏 hex/头锚长度
        #expect(parse(#"{"hooks":["# + base + cm.replacingOccurrences(
            of: "\"clone_cm_hook_off\":\"0x31a96d8\"", with: "\"clone_cm_hook_off\":\"0x31a96d8ZZ\"")
            + #"}]}"#) == 0)
        #expect(parse(#"{"hooks":["# + base + cm.replacingOccurrences(
            of: "FC6FBCA9F65701A9F44F02A9FD7B03A9", with: "FC6FBCA9")
            + #"}]}"#) == 0)
    }

    /// 141 轮版本契约锁：CLI 版本常量 ↔ dylib 自标识串双侧一致（错位 =
    /// 装面版本门失效——改版本必须同轮改 WxkeepVersion.current 与
    /// runtime.m wxkeep_dylib_version_tag 两处并过本锁）。
    @Test func dylibVersionTagMatchesCLI() {
        let tag = String(cString: wxkeep_runtime_test_dylib_version())
        #expect(tag == "WXKEEP_DYLIB_VERSION=\(WxkeepVersion.current)",
                "dylib 自标识 (\(tag)) ≠ CLI 版本 (\(WxkeepVersion.current))")
    }

    /// 143 轮 D① 三面版本锁：CLI 常量 ↔ dylib 自标识 ↔ Formula（version 与
    /// url tag 双字段）。141 轮曾升 version 漏 url tag——tag 断裂态下
    /// `brew install ./Formula/wxkeep.rb` 在 fetch 阶段即死；若按预备态
    /// 补切旧 tag，brew 会以新版本名义装旧代码。改版本三处必须同轮。
    @Test func formulaVersionTagMatchesCLI() throws {
        let formula = try String(contentsOfFile: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()      // Tests/wxkeepTests
            .deletingLastPathComponent()      // Tests
            .deletingLastPathComponent()      // repo root
            .appendingPathComponent("Formula/wxkeep.rb").path, encoding: .utf8)
        let v = WxkeepVersion.current
        #expect(formula.contains("version \"\(v)\""),
                "Formula version 字段 ≠ CLI \(v)——三面必须同轮同步")
        #expect(formula.contains("tag: \"v\(v)\""),
                "Formula url tag ≠ v\(v)——141 轮断裂态复现（tag 落后 version）")
    }

    /// 141 轮版本门扫描器：命中/缺席/NUL 截断/越界长度四形态。
    @Test func dylibVersionTagScanner() {
        let needle = Data("WXKEEP_DYLIB_VERSION=".utf8)
        // 命中（前缀噪声 + NUL 终止）
        var hit = Data(repeating: 0x90, count: 1024)
        hit.append(needle)
        hit.append(Data("0.2.18".utf8))
        hit.append(0)
        #expect(Wxkeep.RuntimeCommand.dylibVersionTag(of: hit) == "0.2.18")
        // 缺席
        #expect(Wxkeep.RuntimeCommand.dylibVersionTag(of: Data(repeating: 0, count: 4096)) == nil)
        // 无版本数字（needle 后直接 NUL）
        var empty = Data(repeating: 0, count: 64)
        empty.append(needle)
        empty.append(0)
        #expect(Wxkeep.RuntimeCommand.dylibVersionTag(of: empty) == nil)
        // 无终止符超长（>31B 仍无 NUL/LF——非 semver 形态拒收）
        var long = Data(repeating: 0x41, count: 128)
        long.append(needle)
        long.append(Data(repeating: 0x42, count: 64))
        #expect(Wxkeep.RuntimeCommand.dylibVersionTag(of: long) == nil)
        // LF 终止同样收（marker/串表邻接形态）
        var lf = Data(repeating: 0, count: 32)
        lf.append(needle)
        lf.append(Data("9.9.9".utf8))
        lf.append(0x0a)
        #expect(Wxkeep.RuntimeCommand.dylibVersionTag(of: lf) == "9.9.9")
    }

    /// R11 parse 锚定链端到端（arm64，141 轮改版——keyctor 直调移除后的
    /// 合同）：**lu 键主路径**——lookup 直挂全局（svc+keyptr）经测试缝注入
    /// → 生产 clone_parse_run：lu 双视图 svc 门 → 24B key 头快照（纯内核
    /// 读）→ 读路径 tail（rd 桩）。keyctor 槽位 = 观察桩（命中即自增页内
    /// 计数器）——**全用例跑完计数器恒 0 = keyctor 零调用锁**（140 续③
    /// UAF 事故的复活面回归防线）。x86_64 跳过。
    @Test func cloneParseChainEndToEnd() {
        #if arch(arm64)
        // 合成 consumer（+0xb78→svc）与 msg 对象（+0x6b0 inner=0——inner
        // 门负例确定性；msg 基址仅扫描发现面用，零宿主直调）
        let consumer = malloc(0xc00)!.assumingMemoryBound(to: UInt64.self)
        let svc = malloc(16)!.assumingMemoryBound(to: UInt64.self)
        let msgObj = malloc(0x6d0)!.assumingMemoryBound(to: UInt64.self)
        defer { free(consumer); free(svc); free(msgObj) }
        memset(UnsafeMutableRawPointer(consumer), 0, 0xc00)
        memset(UnsafeMutableRawPointer(msgObj), 0, 0x6d0)
        consumer[0xb78 / 8] = UInt64(UInt(bitPattern: svc))
        defer { wxkeep_runtime_test_set_lu(0, 0, 0) }   // lu 全局复位（serialized 纪律）
        wxkeep_runtime_test_set_lu(0, 0, 0)

        // JIT 桩单页布局（生产合同 = 同一镜像 base+uint32 offset——base 传 0
        // 会让 rd_abs 截断 64 位桩地址 = SEGV，首版实证）：
        //   0x00 keyctor 观察桩（5 指令 + 计数器指针字面量 @0x14；计数器 @0x80）
        //   0x20 x2single  0x28 x2ctx  0x30 lookup(ret)
        //   0x34 wrap      0x40 getter（msgObj 字面量 @0x58）
        //   0xC0 key 串对象头 24B（长串形态 → 数据 @0x100，18B 十进制 svrid）
        let page = mmap(nil, 4096, PROT_READ | PROT_WRITE | PROT_EXEC,
                        MAP_ANON | MAP_PRIVATE | MAP_JIT, -1, 0)
        #expect(page != MAP_FAILED)
        defer { munmap(page, 4096) }
        let baseAddr = UInt64(UInt(bitPattern: page))
        pthread_jit_write_protect_np(0)
        // keyctor 观察桩：ldr x9,[PC+20]（计数器地址）→ 计数器自增 → ret。
        // 生产已零调用——若任何变异/回归复活 keyctor 直调，本桩被宿主形态
        // 调用时 x0/x1 语义不再对齐，但计数器已 +1 → 末尾零调用锁当场红。
        let kcCode: [UInt32] = [
            0x580000A9,   // ldr x9, #20（PC@0 → 页+0x14 = 计数器地址）
            0xF940012A,   // ldr x10, [x9]
            0x9100054A,   // add x10, x10, #1
            0xF900012A,   // str x10, [x9]
            0xD65F03C0,   // ret
        ]
        kcCode.withUnsafeBufferPointer { cp in
            memcpy(page!, cp.baseAddress, cp.count * 4)
        }
        var counterAddr = baseAddr + 0x80
        memcpy(page! + 0x14, &counterAddr, 8)
        // rd 桩族（x2single/x2ctx 各 2 指令 → lookup@0x30 / wrap@0x34 /
        // getter@0x40，字面量偏移相对各 ldr 自身 PC）
        let rdCode: [UInt32] = [
            0xD2800020, 0xD65F03C0,                     // 0x20 x2single
            0xD2800020, 0xD65F03C0,                     // 0x28 x2ctx
            0xD65F03C0,                                 // 0x30 lookup: ret（哨兵保留）
            0x52800029, 0x3909E009, 0xD65F03C0,         // 0x34 wrap: 设命中位
            0x580000C9, 0xF9000109, 0xD2801209, 0xF9000509, 0xD65F03C0, // 0x40 getter
        ]
        rdCode.withUnsafeBufferPointer { cp in
            memcpy(page! + 0x20, cp.baseAddress, cp.count * 4)
        }
        var objAddr = UInt64(UInt(bitPattern: msgObj))
        memcpy(page! + 0x58, &objAddr, 8)
        // key 串对象头（arm64 变体长串形态：ptr@0 → 0x100、size@8=18、
        // [0x17] MSB 置位）——g_lu_keyptr 的 24B 头快照源
        var keyPtr = baseAddr + 0x100
        var keySize: UInt64 = 18
        memcpy(page! + 0xC0, &keyPtr, 8)
        memcpy(page! + 0xC8, &keySize, 8)
        var flagByte: UInt8 = 0x80
        memcpy(page! + 0xC0 + 0x17, &flagByte, 1)
        let keyStr = Array("467688165590285977".utf8)
        memcpy(page! + 0x100, keyStr, keyStr.count)
        // 夹具自检：生产 sso_key_snapshot 直驱 0xC0 头 → 18B
        var ssoOut = [CChar](repeating: 0, count: 64)
        let snapLen = ssoOut.withUnsafeMutableBufferPointer { op in
            wxkeep_runtime_test_sso_key_snapshot(
                UnsafeRawPointer(page! + 0xC0).assumingMemoryBound(to: UInt8.self),
                op.baseAddress!, 64)
        }
        #expect(snapLen == 18, "夹具 key 头快照 18B（got \(snapLen)）")
        // vtable 门比较 base+off 绝对形（生产=镜像内地址）——合成 base 自洽
        let svcVt = baseAddr + 0x9deeb48
        svc[0] = svcVt
        sys_icache_invalidate(page, 0x120)
        pthread_jit_write_protect_np(1)

        // obj 参数语义（R12）= parse 的 x1 = msg+0x130（XML SSO 成员地址）
        let parseX1 = msgObj + 0x130 / 8   // UInt64 步进

        func invoke(_ cand: UnsafeMutablePointer<UInt64>,
                    _ obj: UnsafeMutablePointer<UInt64>) -> Int32 {
            wxkeep_runtime_test_clone_parse_invoke(
                CUnsignedLongLong(UInt(bitPattern: cand)),
                CUnsignedLongLong(UInt(bitPattern: obj)),
                CUnsignedLong(baseAddr),                    // keyctor 观察桩 @0
                CUnsignedLong(baseAddr + 0x30),             // lookup
                CUnsignedLong(baseAddr + 0x34),             // wrap
                CUnsignedLong(baseAddr + 0x40),             // getter
                CUnsignedLong(baseAddr + 0x20),             // x2single
                CUnsignedLong(baseAddr + 0x28),             // x2ctx
                CUnsignedLong(baseAddr), CUnsignedLong(0x9deeb48))
        }

        var svc2: Int32 = 0, keys: Int32 = 0, miss0: Int32 = 0
        wxkeep_runtime_test_clone_rd_counts(nil, &miss0, nil, nil, &keys, nil, &svc2)
        // ① lu 主视图 + 键：链全通（lookup ret=哨兵→wrap 设命中位→getter
        // 返回 msgObj→inner=0 → kRdHit|kRdGet = 3）
        wxkeep_runtime_test_set_lu(UInt64(UInt(bitPattern: svc)), baseAddr + 0xC0, 7)
        let r = invoke(consumer, parseX1)
        #expect(r == 3, "lu 主视图链 tail 全通（got r=\(r)）")
        var svc2b: Int32 = 0, keysb: Int32 = 0, missb: Int32 = 0
        wxkeep_runtime_test_clone_rd_counts(nil, &missb, nil, nil, &keysb, nil, &svc2b)
        #expect(svc2b == svc2 + 1, "clsvc2 +1")
        #expect(keysb == keys + 1, "clkey +1（lu 快照产出）")
        #expect(missb == miss0, "全通路径不推进 clmissq（parse_invoke 直驱 clone_parse_run，不经 worker 计数面）")
        // ② lu 第二接口视图（140 续实弹形态：[lu_svc]=svc_vt−0x16a0）——
        // lu 门 + core 第五门双视图皆过（140 续四处门点修复曾漏 core 严格
        // 比对，此形态在 core 被拒、M4 链不可达——141 轮全门点统一锁）
        svc[0] = svcVt - 0x16a0
        let r2 = invoke(consumer, parseX1)
        #expect(r2 == 3, "lu 第二接口视图链全通（got r=\(r2)）")
        var svc2c: Int32 = 0, keysc: Int32 = 0
        wxkeep_runtime_test_clone_rd_counts(nil, nil, nil, nil, &keysc, nil, &svc2c)
        #expect(svc2c == svc2b + 1, "第二视图也计 clsvc2（同一对象身份）")
        #expect(keysc == keysb + 1, "第二视图键照常采集")
        // ③ 键 miss（lu keyptr 无效）：r=0 + clmissq+1 + clkey 不动 +
        // keyctor 零调用（观察桩计数不变——下方⑤统一断言）
        wxkeep_runtime_test_set_lu(UInt64(UInt(bitPattern: svc)), 0, 8)
        svc[0] = svcVt
        let r3 = invoke(consumer, parseX1)
        #expect(r3 == 0, "键 miss → 守卫退出（无 keyctor 回退——140 续③ 移除）")
        var keysm: Int32 = 0, missm: Int32 = 0
        wxkeep_runtime_test_clone_rd_counts(nil, &missm, nil, nil, &keysm, nil, nil)
        // clmissq 是 worker（clone_work_evt）计数面——parse_invoke 直驱不动；
        // 键 miss 的判据 = r=0 + clkey 不动 + keyctor 观察桩零调用（⑦）
        #expect(missm == missb, "clmissq 是 worker 面——直驱不经")
        #expect(keysm == keysc, "键 miss 不推进 clkey")
        // ④ 候选身份错：lu svc vtable 失配 → r=0
        svc[0] = baseAddr + 0x12345
        #expect(invoke(consumer, parseX1) == 0, "svc vtable 失配 → 守卫退出")
        // ⑤ obj 死（parse x1 无效）：零解引用面——r=0 不崩
        svc[0] = svcVt
        #expect(invoke(consumer, UnsafeMutablePointer<UInt64>(bitPattern: 8 + 0x130 / 8)!) == 0,
                "obj 死 → 守卫退出（异步面零宿主直调）")
        // ⑥ R12 扫描路（lu 关）：consumer2 无 +0xb78 合同位、svc 指针在
        // +0x20、svc 呈第二接口视图——扫描发现计 clsvc2，但无键 → r=0
        //（key=<miss> px0 证据行；keyctor 观察桩仍零调用）
        wxkeep_runtime_test_set_lu(0, 0, 0)
        let consumer2 = malloc(0xc00)!.assumingMemoryBound(to: UInt64.self)
        defer { free(consumer2) }
        memset(UnsafeMutableRawPointer(consumer2), 0, 0xc00)
        consumer2[0x20 / 8] = UInt64(UInt(bitPattern: svc))
        svc[0] = svcVt - 0x16a0
        let r6 = invoke(consumer2, parseX1)
        #expect(r6 == 0, "扫描路发现 svc 但无键 → r=0（键唯一来源=lu 快照）")
        var svc2s: Int32 = 0
        wxkeep_runtime_test_clone_rd_counts(nil, nil, nil, nil, nil, nil, &svc2s)
        // svc2c 后另有三拍：③（lu 主视图键 miss）、⑤（lu 主视图 obj 死——
        // lu 门与 obj 无关）、⑥（scan 第二视图发现）——各 +1
        #expect(svc2s == svc2c + 3, "扫描发现（第二视图）计 clsvc2（③⑤⑥ 三拍）")
        // ⑦ keyctor 零调用锁：观察桩计数器恒 0（全用例跑完——生产链上
        // 不存在任何 keyctor 直调面；复活即红）
        var kcCalls: UInt64 = 0
        memcpy(&kcCalls, page! + 0x80, 8)
        #expect(kcCalls == 0, "keyctor 观察桩零调用（got \(kcCalls)）——141 轮移除锁")
        #endif
    }

    /// M4 插入 ABI 端到端（arm64）：MAP_JIT 桩 ctor（sret 写 vtable+ctl）/
    /// amr（计数器自增）经**生产 clone_ins_run** 调用——sret 换址（x8）、
    /// 三参直译、vtable 双读门、pair/outvec 装配。探针分支用合成 svc 形态
    /// 驱生产 clone_ins_probe（含认证门命中/失配）。x86_64 宿主跳过。
    @Test func cloneInsAbiAndProbeEndToEnd() {
        #if arch(arm64)
        // JIT 桩页布局（字节偏移；ctor 桩 40B = 5 指令 + pad + 双字面量
        //@+24(vtable 词)/@+32(ctl 词)——ctl 是指针形控制块，门判别
        // >0x10000；amr 桩 32B 单字面量@+24）：
        //   0:  ctor_ok     —— [x8]=lit1(msg_vt 词)、[x8+0x18]=lit2(ctl)
        //   40: ctor_badctl —— 同上但 ctl 字面量=0（空路径）
        //   80: ctor_badvt  —— vtable 字面量 = 毒值 0xdeadbeef
        //   120: amr        —— ldr x9,#24; ldr x10,[x9]; add x10,#1;
        //                       str x10,[x9]; ret（字面量 = 计数器地址）
        let page = mmap(nil, 4096, PROT_READ | PROT_WRITE | PROT_EXEC,
                        MAP_ANON | MAP_PRIVATE | MAP_JIT, -1, 0)
        #expect(page != MAP_FAILED)
        defer { munmap(page, 4096) }
        // ctor：双字面量写 sret
        let ctorStub: [UInt32] = [
            0x580000C9,              // ldr x9, #24（字面量1 @+24 = vtable 词）
            0x580000EA,              // ldr x10, #28（PC@+4 → 字面量2 @+32 = ctl 词）
            0xF9000109,              // str x9, [x8]
            0xF9000D0A,              // str x10, [x8, #0x18]
            0xD65F03C0,              // ret
        ]
        // amr：记录 (x0, pair[0..1]) 到堆 + 计数器自增——钉死 AMR 合同
        //（x0=publisher、x1=&16B pair{obj,ctl}：生产代码装配的是
        // {pair_obj, ctor_ctl}，桩把它们落堆供断言）
        // 布局：9 指令 + pad@36 + 三字面量 @40(计数器)/@48(记录槽)/空
        // （编码由 clang 汇编器生成——手算 imm19/imm12 易错，先例：
        // 本桩首版三处编码错全靠 objdump 复核揪出）
        let amrStub: [UInt32] = [
            0x58000189,              // ldr x9, #48（字面量1 @+48 = 计数器地址；体 44B 后）
            0x580001AA,              // ldr x10, #52（PC@+4 → 字面量2 @+56 = 记录槽）
            0xF940012B,              // ldr x11, [x9]
            0x9100056B,              // add x11, x11, #1
            0xF900012B,              // str x11, [x9]
            0xF9000140,              // str x0, [x10]           ; 记录 publisher
            0xF9400031,              // ldr x17, [x1]           ; pair.obj
            0xF9000551,              // str x17, [x10, #8]
            0xF9400431,              // ldr x17, [x1, #8]       ; pair.ctl
            0xF9000951,              // str x17, [x10, #0x10]
            0xD65F03C0,              // ret
        ]
        let baseAddr = UInt64(UInt(bitPattern: page))
        // amr 计数器放**堆**（不在 JIT 页）：桩执行时页已回到写保护态，
        // 页内写 = SIGBUS（桩只许执行，数据副作用落堆）。
        var counter: UInt64 = 0
        let counterSlot = malloc(8)!.assumingMemoryBound(to: UInt64.self)
        counterSlot.pointee = 0
        let amrRec = malloc(24)!.assumingMemoryBound(to: UInt64.self)
        memset(amrRec, 0, 24)
        defer { free(counterSlot); free(amrRec) }
        let counterAddr = UInt64(UInt(bitPattern: counterSlot))
        let amrRecAddr = UInt64(UInt(bitPattern: amrRec))
        func writeCtor(_ off: Int, vt: UInt64, ctl: UInt64) {
            ctorStub.withUnsafeBufferPointer { cp in
                memcpy(page! + off, cp.baseAddress, ctorStub.count * 4)
            }
            var v1 = vt, v2 = ctl
            memcpy(page! + off + 24, &v1, 8)
            memcpy(page! + off + 32, &v2, 8)
        }
        let msgVtOff: UInt64 = 0x9f24930
        pthread_jit_write_protect_np(0)
        writeCtor(0, vt: baseAddr + msgVtOff, ctl: 0x1122_3000)
        writeCtor(40, vt: baseAddr + msgVtOff, ctl: 0)
        writeCtor(80, vt: 0xdeadbeef, ctl: 0x1122_3000)
        amrStub.withUnsafeBufferPointer { cp in
            memcpy(page! + 120, cp.baseAddress, amrStub.count * 4)
        }
        var litCounter = counterAddr
        var litRec = amrRecAddr
        memcpy(page! + 120 + 48, &litCounter, 8)
        memcpy(page! + 120 + 56, &litRec, 8)
        sys_icache_invalidate(page, 0x100)
        pthread_jit_write_protect_np(1)

        let publisher = UnsafeMutableRawPointer(bitPattern: 0x5566_0000)!
        let container = UnsafeMutableRawPointer(bitPattern: 0x7788_0000)!
        let source = UnsafeMutableRawPointer(bitPattern: 0x99aa_0000)!

        // 正路径：ctor 门过 + AMR 调用（计数器 +1）
        let r1 = wxkeep_runtime_test_clone_ins_invoke(
            CUnsignedLongLong(UInt(bitPattern: publisher)),
            CUnsignedLongLong(UInt(bitPattern: container)),
            CUnsignedLongLong(UInt(bitPattern: source)),
            CUnsignedLongLong(UInt(bitPattern: UnsafeMutableRawPointer(bitPattern: 0x5600_0000)!)),
            CUnsignedLong(baseAddr), CUnsignedLong(baseAddr + 120),
            CUnsignedLong(baseAddr), CUnsignedLong(msgVtOff))
        #expect(r1 == 3, "ctor 门过 + AMR 已调（got r=\(r1)）")
        counter = counterSlot.pointee
        #expect(counter == 1, "AMR 桩恰好被调一次")
        // pair 合同锁：x0=publisher、pair={pair_obj 入参, ctor sret 的 ctl}
        #expect(amrRec[0] == 0x5566_0000, "AMR x0=publisher")
        #expect(amrRec[1] == 0x5600_0000, "pair.obj=显式 pair_obj 入参（非 vtable 值）")
        #expect(amrRec[2] == 0x1122_3000, "pair.ctl=ctor sret+0x18")

        // 负控 ①：sret vtable 失配 → 守卫退出（AMR 不调）
        let r2 = wxkeep_runtime_test_clone_ins_invoke(
            CUnsignedLongLong(UInt(bitPattern: publisher)),
            CUnsignedLongLong(UInt(bitPattern: container)),
            CUnsignedLongLong(UInt(bitPattern: source)),
            CUnsignedLongLong(UInt(bitPattern: UnsafeMutableRawPointer(bitPattern: 0x5600_0000)!)),
            CUnsignedLong(baseAddr + 80), CUnsignedLong(baseAddr + 120),
            CUnsignedLong(baseAddr), CUnsignedLong(msgVtOff))
        #expect(r2 == 0, "ctor sret vtable 失配 → 绝不进入 AMR")
        counter = counterSlot.pointee
        #expect(counter == 1, "负控路径 AMR 计数不动")

        // 负控 ②：ctl@+0x18 空（宿主 execute 体同款判别位）→ 守卫退出
        let r3 = wxkeep_runtime_test_clone_ins_invoke(
            CUnsignedLongLong(UInt(bitPattern: publisher)),
            CUnsignedLongLong(UInt(bitPattern: container)),
            CUnsignedLongLong(UInt(bitPattern: source)),
            CUnsignedLongLong(UInt(bitPattern: UnsafeMutableRawPointer(bitPattern: 0x5600_0000)!)),
            CUnsignedLong(baseAddr + 40), CUnsignedLong(baseAddr + 120),
            CUnsignedLong(baseAddr), CUnsignedLong(msgVtOff))
        #expect(r3 == 0, "ctl 空 → 守卫退出")

        // 负控 ③：非法句柄（container=0——ctor 会读 [x1+0x20]，绝不透传）
        let r4 = wxkeep_runtime_test_clone_ins_invoke(
            CUnsignedLongLong(UInt(bitPattern: publisher)), 0,
            CUnsignedLongLong(UInt(bitPattern: source)),
            CUnsignedLongLong(UInt(bitPattern: UnsafeMutableRawPointer(bitPattern: 0x5600_0000)!)),
            CUnsignedLong(baseAddr), CUnsignedLong(baseAddr + 120),
            CUnsignedLong(baseAddr), CUnsignedLong(msgVtOff))
        #expect(r4 == 0, "句柄门在宿主调用之前——零指针绝不进 ctor")

        // 负控 ④：pair_obj=0（AMR 体首读 [pair.obj]/[+0x10]——零句柄绝不进 AMR）
        let r5 = wxkeep_runtime_test_clone_ins_invoke(
            CUnsignedLongLong(UInt(bitPattern: publisher)),
            CUnsignedLongLong(UInt(bitPattern: container)),
            CUnsignedLongLong(UInt(bitPattern: source)), 0,
            CUnsignedLong(baseAddr), CUnsignedLong(baseAddr + 120),
            CUnsignedLong(baseAddr), CUnsignedLong(msgVtOff))
        #expect(r5 == 0, "pair 对象位零句柄 → 守卫退出（不进 ctor/AMR）")

        // 护栏：kCloneMaxInserts=8 次进程封顶（attempts 计——含失败尝试）
        var inserts0: Int32 = 0
        wxkeep_runtime_test_clone_ins_counts(nil, nil, nil, &inserts0, nil)
        var refused = false
        for _ in 0..<(16 - Int(inserts0)) {
            let r = wxkeep_runtime_test_clone_ins_invoke(
                CUnsignedLongLong(UInt(bitPattern: publisher)),
                CUnsignedLongLong(UInt(bitPattern: container)),
                CUnsignedLongLong(UInt(bitPattern: source)),
                CUnsignedLongLong(UInt(bitPattern: UnsafeMutableRawPointer(bitPattern: 0x5600_0000)!)),
                CUnsignedLong(baseAddr), CUnsignedLong(baseAddr + 120),
                CUnsignedLong(baseAddr), CUnsignedLong(msgVtOff))
            if r == 0 { refused = true; break }
        }
        #expect(refused, "插入护栏 8 次/进程封顶后拒绝再调")
        var inserts1: Int32 = 0
        wxkeep_runtime_test_clone_ins_counts(nil, nil, nil, &inserts1, nil)
        #expect(inserts1 >= 8, "attempts 计数越过封顶（含被拒尝试，got \(inserts1)）")
        counter = counterSlot.pointee
        #expect(counter == 6, "恰 8 次 admitted：首调 1 + 循环 prev=3..7 共 5 次全达 AMR（got \(counter)）")

        // 探针：合成 svc（[svc+8]=holder、[holder]=vtable 词）驱动生产
        // clone_ins_probe——认证门命中/失配/链断三态。
        let svc = malloc(0x20)!.assumingMemoryBound(to: UInt64.self)
        let holder = malloc(0x90)!.assumingMemoryBound(to: UInt64.self)   // 0x90：+0x78 容器链槽
        let msgObj = malloc(0x30)!.assumingMemoryBound(to: UInt64.self)
        // R9 容器候选链三跳实体：[holder+0x78]=P → *P=container → [container+0x20]
        let c78Slot = malloc(8)!.assumingMemoryBound(to: UInt64.self)
        let cntObj = malloc(0x30)!.assumingMemoryBound(to: UInt64.self)
        defer { free(svc); free(holder); free(msgObj); free(c78Slot); free(cntObj) }
        memset(UnsafeMutableRawPointer(svc), 0, 0x20)
        memset(UnsafeMutableRawPointer(holder), 0, 0x90)
        memset(UnsafeMutableRawPointer(msgObj), 0, 0x30)
        memset(UnsafeMutableRawPointer(cntObj), 0, 0x30)
        svc[1] = UInt64(UInt(bitPattern: holder))           // [svc+8] = holder
        holder[0] = 0x100000 + 0x9f24930                    // [[svc+8]] = vtable
        msgObj[0] = 0x100000 + 0x9f24930                    // msg vtable 证据字
        msgObj[2] = 0x1234                                  // +0x10 形态证据字
        msgObj[4] = 0xAABB_CCDD                             // +0x20 原消息上下文证据字
        c78Slot.pointee = UInt64(UInt(bitPattern: cntObj))
        holder[0x78 / 8] = UInt64(UInt(bitPattern: c78Slot))  // [holder+0x78] = P
        cntObj[4] = 0x4455_6677                               // [container+0x20]
        var probes0: Int32 = 0, matches0: Int32 = 0, caps0: Int32 = 0
        wxkeep_runtime_test_clone_ins_counts(&probes0, &matches0, nil, nil, &caps0)
        // 命中：base=0x100000、pub_vt=0x9f24930 与 holder vtable 一致；
        // 容器链三跳全读 → cnt_caps +1（r9pub 行）
        wxkeep_runtime_test_clone_ins_probe(CUnsignedLongLong(UInt(bitPattern: svc)),
                                            CUnsignedLongLong(UInt(bitPattern: msgObj)),
                                            0x100000, 0x9f24930)
        var probes1: Int32 = 0, matches1: Int32 = 0, caps1: Int32 = 0
        wxkeep_runtime_test_clone_ins_counts(&probes1, &matches1, nil, nil, &caps1)
        #expect(probes1 == probes0 + 1 && matches1 == matches0 + 1, "探针成功 + 认证门命中")
        #expect(caps1 == caps0 + 1, "容器候选链三跳全读计数 +1")
        // 失配：pub_vt 给错值 → probes +1、matches 不动（容器链独立于门，caps 继续 +1）
        wxkeep_runtime_test_clone_ins_probe(CUnsignedLongLong(UInt(bitPattern: svc)),
                                            CUnsignedLongLong(UInt(bitPattern: msgObj)),
                                            0x100000, 0x111)
        var probes2: Int32 = 0, matches2: Int32 = 0, caps2: Int32 = 0
        wxkeep_runtime_test_clone_ins_counts(&probes2, &matches2, nil, nil, &caps2)
        #expect(probes2 == probes1 + 1 && matches2 == matches1, "失配只计探针不计命中")
        #expect(caps2 == caps1 + 1, "容器链与认证门正交")
        // 链断：[svc+8]=0 → 零计数推进（证据面不虚报）
        svc[1] = 0
        wxkeep_runtime_test_clone_ins_probe(CUnsignedLongLong(UInt(bitPattern: svc)),
                                            CUnsignedLongLong(UInt(bitPattern: msgObj)),
                                            0x100000, 0x9f24930)
        var probes3: Int32 = 0, caps3: Int32 = 0
        wxkeep_runtime_test_clone_ins_counts(&probes3, nil, nil, nil, &caps3)
        #expect(probes3 == probes2 && caps3 == caps2, "链断不计探针不计容器链")
        // 链中段断（[holder+0x78] 指向空槽）：探针照计、caps 冻结——
        // r9pub 走 chain-broken 分支（bootlog 面无断言，执行覆盖即可）
        svc[1] = UInt64(UInt(bitPattern: holder))
        c78Slot.pointee = 0
        wxkeep_runtime_test_clone_ins_probe(CUnsignedLongLong(UInt(bitPattern: svc)),
                                            CUnsignedLongLong(UInt(bitPattern: msgObj)),
                                            0x100000, 0x9f24930)
        var probes4: Int32 = 0, caps4: Int32 = 0
        wxkeep_runtime_test_clone_ins_counts(&probes4, nil, nil, nil, &caps4)
        #expect(probes4 == probes3 + 1 && caps4 == caps3, "链中段断：探针+1、caps 冻结")
        #endif
    }

    /// sso_key_snapshot 解码器：短串（内联）/长串（ptr+size）/畸形（0 长度、
    /// 超界 size、坏指针）三态。R6 键快照的唯一解码面。
    @Test func cloneKeySnapshotDecoder() {
        // 短串："467688165590285977"（18B）——libc++ LE：flag = len<<1
        var short = [UInt8](repeating: 0, count: 24)
        let digits = Array("467688165590285977".utf8)
        for (i, b) in digits.enumerated() { short[i] = b }
        short[0x17] = UInt8(digits.count << 1)
        var out = [CChar](repeating: 0, count: 64)
        short.withUnsafeBufferPointer { p in
            out.withUnsafeMutableBufferPointer { o in
                #expect(wxkeep_runtime_test_sso_key_snapshot(
                    UnsafeRawPointer(p.baseAddress!).assumingMemoryBound(to: UInt8.self),
                    o.baseAddress, 64) == 18)
            }
        }
        #expect(String(cString: out) == "467688165590285977")
        // 长串：ptr@0 size@8 cap|MSB@0x10
        let longBytes = [UInt8](repeating: 0x61, count: 40)
        longBytes.withUnsafeBufferPointer { lb in
            var head = [UInt8](repeating: 0, count: 24)
            let ptr = UInt64(UInt(bitPattern: lb.baseAddress!))
            withUnsafeBytes(of: ptr) { for (i, b) in enumerateBytes($0) { head[i] = b } }
            withUnsafeBytes(of: UInt64(40)) { for (i, b) in enumerateBytes($0) { head[8 + i] = b } }
            head[0x17] = 0x80   // MSB = 长串
            var out2 = [CChar](repeating: 0, count: 64)
            head.withUnsafeBufferPointer { h in
                out2.withUnsafeMutableBufferPointer { o in
                    #expect(wxkeep_runtime_test_sso_key_snapshot(
                        UnsafeRawPointer(h.baseAddress!).assumingMemoryBound(to: UInt8.self),
                        o.baseAddress, 64) == 40)
                }
            }
            #expect(String(cString: out2) == String(repeating: "a", count: 40))
            // 空串（flag=0）→ 0
            head[0x17] = 0
            head.withUnsafeBufferPointer { h in
                #expect(wxkeep_runtime_test_sso_key_snapshot(
                    UnsafeRawPointer(h.baseAddress!).assumingMemoryBound(to: UInt8.self),
                    nil, 0) == 0)
            }
        }
    }

    private func enumerateBytes(_ buf: UnsafeRawBufferPointer) -> [(Int, UInt8)] {
        Array(zip(buf.indices, buf))
    }

    /// 配对事件 → 帧内 key 快照端到端：合成 consumer_main 帧（key 串对象
    /// @sp+0x3a0）+ thunk 同款 sp 快照 → 写点配对消费 → clkey= 推进 +
    /// last_key 可回读。svc 捕获在无 vtable 门数据时恒 0（诚实面）。
    @Test func cloneKeyCaptureEndToEnd() {
        _ = wxkeep_runtime_test_clone_pair_count(1)   // 清槽隔离
        // 合成帧：key 短串对象放在 frame+0x3a0
        var frame = [UInt8](repeating: 0, count: 0x400)
        let key = Array("467688165590285977".utf8)
        for (i, b) in key.enumerated() { frame[0x3a0 + i] = b }
        frame[0x3a0 + 0x17] = UInt8(key.count << 1)
        frame.withUnsafeMutableBufferPointer { fp in
            // thunk 原始 sp 语义 = key 地址 − key_slot − 0xE0
            let thunkSp = UInt64(UInt(bitPattern: fp.baseAddress! + 0x3a0)) - 0x3a0 - 0xE0
            wxkeep_runtime_test_set_clone_frame(0, thunkSp, 0x3a0, 1)
            // 暂存 msgid（parse 路径）→ 写点消费（R4 路径）
            let xml = Array("<msg><newmsgid>467688165590285977</newmsgid><fromusr>wxid_k</fromusr></msg>".utf8)
            #expect(wxkeep_runtime_test_clone_capture(xml, UInt(xml.count), nil, nil, 0) == 1)
            var keys: Int32 = 0
            wxkeep_runtime_test_clone_rd_counts(nil, nil, nil, nil, &keys, nil, nil)
            #expect(wxkeep_runtime_test_clone_rows(88, nil, nil, nil) == 1)
            var keysAfter: Int32 = 0
            wxkeep_runtime_test_clone_rd_counts(nil, nil, nil, nil, &keysAfter, nil, nil)
            #expect(keysAfter == keys + 1, "帧内 key 快照成功计数 +1")
            var lastKey = [CChar](repeating: 0, count: 64)
            let len = wxkeep_runtime_test_last_key(&lastKey, 64)
            #expect(len == 18)
            #expect(String(cString: lastKey) == "467688165590285977")
        }
        // 关闭启用位 → 后续事件不再采集（键通道独立于配对）
        wxkeep_runtime_test_set_clone_frame(0, 0, 0, 0)
        _ = wxkeep_runtime_test_clone_pair_count(1)
    }

    /// R6 worker 读路径 ABI 端到端（arm64）：MAP_JIT 页内合成桩五件
    ///（x2single/x2ctx/lookup/wrap/getter——wrap 设命中位、getter sret 写
    /// {obj,ctl}）经**生产 clone_rd_run** 调用：sret 换址（x8）、五参直译、
    /// 命中位 kread、+0x6b0 证据——任一环节的 ABI 错位即刻红。svc 须过
    /// vtable 门（与生产同门）。x86_64 宿主跳过（缝面不依赖宿主 arch）。
    @Test func cloneRdWorkerMarshalingEndToEnd() {
        #if arch(arm64)
        // 合成 svc（vtable 词 = base+svc_vt_off）与 msg_obj（+0x6b0=inner）
        let svc = malloc(16)!.assumingMemoryBound(to: UInt64.self)
        svc[0] = 0x9deeb48
        let msgObj = malloc(0x6c0 + 16)!.assumingMemoryBound(to: UInt64.self)
        memset(msgObj, 0, 0x6d0)
        msgObj[0x6b0 / 8] = 0x5566_0000   // 指针形值（>0x10000 门）
        defer { free(svc); free(msgObj) }

        // JIT 桩页：偏移 0=x2single（movz x0,#1; ret）
        //          +8 =x2ctx（同）；+16=lookup（ret——出参保留调用方哨兵）
        //          +24=wrap（movz w9,#1; strb w9,[x0,#0x278]; ret）
        //          +36=getter（ldr x9,[pc,#24]; str x9,[x8]; movz x9,#0x99;
        //                str x9,[x8,#8]; ret; pad; .quad msgObj）
        let page = mmap(nil, 4096, PROT_READ | PROT_WRITE | PROT_EXEC,
                        MAP_ANON | MAP_PRIVATE | MAP_JIT, -1, 0)
        #expect(page != MAP_FAILED)
        defer { munmap(page, 4096) }
        let code: [UInt32] = [
            0xD2800020, 0xD65F03C0,                     // x2single: movz x0,#1; ret
            0xD2800020, 0xD65F03C0,                     // x2ctx:    同
            0xD65F03C0,                                 // lookup:   ret（哨兵保留）
            0x52800029, 0x3909E009, 0xD65F03C0,         // wrap: movz w9,#1; strb w9,[x0,#0x278]; ret
            0x580000C9, 0xF9000109, 0xD2801209, 0xF9000509, 0xD65F03C0, // getter 5 条
            0x00000000,                                 // 对齐 pad
        ]
        let baseAddr = UInt64(UInt(bitPattern: page))
        code.withUnsafeBufferPointer { cp in
            guard let base = cp.baseAddress else { return }
            pthread_jit_write_protect_np(0)
            memcpy(page, base, code.count * 4)
            // getter 的 obj 字面量（ldr x9,#24 相对 getter 起点 +24 = 页偏移 56）
            var objAddr = UInt64(UInt(bitPattern: msgObj))
            memcpy(page! + 56, &objAddr, 8)
            sys_icache_invalidate(page, 64)
            pthread_jit_write_protect_np(1)
        }
        // 桩偏移（页内字节）：x2s=0 / x2c=8 / lookup=16 / wrap=20 / getter=32
        //（lookup 仅 1 字——此前把 wrap 记 24/getter 记 36，起点落在桩中间）
        let fX2S = baseAddr + 0, fX2C = baseAddr + 8, fLookup = baseAddr + 16
        let fWrap = baseAddr + 20, fGetter = baseAddr + 32

        var hits: Int32 = 0, misses: Int32 = 0, gets: Int32 = 0, inner: Int32 = 0
        wxkeep_runtime_test_clone_rd_counts(&hits, &misses, &gets, &inner, nil, nil, nil)
        // 短键（18 位十进制 svrid——线上主形态）
        let key = "467688165590285977"
        let r = key.withCString { kp in
            wxkeep_runtime_test_clone_rd_invoke(UInt64(UInt(bitPattern: svc)), 0,
                                                kp, Int32(strlen(kp)),
                                                CUnsignedLong(fLookup), CUnsignedLong(fWrap),
                                                CUnsignedLong(fGetter), CUnsignedLong(fX2S),
                                                CUnsignedLong(fX2C), 0, 0x9deeb48)
        }
        #expect(r == 7, "clhit|clget|clinner 全通（got r=\(r)）")
        var h2: Int32 = 0, mi2: Int32 = 0, g2: Int32 = 0, in2: Int32 = 0
        wxkeep_runtime_test_clone_rd_counts(&h2, &mi2, &g2, &in2, nil, nil, nil)
        #expect(h2 == hits + 1 && g2 == gets + 1 && in2 == inner + 1)
        #expect(mi2 == misses, "全通路径不推进 clmissq")
        // 长键（40B > SSO 界 22——长串重建分支）
        let longKey = String(repeating: "s", count: 40)
        let r2 = longKey.withCString { kp in
            wxkeep_runtime_test_clone_rd_invoke(UInt64(UInt(bitPattern: svc)), 0,
                                                kp, Int32(strlen(kp)),
                                                CUnsignedLong(fLookup), CUnsignedLong(fWrap),
                                                CUnsignedLong(fGetter), CUnsignedLong(fX2S),
                                                CUnsignedLong(fX2C), 0, 0x9deeb48)
        }
        #expect(r2 == 7, "长键重建分支同样全通（got r=\(r2)）")
        // 141 轮双视图锁（core 第五门）：svc 呈**第二接口视图**（[svc] =
        // svc_vt − 0x16a0，140 轮冒烟 px0 实弹形态）——140 续四处门点修复
        // 漏了 core 尾巴的严格比对，此形态曾被拒（M4 链 clpub 不可达）。
        svc[0] = 0x9deeb48 - 0x16a0
        let r2v = key.withCString { kp in
            wxkeep_runtime_test_clone_rd_invoke(UInt64(UInt(bitPattern: svc)), 0,
                                                kp, Int32(strlen(kp)),
                                                CUnsignedLong(fLookup), CUnsignedLong(fWrap),
                                                CUnsignedLong(fGetter), CUnsignedLong(fX2S),
                                                CUnsignedLong(fX2C), 0, 0x9deeb48)
        }
        #expect(r2v == 7, "第二接口视图 svc 过 core 双视图门（got r=\(r2v)）")
        // vtable 失配的 svc：守卫退出（0），计数不动
        svc[0] = 0x12345
        let r3 = "1".withCString { kp in
            wxkeep_runtime_test_clone_rd_invoke(UInt64(UInt(bitPattern: svc)), 0,
                                                kp, Int32(strlen(kp)),
                                                CUnsignedLong(fLookup), CUnsignedLong(fWrap),
                                                CUnsignedLong(fGetter), CUnsignedLong(fX2S),
                                                CUnsignedLong(fX2C), 0, 0x9deeb48)
        }
        #expect(r3 == 0, "svc vtable 失配 → 守卫退出（绝不用未验句柄调宿主）")
        var h3: Int32 = 0
        wxkeep_runtime_test_clone_rd_counts(&h3, nil, nil, nil, nil, nil, nil)
        #expect(h3 == h2 + 2, "r2+r2v 两次成功调用的 +2 在案；失配路径不推进 clhit")
        // 空 key：不调（0）
        let r4 = wxkeep_runtime_test_clone_rd_invoke(UInt64(UInt(bitPattern: svc)), 0,
                                                     nil, 0, 0, 0, 0, 0, 0, 0, 0x9deeb48)
        #expect(r4 == 0)
        #endif
    }
}
