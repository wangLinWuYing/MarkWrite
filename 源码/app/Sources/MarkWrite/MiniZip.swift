import Foundation

// MARK: - MiniZip（v4.0 整书导出的零依赖 ZIP 写读器）
// 写入：全部条目 STORE（method 0）——合法 ZIP，同时满足 EPUB「mimetype 必须首位且未压缩」
// 读取：解析中央目录（自检 / apptest 回读验证用）

enum MiniZip {

    // MARK: CRC32（IEEE 802.3 · Slice-by-8 查表加速）

    private static let crcTables: [UInt32] = {
        var t = [UInt32](repeating: 0, count: 8 * 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) == 1 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            t[i] = c
        }
        for s in 1..<8 {
            let prevBase = (s - 1) * 256
            let curBase = s * 256
            for i in 0..<256 {
                let c = t[prevBase + i]
                t[curBase + i] = (c >> 8) ^ t[Int(c & 0xFF)]
            }
        }
        return t
    }()

    static func crc32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { raw in
            guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            let count = raw.count
            return crcTables.withUnsafeBufferPointer { tbl in
                guard let t = tbl.baseAddress else { return 0 }
                var crc: UInt32 = 0xFFFFFFFF
                var i = 0
                let limit8 = count & ~7
                while i < limit8 {
                    let lo = UInt32(ptr[i])
                        | (UInt32(ptr[i + 1]) << 8)
                        | (UInt32(ptr[i + 2]) << 16)
                        | (UInt32(ptr[i + 3]) << 24)
                    let hi = UInt32(ptr[i + 4])
                        | (UInt32(ptr[i + 5]) << 8)
                        | (UInt32(ptr[i + 6]) << 16)
                        | (UInt32(ptr[i + 7]) << 24)
                    let one = crc ^ lo
                    crc = t[7 * 256 + Int(one & 0xFF)]
                        ^ t[6 * 256 + Int((one >> 8) & 0xFF)]
                        ^ t[5 * 256 + Int((one >> 16) & 0xFF)]
                        ^ t[4 * 256 + Int(one >> 24)]
                        ^ t[3 * 256 + Int(hi & 0xFF)]
                        ^ t[2 * 256 + Int((hi >> 8) & 0xFF)]
                        ^ t[1 * 256 + Int((hi >> 16) & 0xFF)]
                        ^ t[Int(hi >> 24)]
                    i += 8
                }
                while i < count {
                    crc = t[Int((crc ^ UInt32(ptr[i])) & 0xFF)] ^ (crc >> 8)
                    i += 1
                }
                return crc ^ 0xFFFFFFFF
            }
        }
    }

    // MARK: 条目

    struct Entry {
        let name: String
        let data: Data
        init(name: String, data: Data) {
            self.name = name
            self.data = data
        }
    }

    // MARK: 写入

    static func archive(_ entries: [Entry]) -> Data {
        guard entries.count <= 0xFFFE else { return Data() }
        let estimatedLocal = entries.reduce(0) { $0 + 30 + $1.name.utf8.count + $1.data.count }
        let estimatedCentral = entries.reduce(0) { $0 + 46 + $1.name.utf8.count }
        var out = Data()
        out.reserveCapacity(min(estimatedLocal + estimatedCentral + 22, 64 * 1024 * 1024))
        var central = Data()
        central.reserveCapacity(min(estimatedCentral, 8 * 1024 * 1024))
        var count: UInt16 = 0

        // DOS 时间（EPUB 不校验具体值，仅记录）
        let now = Date()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .current
        let comp = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)
        let year = max(1980, comp.year ?? 2026)
        let dosDate = UInt16(((year - 1980) << 9) | ((comp.month ?? 1) << 5) | (comp.day ?? 1))
        let dosTime = UInt16(((comp.hour ?? 0) << 11) | ((comp.minute ?? 0) << 5) | ((comp.second ?? 0) / 2))

        for entry in entries {
            let nameBytes = Data(entry.name.utf8)
            // ZIP 字段宽度是 UInt16/UInt32：超了会悄悄截断，写出来的包连自己都读不回来。
            // 必须按「追加之后」的总量判断：以前只查追加前的 out.count，两个超大条目
            // 先后塞进去就会超过 4 GiB，下面 UInt32(out.count) 直接 trap，导出的进程崩掉。
            let entryTotal = 30 + nameBytes.count + entry.data.count
            guard nameBytes.count <= 0xFFFF,
                  entryTotal <= Int(UInt32.max) - 4096,
                  out.count + entryTotal <= Int(UInt32.max) - 4096,
                  out.count + entryTotal + central.count + 46 + nameBytes.count + 22 < Int(UInt32.max) else { return Data() }
            let crc = crc32(entry.data)
            let size = UInt32(entry.data.count)
            let offset = UInt32(out.count)

            // Local file header（STORE：压缩后尺寸 = 原尺寸，method 0）
            out.appendUInt32(0x04034B50)
            out.appendUInt16(20)            // version needed
            out.appendUInt16(0x0800)        // UTF-8 文件名
            out.appendUInt16(0)             // method = STORE
            out.appendUInt16(dosTime)
            out.appendUInt16(dosDate)
            out.appendUInt32(crc)
            out.appendUInt32(size)
            out.appendUInt32(size)
            out.appendUInt16(UInt16(nameBytes.count))
            out.appendUInt16(0)             // extra len
            out.append(nameBytes)
            out.append(entry.data)

            // Central directory record
            central.appendUInt32(0x02014B50)
            central.appendUInt16(20)        // version made by
            central.appendUInt16(20)        // version needed
            central.appendUInt16(0x0800)
            central.appendUInt16(0)         // method
            central.appendUInt16(dosTime)
            central.appendUInt16(dosDate)
            central.appendUInt32(crc)
            central.appendUInt32(size)
            central.appendUInt32(size)
            central.appendUInt16(UInt16(nameBytes.count))
            central.appendUInt16(0)         // extra
            central.appendUInt16(0)         // comment
            central.appendUInt16(0)         // disk start
            central.appendUInt16(0)         // internal attrs
            central.appendUInt32(0)         // external attrs
            central.appendUInt32(offset)
            central.append(nameBytes)
            count += 1
        }

        // 用 UInt32(exactly:) 而不是 UInt32(...)：真到 4 GiB 边界时宁可返回空包
        // （调用方会报「导出失败」），也不能整数转换 trap 把整个 App 带走。
        guard let centralOffset = UInt32(exactly: out.count),
              let centralSize = UInt32(exactly: central.count) else { return Data() }
        out.append(central)

        // End of central directory
        out.appendUInt32(0x06054B50)
        out.appendUInt16(0)
        out.appendUInt16(0)
        out.appendUInt16(count)
        out.appendUInt16(count)
        out.appendUInt32(centralSize)
        out.appendUInt32(centralOffset)
        out.appendUInt16(0)             // comment len
        return out
    }

    // MARK: 读取（中央目录解析；STORE 专用）

    struct ReadEntry {
        let name: String
        let data: Data
    }

    static func read(_ archive: Data) -> [ReadEntry]? {
        archive.withUnsafeBytes { raw in
            let buf = raw.bindMemory(to: UInt8.self)
            let total = buf.count
            // EOCD 本身就是 22 字节：以前的 `> 22` 把「合法但没有任何条目」的包判成了坏包
            guard total >= 22, let base = buf.baseAddress else { return nil }
            var eocd = total - 22
            while eocd >= 0 {
                if base[eocd] == 0x50, base[eocd + 1] == 0x4B, base[eocd + 2] == 0x05, base[eocd + 3] == 0x06 {
                    let cLen = Int(UInt16(base[eocd + 20]) | (UInt16(base[eocd + 21]) << 8))
                    if eocd + 22 + cLen == total { break }
                }
                eocd -= 1
            }
            guard eocd >= 0 else { return nil }

            func inBounds(_ off: Int, _ len: Int) -> Bool { off >= 0 && len >= 0 && off <= total - len }
            func u16(_ off: Int) -> UInt16? {
                guard inBounds(off, 2) else { return nil }
                return UInt16(base[off]) | (UInt16(base[off + 1]) << 8)
            }
            func u32(_ off: Int) -> UInt32? {
                guard let lo = u16(off), let hi = u16(off + 2) else { return nil }
                return UInt32(lo) | (UInt32(hi) << 16)
            }

            guard let count16 = u16(eocd + 10), let cdOffset32 = u32(eocd + 16) else { return nil }
            let count = Int(count16)
            var ptr = Int(cdOffset32)
            guard ptr <= total else { return nil }
            var out: [ReadEntry] = []
            out.reserveCapacity(count)
            for _ in 0..<count {
                guard inBounds(ptr, 46), u32(ptr) == 0x02014B50 else { return nil }
                guard let method = u16(ptr + 10),
                      let crc = u32(ptr + 16),
                      let compSize32 = u32(ptr + 20),
                      let size32 = u32(ptr + 24),
                      let nameLen16 = u16(ptr + 28),
                      let extraLen16 = u16(ptr + 30),
                      let commentLen16 = u16(ptr + 32),
                      let localOffset32 = u32(ptr + 42) else { return nil }
                guard method == 0, compSize32 == size32 else { return nil }
                let size = Int(size32)
                let nameLen = Int(nameLen16)
                let extraLen = Int(extraLen16)
                let commentLen = Int(commentLen16)
                let localOffset = Int(localOffset32)
                guard inBounds(ptr + 46, nameLen) else { return nil }
                let nameBuf = UnsafeBufferPointer(start: base + ptr + 46, count: nameLen)
                let name = String(bytes: nameBuf, encoding: .utf8) ?? ""
                guard inBounds(localOffset, 30),
                      u32(localOffset) == 0x04034B50,
                      let localNameLen = u16(localOffset + 26),
                      let localExtra = u16(localOffset + 28) else { return nil }
                let dataStart = localOffset + 30 + Int(localNameLen) + Int(localExtra)
                guard inBounds(dataStart, size) else { return nil }
                let data = Data(bytes: base + dataStart, count: size)
                guard crc32(data) == crc else { return nil }
                out.append(ReadEntry(name: name, data: data))
                ptr += 46 + nameLen + extraLen + commentLen
            }
            return out
        }
    }
}

private extension Data {
    mutating func appendUInt16(_ v: UInt16) {
        append(UInt8(v & 0xFF)); append(UInt8(v >> 8))
    }
    mutating func appendUInt32(_ v: UInt32) {
        append(UInt8(v & 0xFF)); append(UInt8((v >> 8) & 0xFF)); append(UInt8((v >> 16) & 0xFF)); append(UInt8(v >> 24))
    }
}
