import SwiftUI

// 홈(목록 칸) — 머리 · 상태 카드 · 필터 칩 · sticky 날짜 머리 목록(안드로이드 ui/Home.kt)

struct HomeHeader: View {
    @EnvironmentObject var run: RunState
    @ObservedObject var ui = UIModel.shared
    @ObservedObject var theme = ThemeState.shared
    @Environment(\.fa) private var C
    @FocusState private var focus: Bool
    var body: some View {
        HStack(spacing: 0) {
            if ui.searchOpen {
                HStack(spacing: 8) {
                    IcView(name: "search", color: C.dim, size: 17)
                    ZStack(alignment: .leading) {
                        if ui.query.isEmpty { Text("제목·요청에서 찾기").font(.fa(16)).foregroundStyle(C.dim).lineLimit(1) }
                        TextField("", text: $ui.query).font(.fa(16)).foregroundStyle(C.text).tint(C.accent).focused($focus)
                            .onChange(of: ui.query) { _, _ in ui.reload() }
                    }
                }.padding(.horizontal, 12).frame(height: 44).background(RoundedRectangle(cornerRadius: FaR.small).fill(C.panel2))
                    .onAppear { focus = true }
                IconBtn(icon: "x", desc: "검색 닫기") { ui.searchOpen = false; if !ui.query.isEmpty { ui.query = ""; ui.reload() } }
            } else {
                Mark(d: 30)
                Text("Fold Agent").font(.fa(15, true)).foregroundStyle(C.text).kerning(-0.2).lineLimit(1)
                    .padding(.leading, 6).frame(maxWidth: .infinity, alignment: .leading)
                IconBtn(icon: themeIcon, desc: "테마 바꾸기") { theme.set(nextTheme) }
                IconBtn(icon: "search", desc: "검색") { ui.searchOpen = true }
                IconBtn(icon: "new", desc: "새 대화", enabled: !run.busy) { ui.startNew() }
                IconBtn(icon: "settings", desc: "설정") { ui.openSettings() }
            }
        }.padding(.leading, 16).padding(.trailing, 6).frame(height: 56)
    }
    private var themeIcon: String { theme.mode == "light" ? "sun" : theme.mode == "dark" ? "moon" : "circle.half" }
    private var nextTheme: String { theme.mode == "system" ? "light" : theme.mode == "light" ? "dark" : "system" }
}

/// 상태 카드 — 에이전트 상태를 글로. 확인 대기는 호박 물듦(실행 버튼은 여기 두지 않는다 — 확인은 카드 한 곳에서만)
struct StatusCard: View {
    @EnvironmentObject var run: RunState
    @Environment(\.fa) private var C
    var body: some View {
        Group {
            if run.confirm != nil || run.phase == .confirming {
                HStack(spacing: 12) {
                    Circle().fill(C.glowWait).frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("확인을 기다려요").font(.fa(15, true)).foregroundStyle(C.text)
                        Text("확인 카드에서 실행 또는 취소를 눌러 주세요").font(.fa(13)).foregroundStyle(C.dim)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.padding(16).background(shape.fill(C.waitTint)).overlay(shape.strokeBorder(C.glowWait.opacity(0.45), lineWidth: 1))
            } else if run.busy {
                HStack(spacing: 12) {
                    if run.phase == .paused { Circle().fill(C.stop).frame(width: 8, height: 8) } else { BreathingDot(color: C.accent) }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(RunText.line(run)).font(.fa(14)).foregroundStyle(C.text).lineLimit(2)
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Text(RunText.meta(run)).font(.fa(12)).foregroundStyle(C.dim).monospacedDigit()
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    HandBtn()
                    StopBtn { Agents.control.cancel() }
                }.padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 14).background(shape.fill(C.accentTint))
            } else if let why = ServerText.problem(run.server) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        IcView(name: "alert", color: C.warn, size: 18)
                        Text("조작 서버 연결 안 됨").font(.fa(15, true)).foregroundStyle(C.text)
                    }
                    Text(why).font(.fa(13)).foregroundStyle(C.dim).fixedSize(horizontal: false, vertical: true)
                    Text("다른 앱 조작만 안 되고, 비서·웹·스킬은 그대로 돼요.").font(.fa(12)).foregroundStyle(C.dim)
                    TextBtn(label: "다시 확인", color: C.onAccent, border: C.accent, fill: C.accent) { Task { await Agents.control.checkServer() } }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(shape.fill(C.warnTint)).overlay(shape.strokeBorder(C.warn.opacity(0.4), lineWidth: 1))
            } else {
                HStack(spacing: 10) {
                    Circle().fill(C.ok).frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("준비됨 · \(Prefs.model)").font(.fa(14)).foregroundStyle(C.text).lineLimit(1)
                        Text(run.server == .unknown ? "조작 서버 확인 중 · ⌘K 또는 제어 센터 버튼으로 불러요" : "제어 센터 버튼이나 ⌘K 로 불러요")
                            .font(.fa(12)).foregroundStyle(C.dim).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    IconBtn(icon: "mic", desc: "말하기") {
                        // 홈 입력줄 마이크와 같은 동작 — 다 말하면 대화방 칩대로 보낸다
                        if VoiceInput.shared.active { VoiceInput.shared.finish(); return }
                        VoiceInput.shared.start(target: "home") { t, stt in
                            if !t.isEmpty { UIModel.shared.sendViaChoice(t, source: "voice", files: "home", stt: stt) }
                        }
                    }
                }.padding(.horizontal, 16).padding(.vertical, 13).background(shape.fill(C.panel))
            }
        }.padding(.horizontal, 12)
    }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: FaR.card) }
}

/// 상태 문장(카드·진행 줄·목록 줄이 같이 쓴다)
enum RunText {
    @MainActor static func line(_ run: RunState) -> String {
        if run.phase == .paused { return HITL_PAUSED_TEXT }
        if run.confirm != nil { return "확인을 기다려요 — 실행 또는 취소" }
        if run.choice != nil { return "어떻게 할지 골라 주세요" }
        let s = PlainText.of(run.status)
        return s.isEmpty ? (run.phase == .thinking ? "생각하는 중" : "작업 중") : s
    }
    @MainActor static func meta(_ run: RunState) -> String {
        var p = ["\(run.steps.count)단계"]
        if let s = run.startedAt { p.append(Fmt.dur(Date().timeIntervalSince(s))) }
        return p.joined(separator: " · ")
    }
}

enum ServerText {
    /// 조작 서버 문제 문장 — 정상·확인 전이면 nil
    static func problem(_ s: ServerLink) -> String? {
        switch s {
        case .ok, .unknown: return nil
        case .noToken: return "토큰이 없어요 — 맥에서 `iosctl ipad serve` 후 `iosctl ipad pair` 를 실행하세요."
        case .unauthorized: return "토큰이 맞지 않아요 — 맥에서 `iosctl ipad pair` 를 다시 실행하세요."
        case .down(let why): return "서버가 응답하지 않아요(\(why)) — 맥에서 `iosctl ipad serve` 후 `iosctl ipad pair` 를 실행하세요."
        }
    }
    static func line(_ s: ServerLink) -> String {
        switch s {
        case .unknown: return "확인 전"
        case .ok(let v): return "연결됨 · v\(v)"
        case .noToken: return "토큰 없음 — 맥에서 iosctl ipad pair"
        case .unauthorized: return "토큰이 맞지 않음 — 맥에서 iosctl ipad pair"
        case .down(let w): return "연결 안 됨 — \(w)"
        }
    }
}

struct FilterChips: View {
    @ObservedObject var ui = UIModel.shared
    var body: some View {
        let chips: [(String, String)] = [("all", "전체"), ("today", "오늘"), ("pinned", "고정"), ("failed", "실패"), ("archived", "보관함"), ("trash", "휴지통")]
            + (ui.showTests ? [("tests", "시험")] : [])
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) { ForEach(chips, id: \.0) { k, l in FaChip(label: l, on: ui.chip == k) { ui.pickChip(k) } } }
                .padding(.horizontal, 12).padding(.vertical, 10)
        }
    }
}

/// 날짜 묶음 — 머리 키는 그날 0시(표시 글자가 아니라)
private struct DayGroup: Identifiable { let id: String; let title: String; var rows: [RecordSummary] }

struct RecordList: View {
    @EnvironmentObject var run: RunState
    @ObservedObject var ui = UIModel.shared
    @Environment(\.fa) private var C
    @State private var visible: [String: Bool] = [:]

    private var groups: [DayGroup] {
        let trash = ui.chip == "trash"
        let groupPinned = ["all", "today", "tests"].contains(ui.chip)
        var out: [DayGroup] = []
        let pinned = groupPinned ? ui.rows.filter(\.pinned) : []
        if !pinned.isEmpty { out.append(DayGroup(id: "h-pin", title: "고정", rows: pinned)) }
        let rest = (groupPinned ? ui.rows.filter { !$0.pinned } : ui.rows).sorted { $0.updated > $1.updated }
        for r in rest {
            let key = trash ? "h-trash" : "h-\(Int(Fmt.dayStart(r.updated).timeIntervalSince1970))"
            if out.last?.id == key { out[out.count - 1].rows.append(r) }
            else { out.append(DayGroup(id: key, title: trash ? "휴지통" : Fmt.dayHead(r.updated), rows: [r])) }
        }
        return out
    }

    var body: some View {
        let trash = ui.chip == "trash"
        ScrollViewReader { proxy in
            List {
                if trash && !ui.rows.isEmpty {
                    HStack {
                        Text("\(Prefs.trashDays)일이 지나면 영구 삭제돼요").font(.fa(12)).foregroundStyle(C.dim).frame(maxWidth: .infinity, alignment: .leading)
                        TextBtn(label: "휴지통 비우기 \(ui.rows.count)", color: C.accentText) { ui.purgeAsk = true }
                    }.padding(.horizontal, 16).padding(.vertical, 6).plainRow(C.bg)
                }
                if ui.listLoaded && ui.rows.isEmpty { EmptyState().plainRow(C.bg) }
                ForEach(groups) { g in
                    Section {
                        ForEach(g.rows, id: \.id) { r in
                            RecordRow(r: r, trash: trash)
                                .id(r.id)
                                .onAppear { visible[r.id] = true; ui.listAnchor = firstVisible() }
                                .onDisappear { visible[r.id] = nil; ui.listAnchor = firstVisible() }
                                .plainRow(C.bg)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    if !trash && !ui.isRunning(r.id) {
                                        Button(role: .destructive) { ui.trash(r.id) } label: { Label("휴지통", systemImage: "trash") }.tint(C.accent)
                                    }
                                }
                        }
                    } header: {
                        Text(g.title).font(.fa(12, true)).foregroundStyle(C.dim)
                            .padding(.horizontal, 16).padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading).background(C.bg)
                            .listRowInsets(EdgeInsets())
                    }
                }
                Color.clear.frame(height: 24).plainRow(C.bg)
            }
            .listStyle(.plain).listSectionSpacing(0).scrollContentBackground(.hidden).environment(\.defaultMinListRowHeight, 0)
            .environment(\.defaultMinListHeaderHeight, 0)
            .onAppear {
                // 배치가 바뀌어 목록이 새로 그려지면 보던 줄로
                if let a = ui.listAnchor { DispatchQueue.main.async { proxy.scrollTo(a, anchor: .top) } }
            }
        }
    }

    private func firstVisible() -> String? { ui.rows.first { visible[$0.id] == true }?.id ?? ui.listAnchor }
}

private extension View {
    func plainRow(_ bg: Color) -> some View {
        self.listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(bg)
    }
}

private struct EmptyState: View {
    @ObservedObject var ui = UIModel.shared
    @Environment(\.fa) private var C
    var body: some View {
        VStack(spacing: 12) {
            IcView(name: ui.chip == "trash" ? "trash" : "chat", color: C.dim, size: 24)
                .frame(width: 52, height: 52).background(RoundedRectangle(cornerRadius: FaR.card).fill(C.panel2))
            Text(msg).font(.fa(14)).foregroundStyle(C.dim).multilineTextAlignment(.center).lineSpacing(4)
            Text("build \(Fmt.buildTime)").font(.fa(11)).foregroundStyle(C.dim.opacity(0.6))
        }.padding(.horizontal, 32).padding(.vertical, 48).frame(maxWidth: .infinity)
    }
    private var msg: String {
        let q = ui.query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty { return "「\(q)」에 맞는 대화가 없어요" }
        switch ui.chip {
        case "trash": return "휴지통이 비었어요"
        case "archived": return "보관한 대화가 없어요"
        case "pinned": return "고정한 대화가 없어요 — 대화를 길게 눌러 고정하세요"
        case "failed": return "실패한 대화가 없어요"
        case "today": return "오늘 시킨 일이 없어요"
        default: return "아직 시킨 일이 없어요. 제어 센터 버튼이나 ⌘K 로 불러 보세요"
        }
    }
}

/// 목록 줄 한 개(= 세션). 탭 = 대화방 · 길게(오른쪽 클릭) = 메뉴 · 왼쪽으로 밀기 = 휴지통(실행 취소 5초).
/// 작업 중인 방은 물듦 + 원형 ■, 보관·휴지통은 막는다.
struct RecordRow: View {
    let r: RecordSummary
    let trash: Bool
    @EnvironmentObject var run: RunState
    @ObservedObject var ui = UIModel.shared
    @Environment(\.fa) private var C

    var body: some View {
        let running = ui.isRunning(r.id)
        let selected = ui.screen == "room" && ui.roomId == r.id
        HStack(spacing: 12) {
            IcView(name: Fmt.toolIcon(r.lastTool), color: running ? C.accentText : C.dim, size: 18)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: FaR.small).fill(running ? C.accent.opacity(0.18) : C.panel2))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(r.title.isEmpty ? (r.lastRequest.isEmpty ? "(빈 대화)" : r.lastRequest) : r.title)
                        .font(.fa(15, true)).foregroundStyle(C.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Text(Fmt.rowTime(r.updated)).font(.fa(12)).foregroundStyle(C.dim).lineLimit(1)
                }
                HStack(alignment: .top, spacing: 6) {
                    Text(running ? PlainText.of(run.status) : (r.summary.isEmpty ? r.lastRequest : r.summary))
                        .font(.fa(13)).foregroundStyle(C.dim).lineLimit(2).lineSpacing(2).frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 4) {
                        if !running && Fmt.failed(r.lastStatus) { Pill(text: Fmt.statusLabel(r.lastStatus), fg: C.warn, bg: C.warnTint) }
                        if !running && r.lastStatus == "cancel" { Pill(text: "멈춤", fg: C.stop, bg: C.panel2) }
                        if r.turns >= 2 { Pill(text: "\(r.turns)턴", fg: C.dim, bg: C.panel2) }
                        if r.pinned { IcView(name: "pin", color: C.accentText, size: 14) }
                    }
                }
                if trash, let t = r.trashedAt {
                    let left = Prefs.trashDays - Int(Date().timeIntervalSince(t) / 86_400)
                    Text("남은 날 \(max(0, left))일").font(.fa(12)).foregroundStyle(C.warn)
                }
            }
            if running { StopBtn { Agents.control.cancel() } }
            if trash {
                Button { ui.restore(r.id) } label: { IcView(name: "restore", color: C.text, size: 20).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel("복원")
            }
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 12)
        .background(running ? C.accentTint : selected ? C.panel : C.bg)
        .overlay(alignment: .leading) { if selected { Rectangle().fill(C.accent).frame(width: 3) } }
        .overlay(alignment: .bottom) { Rectangle().fill(C.panel2).frame(height: 1).padding(.leading, 16) }
        .contentShape(Rectangle())
        .onTapGesture { if !trash { ui.openRoom(r.id) } }
        .hoverEffect(.highlight)
        .contextMenu { menu(running: running) }
    }

    @ViewBuilder private func menu(running: Bool) -> some View {
        if trash {
            Button { ui.restore(r.id) } label: { Label("복원", systemImage: "arrow.counterclockwise") }
        } else {
            Button { ui.renaming = (r.id, r.title) } label: { Label("이름 바꾸기", systemImage: "pencil") }
            Button { ui.pin(r.id, !r.pinned) } label: { Label(r.pinned ? "고정 풀기" : "고정", systemImage: "pin") }
            Button { ui.archive(r.id, !r.archived) } label: { Label(r.archived ? "보관 풀기" : "보관", systemImage: "archivebox") }.disabled(running)
            Button(role: .destructive) { ui.trash(r.id) } label: { Label("휴지통으로", systemImage: "trash") }.disabled(running)
        }
    }
}

/// 홈 화면 전체(목록 칸) — 머리 · 상태 카드 · 칩 · 목록. 입력줄은 바깥
struct HomePane: View {
    @Environment(\.fa) private var C
    var body: some View {
        VStack(spacing: 0) {
            HomeHeader()
            StatusCard()
            FilterChips()
            RecordList()
        }.background(C.bg)
    }
}

/// 홈 입력줄 — 위에 대화방 칩 한 줄. 보내면 칩대로 방을 바꾼 뒤 실행
struct HomeComposer: View {
    var primary = true
    var hPad: CGFloat = 12
    @EnvironmentObject var run: RunState
    @ObservedObject var ui = UIModel.shared
    var body: some View {
        Composer(line: "home", hint: "무엇을 해 드릴까요?", enabled: !run.busy,
                 disabledWhy: run.busy ? "작업 중 — 끝나거나 정지한 뒤에 보낼 수 있어요" : "",
                 text: $ui.draft, primary: primary, hPad: hPad,
                 onSend: { t, src, stt in ui.sendViaChoice(t, source: src, files: "home", stt: stt) },
                 header: { RoomChips() })
    }
}
