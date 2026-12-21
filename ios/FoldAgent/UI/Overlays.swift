import SwiftUI

// 안드로이드 Overlay.kt(상태 패널·확인 카드·선택 카드·사람 개입 줄)와 EdgeGlow.kt 를 앱 창 안으로 옮긴 것.
// 다른 앱 위엔 못 띄우므로 옆 창으로 두면 다른 앱 조작 중에도 보인다(설계 결정 3).

/// 확인·선택 카드의 답을 한 번만 보내는 문지기 — resolve 를 두 번 부르지 않는다(시간 초과와 누름이 겹쳐도)
@MainActor
final class CardGate: ObservableObject {
    static let shared = CardGate()
    private var answered = Set<UUID>()
    /// 「✎ 직접 답하기」를 누른 선택 카드 — 시한 막대를 멈추고 선택지를 접는다
    @Published var replyingTo: UUID?
    @Published var replyStarted: Date?

    func confirm(_ r: ConfirmRequest, _ ok: Bool) {
        guard !answered.contains(r.id) else { return }
        answered.insert(r.id)
        r.resolve(ok)
        if RunState.shared.confirm?.id == r.id { RunState.shared.confirm = nil }
    }
    func choose(_ r: ChoiceRequest, _ a: ChoiceAnswer) {
        guard !answered.contains(r.id) else { return }
        answered.insert(r.id)
        if replyingTo == r.id { replyingTo = nil; replyStarted = nil; if UIModel.shared.quickOpen { UIModel.shared.closeQuick() } }
        r.resolve(a)
        if RunState.shared.choice?.id == r.id { RunState.shared.choice = nil }
    }
    func startReply(_ r: ChoiceRequest) {
        replyingTo = r.id; replyStarted = Date()
        // Agent 가 시한을 60초로 늘리고 RunState.choice.deadline 을 고친다(안드로이드 REPLY_WAIT)
        r.extendForReply?()
        UIModel.shared.openQuick(.reply(r.question))
    }
    /// 답하기 창에서 글이 왔다
    func reply(_ text: String) {
        guard let c = RunState.shared.choice, c.id == replyingTo else { return }
        choose(c, .reply(text))
    }
    /// 답하기 창을 그냥 닫음 = 추천안
    func replyClosed() {
        guard let c = RunState.shared.choice, c.id == replyingTo else { return }
        choose(c, .timeout)
    }
}

// MARK: - 진행 줄(상태 패널 자리)

/// 실행 중 앱 안 상단 한 줄 — 숨쉬는 점 · 상태 문장 · 단계 수·경과 · ✍️ 긴 글 · ✋ 내가 할게 · ■ 정지.
/// 사용자 차례(paused)면 💬 말하기 · ▶ 이어서. 버튼이 아닌 곳을 누르면 그 작업의 대화방
struct RunBar: View {
    @EnvironmentObject var run: RunState
    @ObservedObject var ui = UIModel.shared
    @Environment(\.fa) private var C
    var body: some View {
        if run.busy {
            let paused = run.phase == .paused
            let asking = run.confirm != nil || run.choice != nil
            VStack(spacing: 6) {
                HStack(spacing: 10) {
                    if asking { Circle().fill(C.glowWait).frame(width: 8, height: 8) }
                    else if paused { Circle().fill(C.stop).frame(width: 8, height: 8) }
                    else { BreathingDot(color: C.glow) }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(paused ? "⏸ 사용자 차례 — 직접 조작하거나 💬 말해 주세요. 끝나면 ▶ 이어서" : RunText.line(run))
                            .font(.fa(14)).foregroundStyle(C.ovText).lineLimit(2)
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Text(metaLine).font(.fa(11)).foregroundStyle(C.ovDim).monospacedDigit().lineLimit(1)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    // 대화방 열기 탭은 상태 문장에만 — 줄 전체에 걸면 아래 «▶ 이어서»·«💬 말하기» 탭을 가로챈다(2026-11-08 실기)
                    .contentShape(Rectangle())
                    .onTapGesture { if !asking, let r = run.roomId { ui.openRoom(r) } }
                    if !paused && !asking { pill("✋ 내가 할게", stroke: nil) { _ = Agents.control.pause() } }
                    pill(asking && run.choice != nil ? "■ 그만" : asking ? "■ 거부" : "■ 정지", stroke: C.glow) { stop() }
                }
                if paused {
                    Split(ratio: 1 / 1.3, height: 48) {
                        wide("💬 말하기", accent: false) { ui.openQuick(.note) }
                    } right: {
                        wide("▶ 이어서", accent: true) { Agents.control.resume(note: nil) }
                    }
                }
            }
            .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: FaR.panel).fill(C.ovBg))
            .overlay(RoundedRectangle(cornerRadius: FaR.panel).strokeBorder(C.ovLine, lineWidth: 1))
            .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 2)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private var metaLine: String {
        var p: [String] = []
        if run.steps.count > 0 { p.append("\(run.steps.count)단계") }
        if let s = run.startedAt { p.append(Fmt.dur(Date().timeIntervalSince(s))) }
        if let n = run.longWriting { p.append("✍️ 긴 글 \(n)자") }
        if let a = run.targetApp { p.append(a) }
        return p.joined(separator: " · ")
    }

    private func stop() {
        Speaker.shared.stop()
        if let c = run.choice { CardGate.shared.choose(c, .stop); return }
        if let c = run.confirm { CardGate.shared.confirm(c, false) }
        Agents.control.cancel()
    }

    private func pill(_ t: String, stroke: Color?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t).font(.fa(13, true)).foregroundStyle(C.ovText).lineLimit(1)
                .padding(.horizontal, 14).frame(height: 36)
                .background(Capsule().fill(stroke == nil ? C.ovBtn : .clear))
                .overlay(Capsule().strokeBorder(stroke ?? .clear, lineWidth: 1))
                .frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).hoverEffect(.highlight)
    }
    private func wide(_ t: String, accent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t).font(.fa(13, true)).foregroundStyle(accent ? C.ovAccent : C.ovText)
                .frame(maxWidth: .infinity).frame(height: 48)
                .background(RoundedRectangle(cornerRadius: 12).fill(accent ? .clear : C.ovBtn))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(accent ? C.ovAccent : .clear, lineWidth: 1))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

// MARK: - 확인 카드

/// 확인 카드 — 제목 · 질문 전문(스크롤) · 남은 시간 막대 · [취소](넓게, 중립) [실행](테두리만, 기본 포커스 아님).
/// resolve 는 한 번만, 시간이 끝나면 false(90초 무응답 = 거부). 판정 정본은 Agent 갈래 — 여기 카운트다운도 같은 마감을 쓴다
struct ConfirmCard: View {
    let req: ConfirmRequest
    @Environment(\.fa) private var C
    @State private var total: TimeInterval = 90
    var body: some View {
        CardShell {
            HStack(spacing: 10) {
                Circle().fill(C.glowWait).frame(width: 8, height: 8)
                Text(req.title.isEmpty ? "확인이 필요해요" : req.title).font(.fa(15, true)).foregroundStyle(C.ovText)
            }
            ScrollView {
                Text(req.question).font(.fa(14)).foregroundStyle(C.ovText).lineSpacing(4).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 340).fixedSize(horizontal: false, vertical: true)
            TimerBar(deadline: req.deadline, total: total) { s in s >= 120 ? "\(s / 60)분 뒤 자동으로 취소해요" : s > 0 ? "\(s)초 뒤 자동으로 취소해요" : "곧 자동 취소" }
            // 취소가 넓고(1.5) 중립 면, 실행은 강조색 테두리만 — 빠른 탭 오조작이 잦아 거부 쪽을 기본값처럼 보이게
            Split(ratio: 1.5, height: 48) {
                CardButton(label: "취소", accent: false) { CardGate.shared.confirm(req, false) }.keyboardShortcut(.cancelAction)
            } right: {
                CardButton(label: "실행", accent: true) { CardGate.shared.confirm(req, true) }
            }
        }
        .onAppear { total = max(1, req.deadline.timeIntervalSinceNow) }
        .task(id: req.id) {
            // 시간 초과 판정은 루프가 한다. 마감 2초 뒤에도 카드가 남아 있을 때만 화면이 거부로 닫는 보조 장치
            let left = req.deadline.timeIntervalSinceNow + 2
            if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1e9)) }
            if !Task.isCancelled, RunState.shared.confirm?.id == req.id { CardGate.shared.confirm(req, false) }
        }
    }
}

// MARK: - 선택 카드(방법 고르기)

/// 선택 카드 — 질문 · 선택지(라벨 굵게 + 설명, ★추천 강조) · ✎ 직접 답하기 · 남은 시간 · 그만. 시한이 지나면 추천안(.timeout)
struct ChoiceCard: View {
    let req: ChoiceRequest
    @ObservedObject var gate = CardGate.shared
    @Environment(\.fa) private var C
    @State private var total: TimeInterval = 10
    private var replying: Bool { gate.replyingTo == req.id }
    var body: some View {
        CardShell {
            HStack(spacing: 10) {
                Circle().fill(C.glowWait).frame(width: 8, height: 8)
                Text("어떻게 할까요").font(.fa(15, true)).foregroundStyle(C.ovText)
            }
            Text(req.question).font(.fa(14)).foregroundStyle(C.ovText).lineSpacing(4).lineLimit(3)
            if !replying {
                VStack(spacing: 6) {
                    ForEach(Array(req.options.enumerated()), id: \.offset) { i, o in
                        option(o.title, o.detail, rec: i == req.recommended) { CardGate.shared.choose(req, .pick(i)) }
                    }
                    option("✎ 직접 답하기", "말하거나 써서 답해요", rec: false) { CardGate.shared.startReply(req) }
                }
                TimerBar(deadline: req.deadline, total: total) { s in s > 0 ? "\(s)초 뒤 추천안으로 진행해요" : "곧 추천안으로" }
            } else {
                Text("✎ 직접 답을 기다려요 · 창을 닫으면 추천안으로").font(.fa(11)).foregroundStyle(C.ovDim)
            }
            CardButton(label: "그만", accent: false) { CardGate.shared.choose(req, .stop) }.frame(maxWidth: .infinity)
        }
        .onAppear { total = max(1, req.deadline.timeIntervalSinceNow) }
        .task(id: "\(req.id)-\(replying)-\(req.deadline.timeIntervalSince1970)") {
            // 시간 초과는 루프가 처리한다(직접 답하기 땐 extendForReply 로 Agent 가 마감을 60초로 고친다).
            // 마감 2초 뒤에도 카드가 남아 있을 때만 화면이 추천안으로 닫는 보조 장치. 늘리는 훅이 없으면 답하기 시작부터 60초
            let end = replying && req.extendForReply == nil ? (gate.replyStarted ?? Date()).addingTimeInterval(60) : req.deadline
            let left = end.timeIntervalSinceNow + 2
            if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1e9)) }
            if !Task.isCancelled, RunState.shared.choice?.id == req.id { CardGate.shared.choose(req, .timeout) }
        }
    }

    private func option(_ label: String, _ detail: String, rec: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(rec ? "\(label)  ★추천" : label).font(.fa(14, true)).foregroundStyle(rec ? C.ovAccent : C.ovText).lineLimit(2)
                if !detail.isEmpty { Text(detail).font(.fa(12)).foregroundStyle(C.ovDim).lineLimit(2) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 8).frame(minHeight: 48)
            .background(RoundedRectangle(cornerRadius: 12).fill(C.ovBtn))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(rec ? C.ovAccent : .clear, lineWidth: 1))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).hoverEffect(.highlight)
    }
}

/// 카드 틀 — 뒤를 어둡게 덮고(뒤 탭은 막는다 — 카드의 답이 먼저) 가운데 위에 패널
private struct CardShell<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.fa) private var C
    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.35).ignoresSafeArea().contentShape(Rectangle()).onTapGesture {}
            VStack(alignment: .leading, spacing: 10) { content() }
                .padding(.horizontal, 18).padding(.vertical, 16)
                .background(RoundedRectangle(cornerRadius: FaR.panel).fill(C.ovBg))
                .overlay(RoundedRectangle(cornerRadius: FaR.panel).strokeBorder(C.ovLine, lineWidth: 1))
                .shadow(color: .black.opacity(0.3), radius: 18, y: 6)
                .frame(maxWidth: 560)
                .padding(.horizontal, 16).padding(.top, 60)
        }
        .transition(.opacity)
    }
}

private struct CardButton: View {
    let label: String; let accent: Bool; let action: () -> Void
    @Environment(\.fa) private var C
    var body: some View {
        Button(action: action) {
            Text(label).font(.fa(14, true)).foregroundStyle(accent ? C.ovAccent : C.ovText)
                .frame(maxWidth: .infinity).frame(height: 48)
                .background(RoundedRectangle(cornerRadius: 12).fill(accent ? .clear : C.ovBtn))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(accent ? C.ovAccent : .clear, lineWidth: 1))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).hoverEffect(.highlight)
    }
}

/// 남은 시간 막대 — 호박색이 오른쪽에서 줄어든다
private struct TimerBar: View {
    let deadline: Date; let total: TimeInterval; let label: (Int) -> String
    @Environment(\.fa) private var C
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            let left = max(0, deadline.timeIntervalSince(ctx.date))
            VStack(alignment: .leading, spacing: 6) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.gray.opacity(0.3))
                        Capsule().fill(C.glowWait).frame(width: g.size.width * min(1, left / max(total, 1)))
                    }
                }.frame(height: 3)
                Text(label(Int(left.rounded(.up)))).font(.fa(11)).foregroundStyle(C.ovDim).monospacedDigit()
            }
        }
    }
}

// MARK: - 테두리 빛

/// 창 안 테두리 빛 — 작업 중 붉은 숨쉬기(3.6초), 확인 대기 호박색 고정, 동작 줄이기면 고정(α0.6). 터치는 받지 않는다.
/// 네 변 선형 그라데이션 + 네 모서리 원형 그라데이션(안드로이드 GlowView 와 같은 멈춤점 0 · 0.4 · 1)
struct EdgeGlowView: View {
    @EnvironmentObject var run: RunState
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var breathe = false
    @State private var shown = false
    var body: some View {
        let waiting = run.confirm != nil || run.choice != nil
        let thinking = run.phase == .thinking || run.phase == .paused
        let color = waiting ? Color(argb: FaPal.dark.glowWait) : Color(argb: FaPal.dark.glow)
        let (lo, hi): (Double, Double) = thinking ? (0.20, 0.45) : (0.25, 0.90)
        let alpha: Double = waiting ? 0.55 : reduce ? 0.6 : (breathe ? hi : lo)
        GeometryReader { g in
            GlowShape(color: color, t: min(g.size.width, g.size.height) < 600 ? 22 : 28).opacity(alpha)
        }
        .ignoresSafeArea()
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { sync() }
        .onChange(of: run.busy) { _, _ in sync() }
        .onChange(of: waiting) { _, _ in sync() }
    }

    private func sync() {
        withAnimation(.easeOut(duration: run.busy ? 0.3 : 0.45)) { shown = run.busy }
        breathe = false
        guard run.busy, !reduce else { return }
        withAnimation(.timingCurve(0.4, 0, 0.2, 1, duration: GLOW_PERIOD / 2).repeatForever(autoreverses: true)) { breathe = true }
    }
}

private struct GlowShape: View {
    let color: Color; let t: CGFloat
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let r = max(t, 24)            // 창 모서리 반경(iPad 창 ≈ 18~24pt) — 두께보다 작으면 빛 안쪽 끝이 중심을 넘는다
            let a = 0.55 * 0.8            // 세기 0.8(안드로이드 기본 «중»)
            let stops: [Gradient.Stop] = [.init(color: color.opacity(a), location: 0), .init(color: color.opacity(a * 0.35), location: 0.4),
                                          .init(color: color.opacity(0), location: 1)]
            let g = Gradient(stops: stops)
            ctx.fill(Path(CGRect(x: r, y: 0, width: w - 2 * r, height: t)), with: .linearGradient(g, startPoint: .zero, endPoint: CGPoint(x: 0, y: t)))
            ctx.fill(Path(CGRect(x: r, y: h - t, width: w - 2 * r, height: t)), with: .linearGradient(g, startPoint: CGPoint(x: 0, y: h), endPoint: CGPoint(x: 0, y: h - t)))
            ctx.fill(Path(CGRect(x: 0, y: r, width: t, height: h - 2 * r)), with: .linearGradient(g, startPoint: .zero, endPoint: CGPoint(x: t, y: 0)))
            ctx.fill(Path(CGRect(x: w - t, y: r, width: t, height: h - 2 * r)), with: .linearGradient(g, startPoint: CGPoint(x: w, y: 0), endPoint: CGPoint(x: w - t, y: 0)))
            // 모서리: 중심 쪽(R−t)에서 0 → 호(R)에서 가장자리 색
            let s = (r - t) / r
            let cg = Gradient(stops: [.init(color: color.opacity(0), location: s), .init(color: color.opacity(a * 0.35), location: s + (1 - s) * 0.6),
                                      .init(color: color.opacity(a), location: 1)])
            let corners = [(CGPoint(x: r, y: r), CGRect(x: 0, y: 0, width: r, height: r)),
                           (CGPoint(x: w - r, y: r), CGRect(x: w - r, y: 0, width: r, height: r)),
                           (CGPoint(x: r, y: h - r), CGRect(x: 0, y: h - r, width: r, height: r)),
                           (CGPoint(x: w - r, y: h - r), CGRect(x: w - r, y: h - r, width: r, height: r))]
            for (c, rect) in corners {
                ctx.fill(Path(rect), with: .radialGradient(cg, center: c, startRadius: 0, endRadius: r))
            }
        }
    }
}

/// 두 버튼을 정해진 비율(왼쪽:오른쪽 = ratio:1)로 나눈다 — 안드로이드 LinearLayout weight 자리
struct Split<L: View, R: View>: View {
    let ratio: CGFloat; let height: CGFloat
    @ViewBuilder let left: () -> L
    @ViewBuilder let right: () -> R
    var body: some View {
        GeometryReader { g in
            let w = g.size.width - 8
            HStack(spacing: 8) {
                left().frame(width: w * ratio / (ratio + 1))
                right().frame(width: w / (ratio + 1))
            }
        }.frame(height: height)
    }
}
