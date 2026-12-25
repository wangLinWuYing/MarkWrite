import Foundation

// MARK: - 正则捕获组的安全取值
//
// `NSTextCheckingResult.range(at:)` 有两个坑，两个都会把整个 App 带崩：
//   1. 某个组「没参与匹配」（例如 `(#[^"]*)?` 没写锚点时就返回）→ 返回 NSNotFound；
//   2. 组号超过正则里实际的分组数 → 越界。
// 这两种 range 拿去 `NSString.substring(with:)` 会抛 NSInvalidArgumentException，
// 而 AppKit 不会替我们兜 —— 一张不带 title 的图片、一行写歪的标题就够了，
// 直接 abort，用户的稿子连打开的机会都没有。
//
// 渲染 / 导出 / 高亮这些地方全是「少一个属性无所谓，不能崩」的语义，
// 所以统一从这里取：越界或没参与匹配就返回空串 / nil。

extension NSTextCheckingResult {

    /// 第 i 个捕获组的范围；越界或该组未参与匹配时返回 nil。
    func groupRange(_ i: Int) -> NSRange? {
        guard i >= 0, i < numberOfRanges else { return nil }
        let r = range(at: i)
        guard r.location != NSNotFound, r.length >= 0 else { return nil }
        return r
    }

    /// 第 i 个捕获组的文本（越界 / 未参与 / 超出字符串长度都返回空串）
    func group(_ i: Int, in ns: NSString) -> String {
        guard let r = groupRange(i), r.location + r.length <= ns.length else { return "" }
        return ns.substring(with: r)
    }

    /// 第 i 个捕获组的起始位置，未参与匹配时为 nil
    func groupLocation(_ i: Int, in ns: NSString) -> Int? {
        guard let r = groupRange(i), r.location + r.length <= ns.length else { return nil }
        return r.location
    }
}
