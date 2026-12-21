import Foundation
import CoreGraphics

/// iosctl tree 의 요소 하나(서버 키: i,p,d,t,label,id,title,value,ph,f,off,sel,focus). frame 은 화면 좌표(창 위치 보정됨)
struct UINode {
    let raw: Int
    let parent: Int
    let depth: Int
    let type: String
    let label: String
    let id: String
    let title: String
    let value: String
    let ph: String
    let frame: CGRect
    let off: Bool
    let sel: Bool
    let focus: Bool
    var children: [Int] = []

    var isInput: Bool { ScreenReader.INPUT.contains(type) }
    var isScroll: Bool { ScreenReader.SCROLL.contains(type) }
    var zeroSize: Bool { frame.width <= 0 || frame.height <= 0 }
}

struct ScrollMore { let back: Bool; let forward: Bool }

/// 조작 서버 status 응답
struct ServerStatus {
    var front: String
    var active: [String]
    var orientation: String
    var screen: CGSize
    var window: CGRect
    var ok: Bool
    var error: String?
    var landscape: Bool { screen.width > screen.height }
}

/// 한 시점의 화면. text 는 모델에게 주는 목록, nodes[n] 은 그 목록의 [n] 번 항목.
/// title·listSpan·scrollMore 는 「본 화면 기억」(SeenScreens) 한 줄 요약용.
final class Snapshot {
    let text: String
    let nodes: [UINode]
    let all: [UINode]
    let bundle: String
    let title: String
    let listSpan: (String, String)?
    let scrollMore: ScrollMore?
    /// 요소가 너무 많거나 tree 가 8초를 넘겨 목록을 못 읽었다(카톡 대화방 실측) — look 으로
    let heavy: Bool
    let screen: CGSize
    let keyboard: Bool

    init(text: String, nodes: [UINode] = [], all: [UINode] = [], bundle: String, title: String = "", listSpan: (String, String)? = nil,
         scrollMore: ScrollMore? = nil, heavy: Bool = false, screen: CGSize = .zero, keyboard: Bool = false) {
        self.text = text; self.nodes = nodes; self.all = all; self.bundle = bundle; self.title = title
        self.listSpan = listSpan; self.scrollMore = scrollMore; self.heavy = heavy; self.screen = screen; self.keyboard = keyboard
    }
}

/// 접근성 트리를 모델이 읽을 번호 목록으로 바꾼다(안드로이드 ScreenReader 와 같은 형식):
///   `[번호] 종류 "글" #id ="값" 힌트="…" [입력,선택,비활성,포커스,켜짐/꺼짐,스크롤,안보임]`
/// 번호는 이번 화면의 보이는 요소 기준. 크기 0 은 [안보임], 화면 밖은 목록에서 빼고 목록 끝 [↓더 있음/↓끝] 으로만 알린다.
enum ScreenReader {
    static let MAX_NODES = 250
    static let HEAVY_NODES = 1500
    static let TREE_TIMEOUT: TimeInterval = 8

    static let INPUT: Set<String> = ["TextField", "SecureTextField", "SearchField", "TextView"]
    static let SCROLL: Set<String> = ["ScrollView", "Table", "CollectionView", "WebView", "Outline"]
    static let INTERACTIVE: Set<String> = ["Button", "Cell", "TextField", "SecureTextField", "SearchField", "TextView", "Switch", "Toggle",
        "Link", "Slider", "Tab", "SegmentedControl", "MenuItem", "PickerWheel", "Picker", "Stepper", "Icon", "DatePicker", "PopUpButton",
        "MenuButton", "CheckBox", "RadioButton", "Alert", "Sheet", "Map", "ScrollView", "Table", "CollectionView", "WebView", "Outline"]
    /// 누를 수 있는 종류(덮개 판정·좌표 요소 이름 검사용)
    static let TAPPABLE: Set<String> = ["Button", "Cell", "Link", "Switch", "Toggle", "Tab", "MenuItem", "Icon", "SegmentedControl", "Key",
        "TextField", "SearchField", "TextView", "SecureTextField", "CheckBox", "RadioButton", "PopUpButton", "MenuButton", "Image", "StaticText"]
    static let SCROLLBAR = Rx("(scroll bar|스크롤 막대)", ignoreCase: true)
    static let NAV_UP: Set<String> = ["뒤로", "뒤로 가기", "Back", "BackButton"]

    // MARK: 서버 읽기

    static func status() async -> ServerStatus {
        let r = await Iosctl.shared.cmd("status", [:], timeout: 12)
        guard r.ok else { return ServerStatus(front: "?", active: [], orientation: "?", screen: .zero, window: .zero, ok: false, error: r.error) }
        let sc = r.json.arr("screen") as? [Any] ?? []
        let w = r.json.arr("window") as? [Any] ?? []
        func n(_ a: [Any], _ k: Int) -> CGFloat { k < a.count ? CGFloat((a[k] as? NSNumber)?.doubleValue ?? 0) : 0 }
        return ServerStatus(front: r.json.s("front", "?"), active: r.json.strings("active"), orientation: r.json.s("orientation"),
                            screen: CGSize(width: n(sc, 0), height: n(sc, 1)), window: CGRect(x: n(w, 0), y: n(w, 1), width: n(w, 2), height: n(w, 3)),
                            ok: true, error: nil)
    }

    /// bundle 의 화면을 읽는다. st 는 방금 읽은 status(없으면 읽는다)
    static func read(bundle: String, status st0: ServerStatus? = nil) async -> Snapshot {
        var st = st0
        if st == nil { st = await status() }
        guard let st, st.ok else {
            return Snapshot(text: "(화면을 읽을 수 없음 — \(st?.error ?? "조작 서버 오류"))\n", bundle: "?")
        }
        let head = header(bundle: bundle, st: st)
        let t0 = Date()
        let r = await Iosctl.shared.cmd("tree", ["bundle": bundle, "max": HEAVY_NODES + 1, "depth": 60], timeout: TREE_TIMEOUT)
        let sec = Date().timeIntervalSince(t0)
        if !r.ok {
            if (r.error ?? "").contains("응답 없음") {
                return Snapshot(text: head + "(화면이 무거워 목록을 못 읽었다 — \(Int(TREE_TIMEOUT))초 초과. look 으로 눈으로 보고, 누를 곳은 look 좌표를 tap_point 로 누를 것)\n",
                                bundle: bundle, heavy: true, screen: st.screen)
            }
            return Snapshot(text: head + "(화면을 읽을 수 없음 — \(r.error ?? "?"))\n", bundle: bundle, screen: st.screen)
        }
        let count = r.json.i("count", 0)
        let truncated = count > HEAVY_NODES || r.json.b("truncated")
        let all = parse(r.json["nodes"] as? [JSON] ?? [])
        faLog.debug("tree \(bundle, privacy: .public) \(count) nodes \(Int(sec * 1000))ms")
        // 요소가 1500개를 넘어도 시간 안에 왔으면 앞쪽(문서 순서 = 화면 위쪽)은 쓸 수 있다 — 위키 문서 실측 1501개·3.8초.
        // 시간을 넘긴 화면(카톡 대화방)만 목록 없이 look 으로 넘긴다
        let note = truncated ? "(요소가 \(HEAVY_NODES)개를 넘어 앞쪽만 읽었다 — 찾는 글·버튼이 목록에 없으면 look 으로 보고 tap_point)\n" : ""
        return build(all: all, bundle: bundle, st: st, head: head + note)
    }

    static func header(bundle: String, st: ServerStatus) -> String {
        let W = Int(st.screen.width), H = Int(st.screen.height)
        var s = "앱: \(AppCatalog.label(bundle)) (\(bundle)) · \(st.landscape ? "가로" : "세로") \(W)x\(H)"
        let w = st.window
        if w.width > 0, (abs(w.width - st.screen.width) > 1 || abs(w.height - st.screen.height) > 1) {
            s += " · 창 위치 (\(Int(w.minX)),\(Int(w.minY))) \(Int(w.width))x\(Int(w.height))"
        }
        let others = st.active.filter { $0 != bundle && $0 != SPRINGBOARD && !$0.contains("ViewService") }
        if !others.isEmpty { s += " · 옆에 떠 있는 앱: " + others.map { AppCatalog.label($0) }.joined(separator: ", ") }
        return s + "\n"
    }

    static func parse(_ arr: [JSON]) -> [UINode] {
        var out: [UINode] = []
        out.reserveCapacity(arr.count)
        for (k, n) in arr.enumerated() {
            let f = (n["f"] as? [Any] ?? []).map { CGFloat(($0 as? NSNumber)?.doubleValue ?? 0) }
            let fr = f.count == 4 ? CGRect(x: f[0], y: f[1], width: f[2], height: f[3]) : .zero
            out.append(UINode(raw: n.i("i", k), parent: n.i("p", -1), depth: n.i("d", 0), type: n.s("t", "Other"),
                              label: n.s("label").trimmed, id: n.s("id").trimmed, title: n.s("title").trimmed, value: n.s("value").trimmed,
                              ph: n.s("ph").trimmed, frame: fr, off: n.b("off"), sel: n.b("sel"), focus: n.b("focus")))
        }
        // 서버는 i = 배열 순서로 준다. 혹시 다르면 배열 순서로 맞춘다
        for k in out.indices where out[k].raw != k {
            out[k] = UINode(raw: k, parent: out[k].parent, depth: out[k].depth, type: out[k].type, label: out[k].label, id: out[k].id,
                            title: out[k].title, value: out[k].value, ph: out[k].ph, frame: out[k].frame, off: out[k].off, sel: out[k].sel, focus: out[k].focus)
        }
        for k in out.indices { let p = out[k].parent; if p >= 0 && p < out.count && p != k { out[p].children.append(k) } }
        return out
    }

    static func build(all: [UINode], bundle: String, st: ServerStatus, head: String) -> Snapshot {
        let screen = CGRect(origin: .zero, size: st.screen)
        var nodes: [UINode] = []
        var sb = head
        var keyboard = false, keyCount = 0
        var truncated = false
        // 가장 큰 스크롤 목록(안쪽 요소가 가장 많은 것) — [↓더 있음/↓끝] 판정
        var mainList: Int = -1, mainCount = 0
        func descCount(_ k: Int) -> Int { all[k].children.reduce(0) { $0 + 1 + descCount($1) } }
        for k in all.indices where all[k].isScroll && visible(all[k], screen) {
            let c = descCount(k); if c > mainCount { mainCount = c; mainList = k }
        }
        var more: ScrollMore?
        var span: (String, String)?
        if mainList >= 0 {
            let box = all[mainList].frame.intersection(screen)
            var fwd = false, back = false
            var labels: [String] = []
            func walkDesc(_ k: Int) {
                for c in all[k].children {
                    let n = all[c]
                    if !n.zeroSize {
                        if n.frame.minY >= box.maxY - 1 { fwd = true }
                        if n.frame.maxY <= box.minY + 1 { back = true }
                        if n.frame.intersects(box), n.type == "StaticText" || n.type == "Cell" || n.type == "Button" {
                            let l = labelOf(n, all); if !l.isEmpty && !NAV_UP.contains(l) { labels.append(l) }
                        }
                    }
                    walkDesc(c)
                }
            }
            walkDesc(mainList)
            more = ScrollMore(back: back, forward: fwd)
            if let a = labels.first, let b = labels.last {
                func cut(_ s: String) -> String { let o = s.replacingOccurrences(of: "\n", with: " "); return o.count > 14 ? o.take(14) + "…" : o }
                span = (cut(a), cut(b))
            }
        }

        func hasLabeledDesc(_ k: Int) -> Bool { all[k].children.contains { !all[$0].label.isEmpty || hasLabeledDesc($0) } }
        func keysUnder(_ k: Int) -> Int { all[k].children.reduce(0) { $0 + (all[$1].type == "Key" ? 1 : 0) + keysUnder($1) } }
        func walk(_ k: Int, _ depth: Int, _ parentLabel: String) {
            let n = all[k]
            if n.type == "Keyboard" {
                keyboard = true
                keyCount += keysUnder(k)
                return
            }
            var childDepth = depth
            var myLabel = parentLabel
            let skipType = n.type == "Application" || n.type == "Window"
            let vis = visible(n, screen)
            let onScreenZero = n.zeroSize && screen.contains(n.frame.origin)
            let text = n.label.isEmpty ? n.title : n.label
            // 스크롤 막대 표시(「Vertical scroll bar, 1 page」)는 조작 대상이 아니다
            let scrollBar = n.type == "Other" && SCROLLBAR.contains(text)
            // 이름 없는 Cell 은 안쪽 버튼·글자가 같은 줄을 대신한다 — 따로 번호를 주면 목록이 두 배가 된다(설정 실측)
            let passThrough = n.type == "Cell" && text.isEmpty && n.value.isEmpty && hasLabeledDesc(k)
            let useful = !skipType && !scrollBar && !passThrough
                && (!text.isEmpty || !n.value.isEmpty || INTERACTIVE.contains(n.type) || (n.type == "Image" && !n.label.isEmpty))
            // 바로 위에 적은 항목의 이름에 이미 든 글자 요소는 겹치니 뺀다(버튼 「Apple Account, Sign in…」 안의 StaticText 「Apple Account」)
            let dup = n.type == "StaticText" && !text.isEmpty && !parentLabel.isEmpty && parentLabel.contains(text) && n.value.isEmpty
            if useful && !dup && (vis || (onScreenZero && !text.isEmpty)) {
                if nodes.count >= MAX_NODES { truncated = true; return }
                let i = nodes.count
                nodes.append(n)
                sb += String(repeating: "  ", count: min(depth, 8))
                sb += "[\(i)] \(n.type)"
                if !text.isEmpty { sb += " \"\(clip(text))\"" }
                if !n.title.isEmpty && n.title != text { sb += " 제목=\"\(clip(n.title))\"" }
                if !n.id.isEmpty && n.id != text && n.id.count <= 60 { sb += " #\(n.id)" }
                var f: [String] = []
                if n.type == "Switch" || n.type == "Toggle" {
                    if n.value == "1" { f.append("켜짐") } else if n.value == "0" { f.append("꺼짐") }
                } else if n.type == "SecureTextField" {
                    if !n.value.isEmpty && n.value != n.ph { sb += " =보안(•••)" }
                } else if !n.value.isEmpty && n.value != text && n.value != n.ph {
                    sb += " =\"\(clip(n.value))\""
                }
                if !n.ph.isEmpty && (n.value.isEmpty || n.value == n.ph) { sb += " 힌트=\"\(clip(n.ph))\"" }
                if n.isInput { f.append("입력") }
                if n.isScroll { f.append("스크롤") }
                if n.sel { f.append("선택") }
                if n.off { f.append("비활성") }
                if n.focus { f.append("포커스") }
                if !vis { f.append("안보임") }
                if k == mainList, let m = more { f.append(m.forward ? "↓더 있음" : "↓끝") }
                if !f.isEmpty { sb += " [\(f.joined(separator: ","))]" }
                sb += "\n"
                childDepth = depth + 1
                myLabel = text
            }
            for c in n.children { walk(c, childDepth, myLabel) }
        }
        if !all.isEmpty { walk(0, 0, "") }
        if truncated { sb += "… (항목이 많아 일부 생략 — 스크롤하면 더 보일 수 있음)\n" }
        if keyboard { sb += "(화면 키보드 떠 있음 — 키 \(keyCount)개는 목록에서 뺐다. 입력은 type_text, 닫기는 global(dismiss_keyboard))\n" }
        if nodes.isEmpty { sb += "(읽을 수 있는 항목 없음 — 직접 그리는 화면일 수 있으니 look 으로 볼 것)\n" }
        return Snapshot(text: sb, nodes: nodes, all: all, bundle: bundle, title: titleOf(all, screen), listSpan: span, scrollMore: more,
                        screen: st.screen, keyboard: keyboard)
    }

    static func visible(_ n: UINode, _ screen: CGRect) -> Bool {
        !n.zeroSize && (screen.width <= 0 || n.frame.intersects(screen))
    }

    /// 창 제목 추정(본 화면 기억용): NavigationBar 의 id·이름 → 그 안 글자 → 위쪽(140pt 안) 짧은 글자
    static func titleOf(_ all: [UINode], _ screen: CGRect) -> String {
        for (k, n) in all.enumerated() where n.type == "NavigationBar" && visible(n, screen) {
            let t = n.label.isEmpty ? n.id : n.label
            if (1...30).contains(t.count) && !t.contains(".") { return t }
            for c in all[k].children where all[c].type == "StaticText" && (1...30).contains(all[c].label.count) { return all[c].label }
        }
        for n in all where n.type == "StaticText" && visible(n, screen) && n.frame.minY < 140 && (1...20).contains(n.label.count) { return n.label }
        return ""
    }

    /// 요소 이름 — 이름·제목·값·힌트 → 안쪽 글자(누를 수 있는 자식 제외) → id → 종류
    static func labelOf(_ n: UINode, _ all: [UINode]) -> String {
        if !n.label.isEmpty { return n.label }
        if !n.title.isEmpty { return n.title }
        if !n.value.isEmpty && n.type != "SecureTextField" { return n.value }
        if !n.ph.isEmpty { return n.ph }
        if let c = childText(n, all, 0) { return c }
        if !n.id.isEmpty { return n.id }
        return n.type
    }

    /// 라벨 없는 컨테이너(예: 목록 한 줄)는 안쪽 글자로 이름을 붙인다 — 확인 게이트 판정에도 쓰인다.
    /// 안쪽에 따로 누를 수 있는 버튼은 다른 대상이다 — 그 글자는 이 항목 이름에 넣지 않는다
    /// (토스 계좌 카드 안의 「송금」 버튼 글자가 카드 이름에 섞여, 카드를 여는 탭에 송금 확인 창이 떴다 — 2026-09-26 안드로이드)
    static func childText(_ n: UINode, _ all: [UINode], _ depth: Int) -> String? {
        if depth > 3 { return nil }
        var parts: [String] = []
        for c in n.children {
            let ch = all[c]
            if ["Button", "Link", "Switch", "Toggle", "Cell"].contains(ch.type) { continue }
            let t = !ch.label.isEmpty ? ch.label : (!ch.value.isEmpty ? ch.value : childText(ch, all, depth + 1))
            if let t, !t.isEmpty { parts.append(t) }
            if parts.count >= 3 { break }
        }
        if parts.isEmpty { return nil }
        let j = parts.joined(separator: " · ")
        return j.count > 60 ? j.take(60) + "…" : j
    }

    static func clip(_ s: String) -> String {
        let one = s.replacingOccurrences(of: "\n", with: " ")
        return one.count > 80 ? one.take(80) + "…" : one
    }

    static func isAncestor(_ a: Int, of b: Int, _ all: [UINode]) -> Bool {
        var c = all[b].parent
        var guardN = 0
        while c >= 0 && guardN < 200 { if c == a { return true }; c = all[c].parent; guardN += 1 }
        return false
    }

    /// 누를 지점 — 가운데가 떠 있는 버튼에 덮여 있으면 대상 안의 안 덮인 곳을 고른다(안드로이드 tapPoint).
    /// 화면 밖으로 걸친 요소는 화면 안 부분의 가운데를 쓴다
    static func tapPoint(_ n: UINode, _ snap: Snapshot) -> CGPoint {
        let screen = CGRect(origin: .zero, size: snap.screen)
        let r = screen.width > 0 ? n.frame.intersection(screen) : n.frame
        let all = snap.all
        let others = all.filter { o in
            o.raw != n.raw && TAPPABLE.contains(o.type) && o.type != "StaticText" && o.type != "Image" && !o.zeroSize && o.frame.intersects(r)
                && !isAncestor(o.raw, of: n.raw, all) && !isAncestor(n.raw, of: o.raw, all)
        }
        let center = CGPoint(x: r.midX, y: r.midY)
        if others.isEmpty { return center }
        let cands: [(CGFloat, CGFloat)] = [(0.5, 0.5), (0.2, 0.5), (0.8, 0.5), (0.5, 0.25), (0.5, 0.75), (0.12, 0.3), (0.88, 0.3), (0.12, 0.7), (0.88, 0.7)]
        for (fx, fy) in cands {
            let p = CGPoint(x: r.minX + r.width * fx, y: r.minY + r.height * fy)
            if !others.contains(where: { $0.frame.contains(p) }) { return p }
        }
        return center
    }

    /// 그 좌표에 실제로 있는 요소(가장 작은 것) — 탭 직전 이름 검사용
    static func nodeAt(_ p: CGPoint, _ snap: Snapshot) -> UINode? {
        snap.all.filter { $0.type != "Application" && $0.type != "Window" && !$0.zeroSize && $0.frame.contains(p) && !$0.isScroll
            && (TAPPABLE.contains($0.type) || !$0.label.isEmpty) }
            .min(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
    }

    /// 요소가 경고창(Alert·Sheet) 안에 있나 — 권한 허용·설정 변경 창의 버튼은 늘 확인
    static func inAlert(_ n: UINode, _ all: [UINode]) -> Bool {
        var c = n.raw
        var g = 0
        while c >= 0 && g < 200 { if all[c].type == "Alert" { return true }; c = all[c].parent; g += 1 }
        return false
    }
}
