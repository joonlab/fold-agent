import SwiftUI

/// 가벼운 마크다운 — 결과 카드용(안드로이드 ui/Md.kt 와 같은 범위).
/// 제목(#)·목록(- * 1.)·인용(>)·구분선·굵게(**)·`코드`·코드 블록(```)·링크([글](주소)·맨 주소). 표·이미지·기울임은 다루지 않는다.
enum Md {
    enum Block: Hashable { case para(AttributedString), code(String) }

    private static let heading = try! NSRegularExpression(pattern: #"^\s{0,3}#{1,6}\s+(.*)$"#)
    private static let bullet = try! NSRegularExpression(pattern: #"^(\s*)[-*+]\s+(.*)$"#)
    private static let ordered = try! NSRegularExpression(pattern: #"^(\s*)(\d{1,3})[.)]\s+(.*)$"#)
    private static let quote = try! NSRegularExpression(pattern: #"^\s{0,3}>\s?(.*)$"#)
    private static let rule = try! NSRegularExpression(pattern: #"^\s{0,3}([-*_])(\s*\1){2,}\s*$"#)
    private static let inline = try! NSRegularExpression(pattern:
        #"\*\*(.+?)\*\*|`([^`\n]+)`|\[([^\]\n]+)]\((https?://[^\s)]+)\)|(https?://[^\s<>()\[\]「」]*[^\s<>()\[\]「」.,;:!?'"])"#)

    private static func groups(_ re: NSRegularExpression, _ s: String) -> [String]? {
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)), m.range.length == ns.length else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
    }

    static func blocks(_ src: String, link: Color, dim: Color, codeBg: Color) -> [Block] {
        var out: [Block] = []; var para: [String] = []; var code: [String]? = nil
        func flush() {
            while let f = para.first, f.trimmingCharacters(in: .whitespaces).isEmpty { para.removeFirst() }
            while let l = para.last, l.trimmingCharacters(in: .whitespaces).isEmpty { para.removeLast() }
            if !para.isEmpty { out.append(.para(paragraph(para, link: link, dim: dim, codeBg: codeBg))) }
            para = []
        }
        for line in src.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if code == nil { flush(); code = [] } else { out.append(.code(code!.joined(separator: "\n"))); code = nil }
                continue
            }
            if code != nil { code!.append(line) } else { para.append(line) }
        }
        if let c = code { out.append(.code(c.joined(separator: "\n"))) }   // 닫히지 않은 코드 블록도 코드로
        flush()
        return out
    }

    private static func paragraph(_ lines: [String], link: Color, dim: Color, codeBg: Color) -> AttributedString {
        var a = AttributedString(); var prevBlank = false
        for raw in lines {
            if raw.trimmingCharacters(in: .whitespaces).isEmpty { if !prevBlank && !a.characters.isEmpty { a += "\n" }; prevBlank = true; continue }
            if !a.characters.isEmpty { a += "\n" }
            prevBlank = false
            if let g = groups(heading, raw) { var h = inlineOf(g[1], link: link, codeBg: codeBg); h.font = .fa(15, true); a += h; continue }
            if groups(rule, raw) != nil { var r = AttributedString("────────"); r.foregroundColor = dim; a += r; continue }
            if let g = groups(bullet, raw) { a += AttributedString(String(repeating: "  ", count: min(4, g[1].count / 2)) + "•  "); a += inlineOf(g[2], link: link, codeBg: codeBg); continue }
            if let g = groups(ordered, raw) { a += AttributedString(String(repeating: "  ", count: min(4, g[1].count / 2)) + "\(g[2]). "); a += inlineOf(g[3], link: link, codeBg: codeBg); continue }
            if let g = groups(quote, raw) { var q = AttributedString("▏ "); q += inlineOf(g[1], link: link, codeBg: codeBg); q.foregroundColor = dim; a += q; continue }
            a += inlineOf(raw, link: link, codeBg: codeBg)
        }
        return a
    }

    private static func inlineOf(_ s: String, link: Color, codeBg: Color) -> AttributedString {
        let ns = s as NSString
        var a = AttributedString(); var at = 0
        for m in inline.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > at { a += AttributedString(ns.substring(with: NSRange(location: at, length: m.range.location - at))) }
            func g(_ i: Int) -> String { m.range(at: i).location == NSNotFound ? "" : ns.substring(with: m.range(at: i)) }
            if !g(1).isEmpty { var b = inlineOf(g(1), link: link, codeBg: codeBg); b.font = .fa(15, true); a += b }
            else if !g(2).isEmpty { var c = AttributedString(g(2)); c.font = .system(size: 14, design: .monospaced); c.backgroundColor = codeBg; a += c }
            else if !g(3).isEmpty { a += linkOf(g(4), g(3), link) }
            else if !g(5).isEmpty { a += linkOf(g(5), g(5), link) }
            at = m.range.location + m.range.length
        }
        if at < ns.length { a += AttributedString(ns.substring(from: at)) }
        return a
    }

    private static func linkOf(_ url: String, _ text: String, _ color: Color) -> AttributedString {
        var l = AttributedString(text); l.link = URL(string: url); l.foregroundColor = color; l.underlineStyle = .single; return l
    }
}

/// 마크다운 글 — 문단은 Text, 코드 블록은 가로 스크롤 고정폭 상자. 글은 고를 수 있다(복사)
struct MdText: View {
    let text: String
    var size: CGFloat = 15
    @Environment(\.fa) private var C
    var body: some View {
        let blocks = Md.blocks(text, link: C.accentText, dim: C.dim, codeBg: C.panel2)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
                switch b {
                case .para(let a):
                    Text(a).font(.fa(size)).foregroundStyle(C.text).lineSpacing(5).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                case .code(let c):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(c).font(.system(size: max(11, size - 2), design: .monospaced)).foregroundStyle(C.text).textSelection(.enabled)
                            .padding(.horizontal, 10).padding(.vertical, 8)
                    }.frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 8).fill(C.panel2))
                }
            }
        }
    }
}
