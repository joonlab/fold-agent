import SwiftUI
import UniformTypeIdentifiers

/// 입력줄 첨부 칩 하나 — 고른 파일은 Paths.dir("inbox") 에 복사해 둔다(홈맥 업로드는 Remote 갈래 몫, fileId 는 비워 둔다)
struct PendingFile: Identifiable, Hashable {
    let id = UUID()
    var name: String
    var size: Int
    var mime: String?
    var url: URL                   // inbox 사본
    var tooBig: Bool { size > PendingFile.MAX_BYTES }
    var isImage: Bool { (mime ?? "").hasPrefix("image/") }

    static let MAX_FILES = 5
    static let MAX_BYTES = 25 * 1024 * 1024
    static let HINT_TOO_BIG = "25MB 넘는 파일은 보낼 수 없어요 — 칩을 눌러 빼 주세요"
    static let HINT_NO_TEXT = "이 파일로 무엇을 할지 말하거나 적어 주세요"
    var chipLabel: String { "📄 " + (name.count > 18 ? String(name.prefix(17)) + "…" : name) + " · " + Fmt.size(size) + (tooBig ? " · 너무 큼" : "") }
}

/// 대화방 칩(안드로이드 RoomChoice 와 같은 규칙) — [이어서·현재 방](이어 가기 시간 안일 때만) [＋ 새 대화] [최근 방 3개]
struct RoomOption: Hashable { var id: String?; var label: String; var room: String }

/// 빠른 입력 카드가 무엇을 받는가
enum QuickMode: Equatable { case ask, reply(String), note }

struct Snack: Identifiable { let id = UUID(); var text: String; var action: String?; var onAction: (() -> Void)? }

/// 앱 화면의 상태 한 벌 — 창 폭이 바뀌어 배치가 1단↔2단으로 바뀌어도 선택 방·필터·입력 중 글이 그대로다(안드로이드 AppState).
/// 기록은 RecordStore 만 쓴다. 저장소 호출은 io 큐에서, 결과 반영은 메인에서.
@MainActor
final class UIModel: ObservableObject {
    static let shared = UIModel()
    private let io = DispatchQueue(label: "kr.joonlab.foldagent.ui-io", qos: .userInitiated)
    private var store: RecordStore { Records.store }
    private var run: RunState { RunState.shared }

    // ---- 화면 이동: home · room · settings. 넓은 창에선 home 이 왼쪽에 늘 있고 room/settings 가 오른쪽 칸
    @Published var screen = "home"
    @Published var roomId: String?

    // ---- 목록
    @Published var chip = "all"            // all · today · pinned · failed · archived · trash · tests
    @Published var query = ""
    @Published var searchOpen = false
    @Published var rows: [RecordSummary] = []
    @Published var listLoaded = false
    @Published var currentId = ""
    @Published var showTests = Prefs.showTests

    // ---- 대화방
    @Published var turns: [TurnCard]?
    @Published var turnsFor: String?
    @Published var rated: [String: Bool] = [:]
    @Published var openSteps: Set<String> = []
    /// 방마다 마지막으로 본 항목 — 배치가 바뀌어 대화방이 새로 그려져도 읽던 자리 그대로
    var roomAnchor: [String: String] = [:]
    /// 방마다 맨 아래로 내린 내용 서명 — 같은 내용이면 다시 내리지 않는다
    var autoScrolled: [String: String] = [:]
    var listAnchor: String?

    // ---- 입력
    @Published var draft = ""
    @Published var roomDraft = ""
    @Published var homeFiles: [PendingFile] = []
    @Published var roomFiles: [PendingFile] = []
    @Published var quickFiles: [PendingFile] = []
    /// 빠른 입력이 어디서 열렸나 — popup(앱 안 ⌘K·마이크) · control(제어 센터 버튼)
    var quickSource = "popup"
    /// 진행 중 턴 말풍선 아래 파일 줄(보낼 때 채운다)
    @Published var liveFiles: [UserFile] = []
    @Published var focusTick = 0

    // ---- 대화방 칩
    @Published var options: [RoomOption] = []
    @Published var pickKey: String?          // 고른 칩(id, 새 대화 "new"). nil = 기본값(맨 앞)
    private var choiceAt = Date.distantPast

    // ---- 겹쳐 뜨는 것
    @Published var snack: Snack?
    @Published var quickOpen = false
    @Published var quickMode: QuickMode = .ask
    @Published var renaming: (id: String, title: String)?
    @Published var purgeAsk = false
    @Published var bigImage: Attachment?

    private var obs: NSObjectProtocol?

    init() {
        obs = NotificationCenter.default.addObserver(forName: .recordsChanged, object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated { self?.onRecord(n.object as? RecordEvent) }
        }
    }

    // MARK: 알림 줄

    func toast(_ text: String, action: String? = nil, seconds: Double = 3.5, onAction: (() -> Void)? = nil) {
        let s = Snack(text: text, action: action, onAction: onAction)
        snack = s
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in if self?.snack?.id == s.id { self?.snack = nil } }
    }

    // MARK: 목록

    private func filter() -> RecordFilter {
        let q = query.trimmingCharacters(in: .whitespaces)
        var f = RecordFilter(); f.query = q
        switch chip {
        case "today": f.since = Fmt.dayStart()
        case "pinned": f.pinnedOnly = true
        case "archived": f.shelf = .archived
        case "trash": f.shelf = .trash; f.includeTests = true
        case "tests": f.includeTests = true
        default: break
        }
        return f
    }

    private var reloadSeq = 0
    func reload() {
        let f = filter(), c = chip; reloadSeq += 1; let seq = reloadSeq
        let st = store
        io.async {
            let r = st.list(f)
            let out: [RecordSummary]
            switch c {
            case "failed": out = r.filter { Fmt.failed($0.lastStatus) }
            case "tests": out = r.filter { $0.source == "adb" }
            default: out = r
            }
            let cur = st.currentId()
            DispatchQueue.main.async { [weak self] in
                guard let self, seq == self.reloadSeq else { return }
                self.rows = out; self.listLoaded = true; self.currentId = cur
            }
        }
        // 듣는 중엔 칩을 그대로(말하는 사이 기본 칩이 「새 대화」로 바뀌면 헷갈린다)
        if !run.listening { rebuildChoice() }
    }

    func pickChip(_ c: String) { chip = c; reload() }

    func loadRoom(_ id: String) {
        let st = store
        io.async {
            let t = st.get(id)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.roomId == id else { return }
                self.turns = t; self.turnsFor = id
            }
        }
    }

    private func onRecord(_ e: RecordEvent?) {
        reload()
        guard let r = roomId else { return }
        switch e {
        case .changed(let id)?, .restored(let id)?: if id == r { loadRoom(id) }
        case .purged(let ids, _)?: if ids.contains(r) { roomId = nil; if screen == "room" { screen = "home" } }
        case .rebuilt?: loadRoom(r)
        default: break
        }
    }

    // MARK: 이동

    func openRoom(_ id: String) {
        if roomId != id { turns = nil; turnsFor = nil }
        roomId = id; screen = "room"
        loadRoom(id)
    }
    func openCurrentRoom() {
        let st = store
        io.async { let id = st.currentId(); DispatchQueue.main.async { [weak self] in self?.currentId = id; self?.openRoom(id) } }
    }
    func openSettings() { screen = "settings" }
    func goHome() { screen = "home" }

    // MARK: 대화방 칩

    func rebuildChoice() {
        choiceAt = Date()
        let st = store, win = TimeInterval(Prefs.continueWindowSec)
        io.async {
            let cur = st.currentId()
            let rooms = st.list(RecordFilter()).filter { $0.turns > 0 }.sorted { $0.updated > $1.updated }
            let curSum = rooms.first { $0.id == cur }
            let fresh = curSum != nil && win > 0 && Date().timeIntervalSince(curSum!.updated) < win
            var out: [RoomOption] = []
            if fresh, let c = curSum { out.append(RoomOption(id: c.id, label: "이어서 · \(Fmt.short(c))", room: Fmt.short(c))) }
            out.append(RoomOption(id: nil, label: "＋ 새 대화", room: "새 대화"))
            for r in rooms.filter({ !fresh || $0.id != curSum!.id }).prefix(3) {
                out.append(RoomOption(id: r.id, label: "\(Fmt.short(r)) · \(Fmt.whenShort(r.updated))", room: Fmt.short(r)))
            }
            DispatchQueue.main.async { [weak self] in self?.options = out }
        }
    }
    /// 「이어서」 칩은 이어 가기 시간이 지나면 빠져야 한다 — 저장소 이벤트가 없으니 5초마다 다시 만든다(듣는 중엔 멈춤)
    func tickChoice() { if !run.listening && Date().timeIntervalSince(choiceAt) > 5 { rebuildChoice() } }

    func key(_ o: RoomOption) -> String { o.id ?? "new" }
    var pickedIndex: Int {
        guard let k = pickKey, let i = options.firstIndex(where: { key($0) == k }) else { return 0 }
        return i
    }
    var pickedOption: RoomOption? { options.indices.contains(pickedIndex) ? options[pickedIndex] : nil }

    // MARK: 보내기

    /// 홈 입력줄·빠른 입력 — 고른 칩대로 방을 정한 뒤 실행. 보이는 칩 그대로 보낸다
    func sendViaChoice(_ text: String, source: String, files line: String? = "home", option: RoomOption? = nil, stt: JSON? = nil) {
        if run.busy { toast("작업 중 — 끝나거나 정지한 뒤에 보낼 수 있어요"); return }
        if let line, filesOf(line).contains(where: { $0.tooBig }) { restoreDraft(line, text); toast(PendingFile.HINT_TOO_BIG); return }
        let opt = option ?? pickedOption ?? RoomOption(id: nil, label: "＋ 새 대화", room: "새 대화")
        let st = store
        io.async {
            var err: String?
            var id = opt.id ?? ""
            if opt.id == nil { id = st.startNew() }
            else if st.currentId() != id { do { try st.select(id) } catch { err = error.localizedDescription } }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let err { self.toast(err.isEmpty ? "대화방을 바꾸지 못했어요" : err); self.restoreDraft(line, text); return }
                self.currentId = id
                if self.screen == "room" { self.openRoom(id) }
                self.pickKey = nil
                self.start(text, roomId: id, source: source, line: line, stt: stt,
                           note: opt.id == nil ? "＋ 새 대화" : "↳ 「\(opt.room)」에 이어서")
            }
        }
    }

    /// 대화방 입력줄 — 그 방에 보낸다
    func sendToRoom(_ id: String, _ text: String, source: String, stt: JSON? = nil) {
        if run.busy { toast("작업 중 — 끝나거나 정지한 뒤에 보낼 수 있어요"); return }
        if roomFiles.contains(where: { $0.tooBig }) { restoreDraft("room", text); toast(PendingFile.HINT_TOO_BIG); return }
        let st = store
        io.async {
            var err: String?
            if st.currentId() != id { do { try st.select(id) } catch { err = error.localizedDescription } }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let err { self.toast(err.isEmpty ? "대화를 바꾸지 못했어요" : err); self.restoreDraft("room", text); return }
                self.currentId = id
                self.start(text, roomId: id, source: source, line: "room", stt: stt, note: nil)
            }
        }
    }

    private func start(_ text: String, roomId: String, source: String, line: String?, stt: JSON?, note: String?) {
        var m = TaskMeta(); m.source = source; m.roomId = roomId; m.stt = stt
        let files = line.map { filesOf($0) } ?? []
        // 업로드는 Remote 갈래가 한다 — 여기선 이름·크기·종류만(파일은 inbox 에 복사돼 있다)
        m.userFiles = files.map { UserFile(title: $0.name, mime: $0.mime, size: $0.size, fileId: nil, localPath: "inbox/" + $0.url.lastPathComponent) }
        let ok = Agents.control.start(text, meta: m)
        if ok {
            liveFiles = m.userFiles
            if let line { clearFiles(line) }
            if let note { toast(note, seconds: 2.5) }
        } else {
            restoreDraft(line, text)
            toast(run.busy ? "작업 중 — 끝나거나 정지한 뒤에 보낼 수 있어요" : "실행을 시작하지 못했어요")
        }
        reload()
    }

    private func restoreDraft(_ line: String?, _ text: String) {
        if line == "room" { if roomDraft.isEmpty { roomDraft = text } } else if line == "home" { if draft.isEmpty { draft = text } }
    }

    // MARK: 첨부

    func filesOf(_ line: String) -> [PendingFile] { line == "room" ? roomFiles : line == "quick" ? quickFiles : homeFiles }
    private func setFiles(_ line: String, _ v: [PendingFile]) {
        switch line { case "room": roomFiles = v; case "quick": quickFiles = v; default: homeFiles = v }
    }
    func clearFiles(_ line: String) { setFiles(line, []) }
    func removeFile(_ line: String, _ f: PendingFile) {
        setFiles(line, filesOf(line).filter { $0.id != f.id })
        try? FileManager.default.removeItem(at: f.url)
    }

    /// 고른 데이터(사진) 또는 파일 URL → inbox 사본 → 칩. 5개 넘는 건 빼고 안내
    func addFile(_ line: String, name: String, data: Data?, from url: URL?, mime: String?) {
        if filesOf(line).count >= PendingFile.MAX_FILES { toast("파일은 \(PendingFile.MAX_FILES)개까지예요"); return }
        let dst = Paths.dir("inbox").appendingPathComponent(String(UUID().uuidString.prefix(8)) + "-" + name)
        do {
            if let data { try data.write(to: dst) }
            else if let url {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                try FileManager.default.copyItem(at: url, to: dst)
            } else { return }
        } catch { toast("읽을 수 없는 파일이에요"); return }
        let size = (try? FileManager.default.attributesOfItem(atPath: dst.path)[.size] as? Int) ?? 0
        let f = PendingFile(name: name, size: size, mime: mime, url: dst)
        setFiles(line, filesOf(line) + [f])
        if f.tooBig { toast(PendingFile.HINT_TOO_BIG) }
    }

    // MARK: 기록 조작(사용자 조작 — 에이전트 확인 게이트와 별개)

    private func storeOp(_ what: String, _ op: @escaping (RecordStore) throws -> Void, then: (() -> Void)? = nil) {
        let st = store
        io.async {
            var err: Error?
            do { try op(st) } catch { err = error }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let err { self.toast(err.localizedDescription.isEmpty ? "\(what) 실패" : err.localizedDescription) } else { then?() }
                self.reload(); if let r = self.roomId { self.loadRoom(r) }
            }
        }
    }

    func isRunning(_ id: String) -> Bool { run.busy && run.roomId == id }

    func rename(_ id: String, _ title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines); guard !t.isEmpty else { return }
        storeOp("이름 바꾸기") { $0.rename(id, title: t) }
    }
    func pin(_ id: String, _ on: Bool) { storeOp("고정") { $0.pin(id, on) } }
    func archive(_ id: String, _ on: Bool) {
        if on && isRunning(id) { toast("작업 중인 대화는 보관할 수 없어요"); return }
        storeOp("보관", { $0.archive(id, on) }) { [weak self] in self?.toast(on ? "보관함으로 옮겼어요" : "보관을 풀었어요") }
    }
    func trash(_ id: String) {
        if isRunning(id) { toast("작업 중인 대화는 휴지통으로 옮길 수 없어요"); return }
        storeOp("휴지통", { $0.delete(id) }) { [weak self] in
            guard let self else { return }
            if self.roomId == id { self.roomId = nil; if self.screen == "room" { self.screen = "home" } }
            self.toast("휴지통으로 옮겼어요", action: "실행 취소", seconds: 5) { [weak self] in self?.restore(id) }
        }
    }
    func restore(_ id: String) { storeOp("복원", { _ = $0.restore(id) }) { [weak self] in self?.toast("복원했어요") } }
    func purge(_ ids: [String]) { storeOp("영구 삭제", { $0.purge(ids, olderThanDays: 0) }) { [weak self] in self?.toast("\(ids.count)개 대화를 영구 삭제했어요") } }

    func startNew() {
        if run.busy { toast("작업 중에는 새 대화를 시작할 수 없어요 — 끝나거나 정지한 뒤에"); return }
        let st = store
        io.async {
            let id = st.startNew()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.currentId = id; self.openRoom(id); self.reload(); self.focusTick += 1
            }
        }
    }

    /// 잘했어/틀렸어 — 한 run 에 한 번만
    func rate(_ runId: String, _ good: Bool) {
        guard !runId.isEmpty, rated[runId] == nil else { return }
        rated[runId] = good
        Agents.control.rate(runId: runId, good: good)
    }

    /// 실행이 끝났다 — 진행 중 턴을 걷고 목록·열린 방을 다시 읽는다
    func onFinished() {
        liveFiles = []
        reload()
        if let r = roomId { loadRoom(r) }
    }

    // MARK: 빠른 입력

    func openQuick(_ mode: QuickMode = .ask, source: String = "popup") {
        quickMode = mode; quickSource = source; quickOpen = true; pickKey = nil
        if mode == .ask { rebuildChoice() }
    }
    func closeQuick() { quickOpen = false; quickMode = .ask }
}
