import SwiftUI

/// 뿌리 화면 — 창 폭으로 배치를 고른다(기기 종류가 아니라 실제 창 폭).
/// ≥700pt = 2단(왼쪽 목록 360pt ⎮ 오른쪽 대화방·설정, 가운데 레일로 폭 조절) · 미만 = 1단(홈 → 대화방·설정, 뒤로).
/// 상태는 전부 UIModel 에 있어 회전·창 크기 변화로 배치가 바뀌어도 선택 방·스크롤·입력 중 글·듣기가 그대로다.
/// 맨 위 순서: 화면 < 테두리 빛 < 알림 줄 < 빠른 입력 < 대화상자 < 선택 카드 < 확인 카드
struct RootView: View {
    @EnvironmentObject var run: RunState
    @StateObject private var ui = UIModel.shared
    @StateObject private var theme = ThemeState.shared
    @StateObject private var gate = CardGate.shared
    @Environment(\.colorScheme) private var sysScheme
    @Environment(\.scenePhase) private var scene
    @State private var started = false

    static let WIDE_MIN: CGFloat = 700

    init() {
        #if DEBUG
        QASeed.installStore()
        #endif
    }

    private var dark: Bool { theme.mode == "dark" || (theme.mode != "light" && sysScheme == .dark) }

    var body: some View {
        let C = dark ? FaColors.darkSet : FaColors.lightSet
        GeometryReader { g in
            let forced = QASeed.forcedWidth
            let w = forced ?? g.size.width
            // 강제 폭이 화면보다 크면(세로 시뮬레이터에서 1366 가로 배치) 그 크기로 그린 뒤 화면에 맞게 줄여 보인다
            let scale = min(1, g.size.width / w)
            let h = forced != nil && scale < 1 ? (QASeed.forcedHeight ?? g.size.height / scale) : g.size.height
            ZStack {
                C.bg.ignoresSafeArea()
                // 창 하나 = 화면 + 겹쳐 뜨는 것 전부(강제 폭이면 그 틀 안에 같이 든다)
                ZStack {
                    C.bg
                    VStack(spacing: 0) {
                        RunBar()
                        if w >= RootView.WIDE_MIN { WideLayout(width: w) } else { NarrowLayout() }
                    }
                    EdgeGlowView()
                    VStack { Spacer(); SnackBarView(ui: ui) }.padding(.bottom, 110).animation(.easeOut(duration: 0.2), value: ui.snack?.id)
                    if ui.quickOpen { QuickAskCard().transition(.move(edge: .bottom).combined(with: .opacity)) }
                    if let r = ui.renaming { RenameDialog(initial: r.title, onDismiss: { ui.renaming = nil }) { ui.rename(r.id, $0) } }
                    if ui.purgeAsk { PurgeDialog(count: ui.rows.count, runs: ui.rows.reduce(0) { $0 + $1.turns }, onDismiss: { ui.purgeAsk = false }) { ui.purge(ui.rows.map(\.id)) } }
                    if let a = ui.bigImage { ImageViewer(a: a) { ui.bigImage = nil } }
                    if let c = run.choice { ChoiceCard(req: c).id(c.id) }
                    if let c = run.confirm { ConfirmCard(req: c).id(c.id) }
                }
                .frame(width: forced != nil ? w : nil, height: scale < 1 ? h : nil)
                .clipped()
                .scaleEffect(scale)
                .frame(width: forced != nil ? w * scale : nil, height: scale < 1 ? h * scale : nil)
                .overlay { if forced != nil { Rectangle().strokeBorder(C.accent, lineWidth: 1).allowsHitTesting(false) } }
                .overlay(alignment: .topTrailing) {
                    if let f = forced { Text("강제 폭 · \(Int(f))").font(.fa(10)).foregroundStyle(C.onAccent).padding(.horizontal, 6).padding(.vertical, 2).background(C.accent) }
                }
            }
            .animation(.easeOut(duration: 0.22), value: ui.quickOpen)
            .animation(.easeOut(duration: 0.2), value: run.busy)
        }
        .environment(\.fa, C)
        .preferredColorScheme(theme.mode == "system" ? nil : (dark ? .dark : .light))
        .background(shortcuts)
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("fa.quickask"))) { _ in openQuickFromOutside() }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("fa.openroom"))) { n in
            if let id = n.object as? String { ui.closeQuick(); ui.openRoom(id) }
        }
        .onChange(of: run.busy) { was, now in if was && !now { ui.onFinished() } else if now { ui.reload() } }
        .onChange(of: run.steps.count) { _, _ in if let r = ui.roomId, r == run.roomId, ui.turnsFor != r { ui.loadRoom(r) } }
        .onChange(of: run.lastResult) { _, r in if let r, !r.final.isEmpty { Speaker.shared.speak(r.final) } }
        .onChange(of: scene) { _, p in if p == .active { checkQuickRequest() } }
        .onAppear(perform: firstAppear)
        .task {
            // 「이어서」 칩 시한 — 5초마다
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 5_000_000_000); ui.tickChoice() }
        }
    }

    /// 하드웨어 키보드 — ⌘N 새 대화 · ⌘K 빠른 입력 · ⌘. 정지 · ⌘, 설정
    private var shortcuts: some View {
        Group {
            Button("새 대화") { ui.startNew() }.keyboardShortcut("n", modifiers: .command)
            Button("빠른 입력") { ui.quickOpen ? ui.closeQuick() : ui.openQuick() }.keyboardShortcut("k", modifiers: .command)
            Button("정지") { if run.busy { Speaker.shared.stop(); Agents.control.cancel() } else { Speaker.shared.stop() } }.keyboardShortcut(".", modifiers: .command)
            Button("설정") { ui.closeQuick(); ui.openSettings() }.keyboardShortcut(",", modifiers: .command)
        }.opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }

    private func firstAppear() {
        guard !started else { return }
        started = true
        ui.reload()
        #if DEBUG
        QASeed.applyLaunchState()
        #endif
        if !checkQuickRequest() && Prefs.autoListen && !ui.quickOpen {
            VoiceInput.shared.start(target: "home") { t, stt in if !t.isEmpty { ui.sendViaChoice(t, source: "voice", files: "home", stt: stt) } }
        }
    }

    /// 제어 센터 버튼(OpenQuickAskIntent)이 남긴 시각이 10초 안이면 빠른 입력 + (설정대로) 바로 듣기
    @discardableResult private func checkQuickRequest() -> Bool {
        let t = UserDefaults.standard.double(forKey: "quickAskRequestedAt")
        guard t > 0, Date().timeIntervalSince1970 - t < 10 else { return false }
        UserDefaults.standard.removeObject(forKey: "quickAskRequestedAt")
        if !ui.quickOpen { ui.openQuick(.ask, source: "control") }
        return true
    }

    private func openQuickFromOutside() {
        if checkQuickRequest() { return }
        if !ui.quickOpen { ui.openQuick(.ask, source: "popup") }
    }
}

/// 1단 — 홈 → 대화방·설정(뒤로 · 왼쪽 가장자리에서 밀면 뒤로)
private struct NarrowLayout: View {
    @ObservedObject var ui = UIModel.shared
    @Environment(\.fa) private var C
    var body: some View {
        ZStack {
            switch ui.screen {
            case "room":
                if let id = ui.roomId { RoomView(id: id, showBack: true).transition(.move(edge: .trailing)).backSwipe() }
                else { Color.clear.onAppear { ui.goHome() } }
            case "settings": SettingsView(showBack: true).transition(.move(edge: .trailing)).backSwipe()
            default:
                VStack(spacing: 0) { HomePane(); HomeComposer(primary: true) }.transition(.move(edge: .leading))
            }
        }.animation(.easeOut(duration: 0.22), value: ui.screen)
    }
}

private extension View {
    func backSwipe() -> some View {
        self.overlay(alignment: .leading) {
            Color.clear.frame(width: 18).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 20).onEnded { v in if v.translation.width > 80 { UIModel.shared.goHome() } })
        }
    }
}

/// 2단 — 왼쪽 = 홈(목록 + 칩 입력줄), 오른쪽 = 대화방(그 방 입력줄)·설정. 가운데 레일을 끌어 목록 폭을 바꾸고 놓으면 저장
private struct WideLayout: View {
    let width: CGFloat
    @ObservedObject var ui = UIModel.shared
    @Environment(\.fa) private var C
    @AppStorage("listW") private var listW: Double = 360
    @State private var dragStart: Double?
    private let railW: CGFloat = 14
    private let minW: CGFloat = 280

    var body: some View {
        let maxW = max(minW, width - railW - 320)
        let lw = min(max(CGFloat(listW), minW), maxW)
        HStack(spacing: 0) {
            VStack(spacing: 0) { HomePane(); HomeComposer(primary: false) }.frame(width: lw)
            // 가운데 레일
            VStack(spacing: 4) { ForEach(0..<5, id: \.self) { _ in Circle().fill(dragStart != nil ? C.accent : C.dim.opacity(0.5)).frame(width: 4, height: 4) } }
                .frame(width: railW).frame(maxHeight: .infinity).background(dragStart != nil ? C.accentTint : C.panel)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2)
                    .onChanged { v in
                        if dragStart == nil { dragStart = Double(lw) }
                        listW = min(max((dragStart ?? 360) + v.translation.width, Double(minW)), Double(maxW))
                    }
                    .onEnded { _ in dragStart = nil })
                .hoverEffect(.highlight)
                .accessibilityLabel("목록 폭 조절")
            ZStack {
                if ui.screen == "settings" { SettingsView(showBack: false) }
                else if let id = ui.roomId { RoomView(id: id, showBack: false) }
                else { C.bg }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear(perform: fill)
        .onChange(of: ui.roomId) { _, _ in fill() }
        .onChange(of: ui.screen) { _, _ in fill() }
    }

    /// 오른쪽 칸은 늘 무언가를 보인다 — 마지막으로 연 방(배치가 바뀌어도 선택 유지), 없으면 지금 이어 가는 방
    private func fill() {
        guard ui.screen != "settings" else { return }
        if let id = ui.roomId { if ui.screen == "home" { ui.openRoom(id) } } else { ui.openCurrentRoom() }
    }
}
