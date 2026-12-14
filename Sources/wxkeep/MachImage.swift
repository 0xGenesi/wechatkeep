import Foundation

/// Read-only Mach-O image access for locator recipes: slice extraction,
/// section lookup, byte search. VA == slice-relative file offset is NOT
/// assumed here; all VA↔offset math goes through segments.
struct MachImage {
    struct Section {
        let name: String
        let segment: String
        let addr: UInt64
        let size: UInt64
        let offset: Int
    }

    enum ImageError: Error, CustomStringConvertible {
        case notMachO
        case fat64Unsupported
        case noSlice(arch: String)
        case noSection(String)

        var description: String {
            switch self {
            case .notMachO: return "not a 64-bit Mach-O"
            case .fat64Unsupported: return "FAT_MAGIC_64 fat header is not supported"
            case .noSlice(let arch): return "no \(arch) slice in this fat file"
            case .noSection(let name): return "section __TEXT,\(name) not found"
            }
        }
    }

    let data: Data
    let sliceOffset: Int
    let cputype: Int32
    let segments: [(vmaddr: UInt64, vmsize: UInt64, fileoff: UInt64)]
    let sections: [Section]

    /// Extracts the slice for `arch` from a fat file (or uses the whole thin file).
    init(file url: URL, arch: Config.Arch) throws {
        let raw = try Data(contentsOf: url)
        guard raw.count >= 8 else { throw ImageError.notMachO }
        let magicBE = raw.prefix(4).reduce(0) { ($0 << 8) | UInt32($1) }
        if magicBE == 0xCAFEBABF {
            throw ImageError.fat64Unsupported
        }
        if magicBE == 0xCAFEBABE {
            let nfat = raw.subdata(in: 4..<8).reduce(0) { ($0 << 8) | UInt32($1) }
            var chosen: (offset: Int, size: Int, cputype: Int32)?
            var cursor = 8
            for _ in 0..<nfat {
                guard cursor + 20 <= raw.count else { throw ImageError.notMachO }
                let archBytes = raw.subdata(in: cursor..<cursor + 20)
                let cputype = Int32(bitPattern:
                    (0..<4).reduce(UInt32(0)) { ($0 << 8) | UInt32(archBytes[$1]) })
                // fat_arch: cputype@0 cpusubtype@4 offset@8 size@12 align@16
                let sliceOff = (8..<12).reduce(UInt32(0)) { ($0 << 8) | UInt32(archBytes[$1]) }
                let sliceSize = (12..<16).reduce(UInt32(0)) { ($0 << 8) | UInt32(archBytes[$1]) }
                if cputype == arch.cpuType {
                    chosen = (Int(sliceOff), Int(sliceSize), cputype)
                    break
                }
                cursor += 20
            }
            guard let pick = chosen else { throw ImageError.noSlice(arch: arch.rawValue) }
            // 切片按 fat_arch.size 截取——不截会把后续架构的字节/填充算进
            // data，越界搜索与 size 判断都被污染。声明越界的坏 fat 按文件尾
            // 收敛（容忍工具产出的轻微越界声明）。
            let start = min(pick.offset, raw.count)
            let end = min(start + max(pick.size, 0), raw.count)
            guard start < end else { throw ImageError.notMachO }
            self.init(slice: raw.subdata(in: start..<end), sliceOffset: start,
                      cputype: pick.cputype)
        } else {
            guard raw.withUnsafeBytes({ $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) }) == 0xFEEDFACF
            else { throw ImageError.notMachO }
            let cputype = raw.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int32.self) }
            // thin 分支与 fat 分支同门：请求架构与实际切片不符 = 干净拒绝
            // （否则拿错架构的段表解码，报 noHit/noSection 把排障引向歧途；
            // 下游 expected 门虽兜底，错误信息应指向真因）。
            guard cputype == arch.cpuType else { throw ImageError.noSlice(arch: arch.rawValue) }
            self.init(slice: raw, sliceOffset: 0, cputype: cputype)
        }
    }

    private init(slice: Data, sliceOffset: Int, cputype: Int32) {
        self.data = slice
        self.sliceOffset = sliceOffset
        self.cputype = cputype
        var segs: [(UInt64, UInt64, UInt64)] = []
        var secs: [Section] = []
        // 头都读不完整（<32B）的切片按零命令镜像处理（L3⑤ 模糊测试实锤：
        // 无守卫的 ncmds load 对短切片越界 fatal；调用方得到 noSection/
        // 定位失败等干净错误而不是进程崩溃）。
        guard data.count >= 32 else {
            self.segments = segs
            self.sections = secs
            return
        }
        let ncmds = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt32.self) }
        var p = 32
        for _ in 0..<ncmds {
            guard p + 8 <= data.count else { break }
            let cmd = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: p, as: UInt32.self) }
            let cmdsize = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: p + 4, as: UInt32.self) })
            guard cmdsize > 0, p + cmdsize <= data.count else { break }
            if cmd == 0x19 {
                guard p + 72 <= data.count else { break }
                let segname = String(bytes: data.subdata(in: (p+8)..<(p+24)).prefix(while: { $0 != 0 }), encoding: .ascii) ?? ""
                let vmaddr = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: p + 24, as: UInt64.self) }
                let vmsize = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: p + 32, as: UInt64.self) }
                let fileoff = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: p + 40, as: UInt64.self) }
                segs.append((vmaddr, vmsize, fileoff))
                let nsects = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: p + 64, as: UInt32.self) })
                var sp = p + 72
                for _ in 0..<nsects {
                    guard sp + 80 <= data.count else { break }
                    let sname = String(bytes: data.subdata(in: sp..<(sp+16)).prefix(while: { $0 != 0 }), encoding: .ascii) ?? ""
                    let saddr = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: sp + 32, as: UInt64.self) }
                    let ssize = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: sp + 40, as: UInt64.self) }
                    let soff = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: sp + 48, as: UInt32.self) })
                    secs.append(Section(name: sname, segment: segname, addr: saddr, size: ssize, offset: soff))
                    sp += 80
                }
            }
            p += cmdsize
        }
        self.segments = segs
        self.sections = secs
    }

    func section(_ name: String) throws -> Section {
        guard let s = sections.first(where: { $0.name == name && $0.segment == "__TEXT" })
            ?? sections.first(where: { $0.name == name }) else {
            throw ImageError.noSection(name)
        }
        return s
    }

    /// VA → offset relative to the START of the slice (not the fat file)。
    /// 注意：__DATA 段间文件填充区（> filesize、< 下段 fileoff）也是合法
    /// 映射目标——EntrySlot 的 SLOT 选址就在那里，不能按 filesize 收紧；
    /// __bss 类零填充尾由 bytes() 的 data.count 界兜底。
    func sliceRelativeOffset(va: UInt64) -> Int? {
        // 111 轮修（L3⑤ 一致性）：加法式上界在病态段表（vmaddr+vmsize 溢出）下
        // trap——减法式（前半已保证 va ≥ vmaddr）等价且无溢出面。
        for seg in segments where va >= seg.vmaddr && va - seg.vmaddr < seg.vmsize {
            // 病态段表（fileoff/差值超 Int 表示域）按不可映射拒绝而非强转
            // trap（L3⑤ 家族：损坏输入必须干净拒绝）。
            let rel = va - seg.vmaddr
            guard rel <= UInt64(Int.max), seg.fileoff <= UInt64(Int.max),
                  UInt64(seg.fileoff) + rel <= UInt64(Int.max) else { return nil }
            return Int(seg.fileoff) + Int(rel)
        }
        return nil
    }

    func bytes(va: UInt64, count: Int) -> Data? {
        // 141 轮 P3：o+count 在 UInt64 域先做（Int 域 + 在 o 近 Int.max 时
        // 先 trap——坏 VA=干净 nil，不是进程崩溃）
        guard let o = sliceRelativeOffset(va: va),
              UInt64(o) + UInt64(count) <= UInt64(data.count) else { return nil }
        return data.subdata(in: o..<o + count)
    }

    /// VA 处 4 字节按小端组装（段表换算；越界返回 nil）。arm64 指令反解用。
    func word32(va: UInt64) -> UInt32? {
        guard let b = bytes(va: va, count: 4) else { return nil }
        var v: UInt32 = 0
        for (i, byte) in b.enumerated() { v |= UInt32(byte) << (8 * i) }
        return v
    }

    /// All offsets (slice-relative) where `pattern` occurs inside `section`.
    func offsets(of pattern: Data, in sectionName: String) throws -> [Int] {
        let s = try section(sectionName)
        let start = s.offset
        // 病态节头（size 超 Int 表示域）按文件尾收敛而非强转 trap；
        // 150 轮 P3（L3⑤ 家族扫尾）：start+size 的 Int 加法在 size 落于
        // (Int.max−offset, Int.max] 时 trap——改减法式（L3⑤ 同款）。
        let avail = data.count - start
        guard avail > 0 else { return [] }
        let size = s.size <= UInt64(avail) ? Int(s.size) : avail
        let end = start + size
        var out: [Int] = []
        var searchStart = start
        while searchStart + pattern.count <= end {
            guard let r = data.range(of: pattern, options: [], in: searchStart..<end) else { break }
            out.append(r.lowerBound)
            searchStart = r.lowerBound + 1
        }
        return out
    }
}

// 143 轮 D③：自定义 Error 补 LocalizedError——中途 catch 用
// `error.localizedDescription` 打印时 Foundation 对非 NSError/LocalizedError
// 返回泛化串（"The operation couldn't be completed."），noSlice/
// copyFailed/expectedMismatch 的全部线索被丢弃。顶层 ArgumentParser 出口
// 走 String(describing:) 本就不丢；本扩展把中途 catch 面拉平到同等质量。
extension MachImage.ImageError: LocalizedError {
    var errorDescription: String? { description }   // internal 类型成员不加 public（CI 旧工具链从严）
}
