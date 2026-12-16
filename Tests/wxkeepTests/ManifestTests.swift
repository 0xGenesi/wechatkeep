import Foundation
import Testing
import CryptoKit
@testable import wxkeep

/// 供应链清单签名校验：OpenSSL(签名端)/CryptoKit(校验端) 互通 + 三态语义。
final class ManifestTests {
    private func makeSignedDir() throws -> (dir: URL, pubB64: String, sigB64: String, cleanup: () -> Void) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-manifest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let config = #" [{"version":"999999","targets":[]}] "#
        try config.write(to: dir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        try "{}".write(to: dir.appendingPathComponent("signatures.json"), atomically: true, encoding: .utf8)

        // 测试密钥对 + 手工 manifest + CryptoKit 签名（与 openssl pkeyutl -rawin 等价）
        let key = Curve25519.Signing.PrivateKey()
        let manifest = Manifest.LoadedManifest(schema: 1, generatedAt: "2026-09-17T00:00:00Z",
                                               files: [
                                                "config.json": (try! Manifest.sha256(fileURL: dir.appendingPathComponent("config.json"))),
                                                "signatures.json": (try! Manifest.sha256(fileURL: dir.appendingPathComponent("signatures.json"))),
                                               ])
        let canonical = Manifest.canonicalData(manifest)!
        let sig = try key.signature(for: canonical)
        let obj: [String: Any] = ["schema": 1, "generated_at": "2026-09-17T00:00:00Z",
                                   "files": manifest.files]
        let json = String(data: try JSONSerialization.data(withJSONObject: obj), encoding: .utf8)!
        try json.write(to: dir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try sig.base64EncodedString().write(to: dir.appendingPathComponent("manifest.sig"), atomically: true, encoding: .utf8)
        let pubB64 = key.publicKey.rawRepresentation.base64EncodedString()
        return (dir, pubB64, sig.base64EncodedString(),
                { try? FileManager.default.removeItem(at: dir) })
    }

    @Test func verifyRoundtripAndTamperDetection() throws {
        // 1) 正常签名 → verified（150 轮：正路径断言补上——此前注释承诺
        //    了 roundtrip 但从未断言，占位废码让后续维护者误判已锁）
        let (dir, pubB64, _, cleanup) = try makeSignedDir()
        defer { cleanup() }
        #expect(Manifest.verify(directory: dir, publicKeyB64: pubB64) == .verified,
                "自产签名 + 同钥公钥必须 verified（名实对齐）")
        let manifestURL = dir.appendingPathComponent("manifest.json")
        let loaded = try JSONDecoder().decode(Manifest.LoadedManifest.self, from: Data(contentsOf: manifestURL))
        let canonical = Manifest.canonicalData(loaded)
        #expect(canonical != nil)
        // canonical 与 python json.dumps(sort_keys, separators=(',',':')) 的输出形态一致（无空白）
        let text = String(data: canonical!, encoding: .utf8)!
        #expect(!text.contains(" ") || text.contains(": \""))   // 字符串值里的空格允许
        #expect(text.hasPrefix("{\"files\":{"))

        // 2) 篡改 config → 目录级 verify 应 invalid（用真实发布公钥之外的目录：空目录）
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("wxkeep-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        #expect(Manifest.verify(directory: empty) == .legacy)

        // 3) 有 manifest 无 sig → invalid（缺一半）
        try #"{"files":{}}"#.write(to: empty.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        if case .invalid = Manifest.verify(directory: empty) { #expect(Bool(true)) }
        else { Issue.record("manifest without sig must be invalid") }
    }

    /// 5) verifyCollecting（141 轮 P1-2 免竞窗变体）：verified 携带的字节
    ///    必须与校验时刻盘上内容恒等（哈希与消费同一份——TOCTOU 门的本体
    ///    语义）；篡改签名/换钥 → invalid 且不带字节。M14 变异的现行杀点
    ///    （消费路径已改道 verifyCollecting——verify() 仅剩 manifest 命令）。
    @Test func verifyCollectingBytesAndTamper() throws {
        let (dir, pubB64, sigB64, cleanup) = try makeSignedDir()
        defer { cleanup() }
        // 对签 → verified + 字节恒等（config/signatures/manifest 双件全回收）
        let collected = Manifest.verifyCollecting(directory: dir, publicKeyB64: pubB64)
        let diskConfig = try Data(contentsOf: dir.appendingPathComponent("config.json"))
        let diskSigs = try Data(contentsOf: dir.appendingPathComponent("signatures.json"))
        if case .verified(let files) = collected {
            #expect(files["config.json"] == diskConfig)
            #expect(files["signatures.json"] == diskSigs)
            #expect(files["manifest.json"] != nil && files["manifest.sig"] != nil)
        } else {
            Issue.record("正确签名必须 verified（collecting）")
        }
        // 篡改签名字节 → invalid（供应链硬门在免竞窗路径同样在役）
        var tampered = Array(sigB64.utf8)
        tampered[10] = tampered[10] == UInt8(ascii: "A") ? UInt8(ascii: "B") : UInt8(ascii: "A")
        try String(bytes: tampered, encoding: .utf8)!
            .write(to: dir.appendingPathComponent("manifest.sig"), atomically: true, encoding: .utf8)
        if case .invalid = Manifest.verifyCollecting(directory: dir, publicKeyB64: pubB64) {}
        else { Issue.record("篡改签名必须 invalid（collecting）") }
        // 换钥 → invalid
        let other = Curve25519.Signing.PrivateKey()
        let loaded = try JSONDecoder().decode(Manifest.LoadedManifest.self,
                                              from: Data(contentsOf: dir.appendingPathComponent("manifest.json")))
        let otherSig = try other.signature(for: Manifest.canonicalData(loaded)!)
        try otherSig.base64EncodedString()
            .write(to: dir.appendingPathComponent("manifest.sig"), atomically: true, encoding: .utf8)
        if case .invalid = Manifest.verifyCollecting(directory: dir, publicKeyB64: pubB64) {}
        else { Issue.record("异钥签名必须 invalid（collecting）") }
    }

    /// 4) 签名语义的完整三向（72·L4 变异测试揭出的缺口：isValidSignature
    ///    行此前零覆盖——「禁用签名校验」变异曾存活）。对签 → verified；
    ///    同一清单换一把钥匙签 / 篡改签名字节 → invalid（供应链硬门）。
    @Test func signatureVerificationVerdicts() throws {
        let (dir, pubB64, sigB64, cleanup) = try makeSignedDir()
        defer { cleanup() }
        // 对签 → verified
        if case .verified = Manifest.verify(directory: dir, publicKeyB64: pubB64) {}
        else { Issue.record("正确签名必须 verified") }
        // 篡改签名字节（保 base64 合法）→ invalid
        var tampered = Array(sigB64.utf8)
        tampered[10] = tampered[10] == UInt8(ascii: "A") ? UInt8(ascii: "B") : UInt8(ascii: "A")
        try String(bytes: tampered, encoding: .utf8)!
            .write(to: dir.appendingPathComponent("manifest.sig"), atomically: true, encoding: .utf8)
        if case .invalid = Manifest.verify(directory: dir, publicKeyB64: pubB64) {}
        else { Issue.record("篡改签名必须 invalid") }
        // 换一把钥匙签（内容未动）→ invalid
        let other = Curve25519.Signing.PrivateKey()
        let loaded = try JSONDecoder().decode(Manifest.LoadedManifest.self,
                                              from: Data(contentsOf: dir.appendingPathComponent("manifest.json")))
        let otherSig = try other.signature(for: Manifest.canonicalData(loaded)!)
        try otherSig.base64EncodedString()
            .write(to: dir.appendingPathComponent("manifest.sig"), atomically: true, encoding: .utf8)
        if case .invalid = Manifest.verify(directory: dir, publicKeyB64: pubB64) {}
        else { Issue.record("异钥签名必须 invalid") }
    }

    @Test func canonicalDataIsStableAndCompact() throws {
        let m = Manifest.LoadedManifest(schema: 1, generatedAt: "T",
                                        files: ["b": "2", "a": "1"])
        let c = Manifest.canonicalData(m)!
        let s = String(data: c, encoding: .utf8)!
        #expect(s == #"{"files":{"a":"1","b":"2"},"generated_at":"T","schema":1}"#)
    }

    /// 146 安装面：min_cli 入规范串（与 tools/sign_manifest.py canonical
    /// 三方对齐——键缺席双侧同缺，在场时按 sortedKeys 位置插入）。
    @Test func canonicalDataCarriesMinCli() throws {
        let m = Manifest.LoadedManifest(schema: 1, generatedAt: "T",
                                        files: ["b": "2", "a": "1"], minCli: "0.2.20")
        let s = String(data: Manifest.canonicalData(m)!, encoding: .utf8)!
        #expect(s == #"{"files":{"a":"1","b":"2"},"generated_at":"T","min_cli":"0.2.20","schema":1}"#)
    }

    /// 149 轮（lane2 P1 回归锁）：带斜杠清单键的 canonical 与 Python
    /// json.dumps 逐字节对齐——148 D-6 首版把 `\/` 归一写成 `continue`，
    /// 斜杠字节被整个吞掉（{"a":"x/y"} → {"a":"xy"}），带斜杠键恒 invalid
    /// 且 "x/y"/"xy" canonical 碰撞。修后语义 = 只剥反斜杠、保留斜杠。
    @Test func canonicalDataKeepsSlashBytes() throws {
        let m = Manifest.LoadedManifest(schema: 1, generatedAt: "T",
                                        files: ["dir/data.json": "abc"])
        let s = String(data: Manifest.canonicalData(m)!, encoding: .utf8)!
        // Python 侧（sign_manifest.py 同款）：
        //   json.dumps({"schema":1,"generated_at":"T",
        //               "files":{"dir/data.json":"abc"}}, sort_keys, compact)
        #expect(s == #"{"files":{"dir/data.json":"abc"},"generated_at":"T","schema":1}"#)
        // 碰撞面：不同字符串不得归一到同一 canonical 投影
        let m2 = Manifest.LoadedManifest(schema: 1, generatedAt: "T",
                                         files: ["dirdata.json": "abc"])
        #expect(String(data: Manifest.canonicalData(m2)!, encoding: .utf8)! != s)
    }

    /// 149 轮（lane2 P2 回归锁）：两级签名复核——签名只盖 **base 投影**
    ///（0.2.19 CLI 的 canonical 形态）而清单带可选键（min_cli）时，现役
    /// 投影验签失败回退 base 过 = verified（真实清单 + 本 CLI 未知的可选
    /// 键），不再报「被改动」。结构键（files 哈希）篡改在 base 签名下仍必
    /// invalid——base 复核不放松任何完整性约束。
    @Test func baseCanonicalFallbackForFutureOptionalKeys() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-manifest-base-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try #"[]"#.write(to: dir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        try "{}".write(to: dir.appendingPathComponent("signatures.json"), atomically: true, encoding: .utf8)
        let key = Curve25519.Signing.PrivateKey()
        let files = ["config.json": try Manifest.sha256(fileURL: dir.appendingPathComponent("config.json")),
                     "signatures.json": try Manifest.sha256(fileURL: dir.appendingPathComponent("signatures.json"))]
        let manifest = Manifest.LoadedManifest(schema: 1, generatedAt: "2026-12-07T00:00:00Z",
                                               files: files, minCli: "0.2.21")
        // 签名端只算 base 投影（模拟「CLI 早于可选键」的签名形态）
        let sig = try key.signature(for: Manifest.baseCanonicalData(manifest)!)
        let obj: [String: Any] = ["schema": 1, "generated_at": "2026-12-07T00:00:00Z",
                                  "files": files, "min_cli": "0.2.21"]
        let json = String(data: try JSONSerialization.data(withJSONObject: obj), encoding: .utf8)!
        try json.write(to: dir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try sig.base64EncodedString().write(to: dir.appendingPathComponent("manifest.sig"), atomically: true, encoding: .utf8)
        let pubB64 = key.publicKey.rawRepresentation.base64EncodedString()
        #expect(Manifest.verify(directory: dir, publicKeyB64: pubB64) == .verified)
        if case .verified(let collected) = Manifest.verifyCollecting(directory: dir, publicKeyB64: pubB64) {
            #expect(collected["config.json"] != nil)
        } else {
            Issue.record("base 签名 + 可选键清单应为 verified")
        }
        // 篡改受保护文件 → 哈希门照常 invalid
        try #"TAMPERED"#.write(to: dir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        if case .invalid = Manifest.verify(directory: dir, publicKeyB64: pubB64) { #expect(Bool(true)) }
        else { Issue.record("篡改文件在 base 签名下必须 invalid") }
    }

    /// 149 轮（lane2 P3）：内嵌公钥与仓库 keys/release.pub 一致性锁——
    /// 轮换（KEY-ROTATION.md）是两处手工改，只改一处时独立验签器（读文件）
    /// 与出厂 CLI（读内嵌常量）对同一清单给出相反判定（一个 ✓ 一个 ✗），
    /// 供应链排障方向被带偏。
    @Test func embeddedPublicKeyMatchesRepoFile() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // Tests/wxkeepTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
        let repoPub = try String(contentsOf: repoRoot.appendingPathComponent("keys/release.pub"),
                                 encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(repoPub == Manifest.releasePublicKeyB64,
                "keys/release.pub 与内嵌 releasePublicKeyB64 漂移——轮换须两处同改（KEY-ROTATION.md）")
    }

    /// 146 安装面：min_cli 落后提示（versionLess 点分数字比较 + notice 文案）。
    @Test func minCliNoticeAndVersionLess() throws {
        #expect(!Manifest.versionLess("0.2.20", "0.2.20"))
        #expect(!Manifest.versionLess("0.2.21", "0.2.20"))
        #expect(!Manifest.versionLess("0.3", "0.2.20"))      // 缺段=0：0.3.0 > 0.2.20
        #expect(Manifest.versionLess("0.2.19", "0.2.20"))
        #expect(Manifest.versionLess("0.2", "0.2.1"))        // 0.2.0 < 0.2.1
        let manifestJSON = #"{"schema":1,"files":{},"min_cli":"0.2.20"}"#
        let notice = Manifest.minCliNotice(collectedManifest: Data(manifestJSON.utf8),
                                           current: "0.2.19")
        #expect(notice?.contains("brew upgrade wxkeep") == true, "落后必提示升级：\(notice ?? "nil")")
        #expect(Manifest.minCliNotice(collectedManifest: Data(manifestJSON.utf8),
                                      current: "0.2.20") == nil, "满足版本无提示")
        #expect(Manifest.minCliNotice(collectedManifest: Data(#"{"schema":1,"files":{}}"#.utf8),
                                      current: "0.1") == nil, "无 min_cli 键不提示")
        #expect(Manifest.minCliNotice(collectedManifest: nil, current: "0.1") == nil,
               "清单字节缺席不提示（best-effort 不拆主流程）")
    }

    // MARK: 152 轮 lane3 P3-1/P3-5：结构性键门（schema==1 + generated_at 在场）

    /// 结构键缺失 = invalid（即使签名本身可验）——schema 是此前的死字段、
    /// generated_at 缺失会造成 Python(null)/Swift(省键) canonical 第三态分叉，
    /// 独立验签器与 CLI 结论相反。fail-closed 与 tools/verify_manifest_openssl.sh
    /// 同轮收口（151 教训：改 canonical 域必须 grep 全部实现）。
    @Test func structuralKeysRequiredEvenWithValidSignature() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-manifest-struct-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try #"[]"#.write(to: dir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        try "{}".write(to: dir.appendingPathComponent("signatures.json"), atomically: true, encoding: .utf8)
        let key = Curve25519.Signing.PrivateKey()
        let pubB64 = key.publicKey.rawRepresentation.base64EncodedString()

        func writeManifest(_ json: String) throws {
            let obj = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
            let m = Manifest.LoadedManifest(
                schema: obj["schema"] as? Int ?? 0,
                generatedAt: obj["generated_at"] as? String,
                files: obj["files"] as? [String: String] ?? [:],
                minCli: obj["min_cli"] as? String)
            let sig = try key.signature(for: Manifest.baseCanonicalData(m)!)
            try json.write(to: dir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
            try sig.base64EncodedString().write(to: dir.appendingPathComponent("manifest.sig"), atomically: true, encoding: .utf8)
        }

        // schema 漂移（2）——即便对本侧 canonical 签名可验，也拒载
        try writeManifest(#"{"schema":2,"generated_at":"T","files":{}}"#)
        if case .invalid(let why) = Manifest.verify(directory: dir, publicKeyB64: pubB64) {
            #expect(why.contains("schema"))
        } else { Issue.record("schema≠1 必须 invalid") }

        // generated_at 缺失——签名域第三态分叉的根源，拒载
        try writeManifest(#"{"schema":1,"files":{}}"#)
        if case .invalid(let why) = Manifest.verify(directory: dir, publicKeyB64: pubB64) {
            #expect(why.contains("generated_at"))
        } else { Issue.record("generated_at 缺失必须 invalid") }
        if case .invalid = Manifest.verifyCollecting(directory: dir, publicKeyB64: pubB64) {
            #expect(Bool(true))
        } else { Issue.record("verifyCollecting 同门") }
    }

    /// 152 轮 lane3 P3-4：GUI expectedCLIVersion 是版本 SSOT 家族第四份
    /// 常量（CLI↔dylib↔Formula 三面锁之外）——分叉方向：GUI 先升 → 对旧
    /// CLI 误报「版本不匹配」。#filePath 上溯读 GUI 源码做同值锁。
    @Test func guiExpectedCLIVersionMatchesCLI() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // Tests/wxkeepTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
        let gui = try String(contentsOf: repoRoot.appendingPathComponent(
            "tools/GUI/Sources/WeChatKeepGUI/main.swift"), encoding: .utf8)
        let ns = gui as NSString
        let m = try NSRegularExpression(pattern: #"let expectedCLIVersion = "([0-9.]+)""#)
            .firstMatch(in: gui, range: NSRange(location: 0, length: ns.length))
        #expect(m != nil, "GUI main.swift 找不到 expectedCLIVersion 常量")
        if let m {
            let v = ns.substring(with: m.range(at: 1))
            #expect(v == WxkeepVersion.current,
                    "GUI expectedCLIVersion(\(v)) 与 CLI WxkeepVersion.current(\(WxkeepVersion.current)) 漂移——bump 版本须同轮改两处")
        }
    }
}
