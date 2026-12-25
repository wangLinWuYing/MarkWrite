import Foundation

// MARK: - 文本文件编码（读进来什么样，存回去还什么样）
//
// Foundation 的 `String.Encoding` 表达不了「UTF-8 带 BOM」——`.utf8` 写出去不含 BOM，
// 而 Windows 记事本存出来的 UTF-8 往往带 BOM；`.utf16LittleEndian` / `.utf16BigEndian`
// 写出去也都不带 BOM。用一个值类型把「编码 + 要补哪几个 BOM 字节」一起带着，
// 保存时按原样写回，别的工具（尤其是 Windows 上的）就不会认错。

struct FileEncoding: Equatable {
    let encoding: String.Encoding
    /// 写盘时补在最前面的字节（UTF-8 是 EF BB BF，UTF-16LE 是 FF FE…）；空表示不带 BOM
    let bom: [UInt8]

    init(_ encoding: String.Encoding, bom: [UInt8] = []) {
        self.encoding = encoding
        self.bom = bom
    }

    /// 新建文件 / 另存为到别的路径时的默认值
    static let utf8 = FileEncoding(.utf8)

    /// UTF-8 BOM 的三个字节
    static let utf8BOM: [UInt8] = [0xEF, 0xBB, 0xBF]

    /// 按原编码把文本变成落盘字节。
    /// 编码表达不了某些字符时（GB18030 编不了 emoji、Latin-1 编不了中文）退回 UTF-8：
    /// 宁可换编码，也不能让一次保存把正文里的字吞成问号。
    func data(for text: String) -> Data {
        guard let body = text.data(using: encoding) else { return Data(text.utf8) }
        guard !bom.isEmpty else { return body }
        var out = Data(bom)
        out.append(body)
        return out
    }

    /// 能否无损地表示这段文本（决定「按原编码写回」会不会吞字）
    func canRepresent(_ text: String) -> Bool {
        text.data(using: encoding) != nil
    }
}
