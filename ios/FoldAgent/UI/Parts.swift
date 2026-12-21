import SwiftUI

// 작은 부품 — 안드로이드 ui/Parts.kt 의 Chip·IconBtn·Pill·TextBtn·StopBtn·HandBtn·BreathingDot·Mark 를 같은 치수로 옮겼다.

struct FaChip: View {
    let label: String
    var on = false
    var h: CGFloat = 34
    let action: () -> Void
    @Environment(\.fa) private var C
    var body: some View {
        Button(action: action) {
            Text(label).font(.fa(13, on)).foregroundStyle(on ? C.accentText : C.text).lineLimit(1)
                .padding(.horizontal, 14).frame(height: h)
                .background(Capsule().fill(on ? C.accentTint : C.panel))
                .overlay(Capsule().strokeBorder(on ? C.accent : C.border, lineWidth: 1))
                .contentShape(Capsule())
        }.buttonStyle(.plain).hoverEffect(.highlight)
    }
}

/// 둥근 사각 아이콘 버튼 — 최소 44pt 터치
struct IconBtn: View {
    let icon: String
    let desc: String
    var size: CGFloat = 44
    var enabled = true
    var tint: Color? = nil
    let action: () -> Void
    @Environment(\.fa) private var C
    var body: some View {
        Button(action: action) {
            IcView(name: icon, color: tint ?? C.text, size: 20).frame(width: size, height: size).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.35)
            .accessibilityLabel(desc).hoverEffect(.highlight)
    }
}

/// 작은 알약(상태·턴 수)
struct Pill: View {
    let text: String; let fg: Color; let bg: Color
    var body: some View {
        Text(text).font(.fa(11, true)).foregroundStyle(fg).lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: FaR.tag).fill(bg))
    }
}

/// 글자 버튼(알약 테두리)
struct TextBtn: View {
    let label: String
    var color: Color? = nil
    var border: Color? = nil
    var fill: Color = .clear
    var enabled = true
    var expand = false
    let action: () -> Void
    @Environment(\.fa) private var C
    var body: some View {
        Button(action: action) {
            Text(label).font(.fa(14, true)).foregroundStyle(color ?? C.text).lineLimit(1)
                .padding(.horizontal, 18).frame(minHeight: 44).frame(maxWidth: expand ? .infinity : nil)
                .background(Capsule().fill(fill))
                .overlay(Capsule().strokeBorder(border ?? C.border, lineWidth: 1))
                .contentShape(Capsule())
        }.buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.4).hoverEffect(.highlight)
    }
}

/// 원형 정지(■) — 진행 줄·상태 카드·대화방 진행 턴이 같은 cancel() 을 부른다(정지는 어디서든 닿아야 한다)
struct StopBtn: View {
    var size: CGFloat = 40
    let action: () -> Void
    @Environment(\.fa) private var C
    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(C.panel)
                Circle().strokeBorder(C.accent, lineWidth: 1.5)
                RoundedRectangle(cornerRadius: 2).fill(C.accent).frame(width: size * 0.32, height: size * 0.32)
            }.frame(width: size, height: size).contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel("정지").hoverEffect(.lift)
    }
}

/// 사람 개입 — 작업 중이면 ✋(넘겨받기), 사용자 차례면 ▶(이어서). 확인·선택 카드 중엔 안 보인다
struct HandBtn: View {
    var size: CGFloat = 40
    @EnvironmentObject var run: RunState
    @Environment(\.fa) private var C
    var body: some View {
        let paused = run.phase == .paused
        if run.busy && run.confirm == nil && run.choice == nil {
            Button {
                if paused { Agents.control.resume(note: nil) } else { _ = Agents.control.pause() }
            } label: {
                ZStack {
                    Circle().fill(paused ? C.accent : C.panel)
                    Circle().strokeBorder(paused ? C.accent : C.border, lineWidth: 1.5)
                    Text(paused ? "▶" : "✋").font(.system(size: size * 0.4)).foregroundStyle(paused ? C.onAccent : C.text)
                }.frame(width: size, height: size).contentShape(Circle())
            }.buttonStyle(.plain).accessibilityLabel(paused ? "이어서" : "내가 할게").hoverEffect(.lift)
        }
    }
}

/// 숨쉬는 점 — 테두리 빛과 같은 주기(3.6초, 반주기 이징 0.4,0,0.2,1). 동작 줄이기면 고정
struct BreathingDot: View {
    let color: Color
    var d: CGFloat = 8
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var on = false
    var body: some View {
        Circle().fill(color).frame(width: d, height: d)
            .opacity(reduce ? 1 : (on ? 1 : 0.25))
            .onAppear {
                guard !reduce else { return }
                withAnimation(.timingCurve(0.4, 0, 0.2, 1, duration: GLOW_PERIOD / 2).repeatForever(autoreverses: true)) { on = true }
            }
    }
}

/// 원형 표식(에이전트 얼굴) — 앱 아이콘과 같은 그림. 안드로이드 ic_launcher_background/foreground 벡터를 그대로 옮겨 그린다.
/// 108 격자 중 가운데 72 가 보이는 영역이라 18..90 을 그리고 둥근 사각(0.3)으로 자른다
struct Mark: View {
    var d: CGFloat = 22
    var body: some View {
        MarkCanvas().frame(width: d, height: d).clipShape(RoundedRectangle(cornerRadius: d * 0.3, style: .continuous))
    }
}

struct MarkCanvas: View {
    var body: some View {
        Canvas { ctx, size in
            let s = size.width / 72
            ctx.scaleBy(x: s, y: s); ctx.translateBy(x: -18, y: -18)
            let full = Path(CGRect(x: 0, y: 0, width: 108, height: 108))
            ctx.fill(full, with: .color(Color(argb: 0xFF0B0E12)))
            ctx.fill(full, with: .radialGradient(Gradient(stops: [
                .init(color: Color(argb: 0x6BF27D6B), location: 0), .init(color: Color(argb: 0x1FF27D6B), location: 0.55),
                .init(color: Color(argb: 0x00F27D6B), location: 1)]), center: CGPoint(x: 54, y: 54), startRadius: 0, endRadius: 46))
            // 전경: 54,54 기준 0.74 배
            ctx.translateBy(x: 54, y: 54); ctx.scaleBy(x: 0.74, y: 0.74); ctx.translateBy(x: -54, y: -54)
            let g = GraphicsContext.Shading.linearGradient(Gradient(colors: [Color(argb: 0xFFFFB38A), Color(argb: 0xFFE5484D)]),
                                                           startPoint: CGPoint(x: 30, y: 24), endPoint: CGPoint(x: 80, y: 84))
            let style = StrokeStyle(lineWidth: 6.2, lineCap: .round, lineJoin: .round)
            var big = Path(); big.addArc(center: CGPoint(x: 54, y: 56), radius: 23, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
            var small = Path(); small.addArc(center: CGPoint(x: 54, y: 56), radius: 12, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
            ctx.stroke(big, with: g, style: style)
            ctx.stroke(small, with: g, style: style)
            var star = Path()
            star.move(to: CGPoint(x: 54, y: 24))
            star.addCurve(to: CGPoint(x: 71, y: 41), control1: CGPoint(x: 55.6, y: 36.5), control2: CGPoint(x: 58.5, y: 39.4))
            star.addCurve(to: CGPoint(x: 54, y: 58), control1: CGPoint(x: 58.5, y: 42.6), control2: CGPoint(x: 55.6, y: 45.5))
            star.addCurve(to: CGPoint(x: 37, y: 41), control1: CGPoint(x: 52.4, y: 45.5), control2: CGPoint(x: 49.5, y: 42.6))
            star.addCurve(to: CGPoint(x: 54, y: 24), control1: CGPoint(x: 49.5, y: 39.4), control2: CGPoint(x: 52.4, y: 36.5))
            star.closeSubpath()
            ctx.fill(star, with: g)
        }
    }
}

/// 설정 묶음 제목
struct SectionHead: View {
    let t: String
    @Environment(\.fa) private var C
    var body: some View { Text(t).font(.fa(12, true)).foregroundStyle(C.dim).padding(.top, 18).padding(.bottom, 6).frame(maxWidth: .infinity, alignment: .leading) }
}

/// 세 칸 중 하나 고르기(테마)
struct Segmented: View {
    let options: [(String, String)]
    let value: String
    let onPick: (String) -> Void
    @Environment(\.fa) private var C
    var body: some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.0) { k, label in
                let on = k == value
                Button { onPick(k) } label: {
                    Text(label).font(.fa(13, on)).foregroundStyle(on ? C.text : C.dim)
                        .frame(width: 72).frame(minHeight: 40)
                        .background(RoundedRectangle(cornerRadius: 8).fill(on ? C.raised : .clear))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(on ? C.border : .clear, lineWidth: 1))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }.padding(3).background(RoundedRectangle(cornerRadius: FaR.small).fill(C.panel2))
    }
}

/// 한 줄 켜고 끄기(글자 + 오른쪽 스위치 모양)
struct ToggleRow: View {
    let label: String
    var sub = ""
    let on: Bool
    let onChange: (Bool) -> Void
    @Environment(\.fa) private var C
    var body: some View {
        Button { onChange(!on) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(.fa(15)).foregroundStyle(C.text)
                    if !sub.isEmpty { Text(sub).font(.fa(12)).foregroundStyle(C.dim).multilineTextAlignment(.leading) }
                }
                Spacer(minLength: 12)
                ZStack(alignment: on ? .trailing : .leading) {
                    Capsule().fill(on ? C.accent : C.panel2).overlay(Capsule().strokeBorder(on ? C.accent : C.border, lineWidth: 1))
                    Circle().fill(on ? C.onAccent : C.dim).frame(width: 20, height: 20).padding(3)
                }.frame(width: 44, height: 26)
            }.frame(minHeight: 52).padding(.vertical, 6).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// 아래 알림 줄(실행 취소 5초)
struct SnackBarView: View {
    @ObservedObject var ui: UIModel
    @Environment(\.fa) private var C
    var body: some View {
        if let s = ui.snack {
            HStack(spacing: 0) {
                Text(s.text).font(.fa(14)).foregroundStyle(C.text).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                if let a = s.action {
                    Button { ui.snack = nil; s.onAction?() } label: {
                        Text(a).font(.fa(14, true)).foregroundStyle(C.accentText).padding(.horizontal, 12).frame(minHeight: 44)
                    }.buttonStyle(.plain)
                }
            }
            .padding(.leading, 16).padding(.trailing, 6).frame(minHeight: 48)
            .background(RoundedRectangle(cornerRadius: FaR.card).fill(C.raised))
            .overlay(RoundedRectangle(cornerRadius: FaR.card).strokeBorder(C.border, lineWidth: 1))
            .frame(maxWidth: 520).padding(12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// 대화상자 틀 — 시스템 alert 대신 앱 안에 그린다(확인 카드가 늘 그 위에 뜨게)
struct FaDialog<Content: View>: View {
    let title: String
    let onDismiss: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.fa) private var C
    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea().onTapGesture(perform: onDismiss)
            VStack(alignment: .leading, spacing: 14) {
                Text(title).font(.fa(17, true)).foregroundStyle(C.text)
                content()
            }
            .padding(20).frame(maxWidth: 420)
            .background(RoundedRectangle(cornerRadius: FaR.panel).fill(C.raised))
            .overlay(RoundedRectangle(cornerRadius: FaR.panel).strokeBorder(C.border, lineWidth: 1))
            .padding(24)
        }
    }
}

struct RenameDialog: View {
    let initial: String
    let onDismiss: () -> Void
    let onSave: (String) -> Void
    @State private var v = ""
    @FocusState private var focus: Bool
    @Environment(\.fa) private var C
    var body: some View {
        FaDialog(title: "이름 바꾸기", onDismiss: onDismiss) {
            TextField("", text: $v).font(.fa(16)).foregroundStyle(C.text).tint(C.accent).focused($focus)
                .padding(14).background(RoundedRectangle(cornerRadius: FaR.small).fill(C.panel2))
                .onChange(of: v) { _, n in if n.count > 60 { v = String(n.prefix(60)) } }
                .onSubmit { if !v.trimmingCharacters(in: .whitespaces).isEmpty { onSave(v); onDismiss() } }
            HStack(spacing: 8) {
                Spacer()
                TextBtn(label: "취소", action: onDismiss)
                TextBtn(label: "저장", color: C.onAccent, border: C.accent, fill: C.accent, enabled: !v.trimmingCharacters(in: .whitespaces).isEmpty) { onSave(v); onDismiss() }
            }
        }.onAppear { v = initial; focus = true }
    }
}

/// 휴지통 비우기 확인 — 되돌릴 수 없으니 개수를 보이고, 「영구 삭제」는 붉은 글자 버튼(채우지 않음)·기본 포커스 없음
struct PurgeDialog: View {
    let count: Int; let runs: Int
    let onDismiss: () -> Void
    let onPurge: () -> Void
    @Environment(\.fa) private var C
    var body: some View {
        FaDialog(title: "휴지통 비우기", onDismiss: onDismiss) {
            Text("\(count)개 대화와 실행 기록 \(runs)개를 영구 삭제합니다. 되돌릴 수 없어요.").font(.fa(14)).foregroundStyle(C.text).lineSpacing(4)
            HStack(spacing: 8) {
                Spacer()
                TextBtn(label: "취소", action: onDismiss)
                TextBtn(label: "영구 삭제", color: C.accentText, border: .clear) { onPurge(); onDismiss() }
            }
        }
    }
}
