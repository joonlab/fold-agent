import SwiftUI
import QuickLook

/// 대화방 — 세션 하나. 요청은 오른쪽 말풍선, 단계는 한 줄 묶음(펼치기), 확인 기록은 점선 칩, 결과는 왼쪽 카드.
/// 진행 중이면 RunState.steps 가 실시간으로 붙고 끝에 ■ 정지(안드로이드 ui/Room.kt)
struct RoomView: View {
    let id: String
    var showBack: Bool
    var tight = false
    @EnvironmentObject var run: RunState
    @ObservedObject var ui = UIModel.shared
    @Environment(\.fa) private var C
    @State private var pos: String?
    @State private var preview: URL?

    private var turns: [TurnCard] { ui.turnsFor == id ? (ui.turns ?? []) : [] }
    private var sum: RecordSummary? { ui.rows.first { $0.id == id } }
    private var live: Bool { ui.isRunning(id) }
    private var title: String {
        if let t = sum?.title, !t.isEmpty { return t }
        if let r = turns.first?.request { return String(r.prefix(24)) }
        if live && !run.request.isEmpty { return String(run.request.prefix(24)) }
        return "새 대화"
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(C.panel2).frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if turns.isEmpty && !live {
                            Text(ui.turnsFor == id ? "무엇을 할까요? 아래에 말하거나 입력하세요.\n이 대화에 이어서 기억해요." : "불러오는 중…")
                                .font(.fa(13)).foregroundStyle(C.dim).lineSpacing(5).padding(.vertical, 32).id("empty")
                        }
                        ForEach(Array(turns.enumerated()), id: \.element.run) { i, t in
                            let k = "\(i)-\(t.run)"
                            RequestBubble(text: t.request, source: t.source, t: t.t, files: t.userFiles).id("q-\(k)")
                            if !t.steps.isEmpty {
                                StepsGroup(tools: t.steps.map(\.tool), lines: t.steps.map { "\(Fmt.tool($0.tool)) · \($0.summary)" },
                                           expanded: ui.openSteps.contains(k)) { if ui.openSteps.contains(k) { ui.openSteps.remove(k) } else { ui.openSteps.insert(k) } }
                                    .id("s-\(k)")
                            }
                            if !t.confirms.isEmpty {
                                VStack(alignment: .leading, spacing: 4) { ForEach(t.confirms, id: \.self) { ConfirmChip(c: $0) } }.id("c-\(k)")
                            }
                            ResultCard(t: t).id("r-\(k)")
                            if !t.attachments.isEmpty { AttachList(list: t.attachments, preview: $preview).id("a-\(k)") }
                        }
                        if live {
                            if !run.request.isEmpty { RequestBubble(text: run.request, source: "", t: run.startedAt, files: ui.liveFiles).id("live-q") }
                            if !run.steps.isEmpty {
                                StepsGroup(tools: run.steps.map(\.tool), lines: run.steps.map { "\(Fmt.tool($0.tool)) · \($0.summary)" }, expanded: true) {}
                                    .id("live-s")
                            }
                            LiveRow().id("live-now")
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, tight ? 8 : 14).padding(.vertical, 12)
                }
                .scrollPosition(id: $pos, anchor: .top)
                .onChange(of: pos) { _, p in if let p { ui.roomAnchor[id] = p } }
                .onChange(of: sig) { _, _ in autoScroll(proxy) }
                .onAppear {
                    // 열면 맨 아래. 배치가 바뀌어 다시 그려져도(같은 내용이면) 다시 내리지 않는다 — 읽던 자리 유지
                    if ui.autoScrolled[id] == sig, let a = ui.roomAnchor[id] { DispatchQueue.main.async { proxy.scrollTo(a, anchor: .top) } }
                    else { autoScroll(proxy) }
                }
            }
            Composer(line: "room", hint: "이어서 시키기…", enabled: !run.busy,
                     disabledWhy: run.busy ? "작업 중 — 끝나거나 정지한 뒤에 보낼 수 있어요" : "",
                     text: $ui.roomDraft, hPad: tight ? 8 : 12) { t, src, stt in ui.sendToRoom(id, t, source: src, stt: stt) }
        }
        .background(C.bg)
        .quickLookPreview($preview)
    }

    private var sig: String { "\(turns.count)/\(run.steps.count)/\(live)/\(turns.last?.run ?? "")/\(ui.turnsFor ?? "")" }

    private func autoScroll(_ proxy: ScrollViewProxy) {
        guard ui.autoScrolled[id] != sig, ui.turnsFor == id || live else { return }
        ui.autoScrolled[id] = sig
        DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    // ── 머리: 뒤로 · 제목 2줄(탭 = 이름 바꾸기) · 메타 · ⋯
    private var header: some View {
        HStack(spacing: 0) {
            if showBack { IconBtn(icon: "back", desc: "뒤로") { ui.goHome() } }
            Button { if !turns.isEmpty { ui.renaming = (id, title) } } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.fa(16, true)).foregroundStyle(C.text).lineLimit(2).multilineTextAlignment(.leading)
                    if !meta.isEmpty { Text(meta).font(.fa(12)).foregroundStyle(C.dim).lineLimit(1) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint("이름 바꾸기")
            Menu {
                Button { ui.renaming = (id, title) } label: { Label("이름 바꾸기", systemImage: "pencil") }
                let pinned = sum?.pinned == true
                Button { ui.pin(id, !pinned) } label: { Label(pinned ? "고정 풀기" : "고정", systemImage: "pin") }
                let archived = sum?.archived == true
                Button { ui.archive(id, !archived) } label: { Label(archived ? "보관 풀기" : "보관", systemImage: "archivebox") }.disabled(live)
                Button(role: .destructive) { ui.trash(id) } label: { Label("휴지통으로", systemImage: "trash") }.disabled(live)
            } label: {
                IcView(name: "more", color: C.text, size: 20).frame(width: 44, height: 44).contentShape(Rectangle())
            }.disabled(turns.isEmpty).opacity(turns.isEmpty ? 0.35 : 1).accessibilityLabel("메뉴")
        }
        .padding(.leading, showBack ? 2 : 16).padding(.trailing, 4).padding(.vertical, 6).frame(minHeight: 60)
    }

    private var meta: String {
        var p: [String] = []
        if let f = turns.first {
            p.append(Fmt.whenLong(f.t))
            let s = Fmt.source(f.source); if !s.isEmpty { p.append(s) }
            p.append("\(turns.count)턴")
            let ms = turns.reduce(0) { $0 + $1.ms }; if ms > 0 { p.append(Fmt.durMs(ms)) }
        }
        if id == ui.currentId { p.append("이어 가는 중") }
        return p.joined(separator: " · ")
    }
}

// ───────────── 턴 부품 ─────────────

private struct RequestBubble: View {
    let text: String; let source: String; let t: Date?; let files: [UserFile]
    @Environment(\.fa) private var C
    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(PlainText.of(text)).font(.fa(15)).foregroundStyle(C.onAccent).lineSpacing(4).textSelection(.enabled)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14, bottomTrailingRadius: 4, topTrailingRadius: 14).fill(C.accent))
                .frame(maxWidth: 520, alignment: .trailing)
            // 함께 보낸 파일 — 이름·크기 한 줄씩(원본은 홈맥에 올린 것)
            ForEach(files, id: \.self) { f in
                Text("📄 \(f.title)" + (f.size.map { " · \(Fmt.size($0))" } ?? "")).font(.fa(12)).foregroundStyle(C.dim).lineLimit(1)
            }
            HStack(spacing: 4) {
                if !source.isEmpty { IcView(name: Fmt.sourceIcon(source), color: C.dim, size: 12) }
                if let t { Text(Fmt.clock(t)).font(.fa(11)).foregroundStyle(C.dim) }
            }.padding(.trailing, 2)
        }.padding(.leading, 48).frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// 「단계 6개 · 앱 열기 · 탭 ×3 · 입력」 한 줄 — 누르면 단계 줄이 시간순으로 펼쳐진다
private struct StepsGroup: View {
    let tools: [String]; let lines: [String]; let expanded: Bool; let onToggle: () -> Void
    @Environment(\.fa) private var C
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button(action: onToggle) {
                HStack(spacing: 6) {
                    IcView(name: expanded ? "down" : "right", color: C.dim, size: 14)
                    Text(Fmt.stepsLine(tools)).font(.fa(12.5)).foregroundStyle(C.dim).lineLimit(1)
                }.padding(.horizontal, 4).frame(minHeight: 36).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if expanded {
                VStack(alignment: .leading, spacing: 3) { ForEach(Array(lines.enumerated()), id: \.offset) { _, l in StepLineView(text: l) } }
                    .padding(.leading, 24)
            }
        }.padding(.trailing, 32)
    }
}

private struct StepLineView: View {
    let text: String
    @State private var full = false
    @Environment(\.fa) private var C
    var body: some View {
        Text(text).font(.fa(12)).foregroundStyle(C.dim).lineLimit(full ? 40 : 2).lineSpacing(3)
            .onTapGesture { full.toggle() }   // 잘린 단계 줄은 눌러서 펼친다
    }
}

/// 확인 게이트 기록 — 점선 칩. 여기서 다시 실행하는 버튼은 없다(기록일 뿐)
private struct ConfirmChip: View {
    let c: ConfirmMark
    @Environment(\.fa) private var C
    var body: some View {
        let res = c.result == "ok" ? "실행함" : c.result == "timeout" ? "거부(90초 무응답)" : "거부"
        Text("확인 · \(PlainText.of(c.question)) → \(res) (\(Fmt.clock(c.t)))").font(.fa(12)).foregroundStyle(C.dim).lineSpacing(3)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .overlay(RoundedRectangle(cornerRadius: FaR.small).strokeBorder(C.glowWait.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 2.5])))
            .padding(.trailing, 32)
    }
}

private struct ResultCard: View {
    let t: TurnCard
    @ObservedObject var ui = UIModel.shared
    @Environment(\.fa) private var C
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 6) {
                if Fmt.failed(t.status) {
                    HStack(spacing: 5) { IcView(name: "alert", color: C.warn, size: 14); Pill(text: Fmt.statusLabel(t.status), fg: C.warn, bg: C.warnTint) }
                }
                if t.status == "cancel" { Pill(text: "⏹ 멈춤", fg: C.stop, bg: C.panel2) }
                MdText(text: t.final.isEmpty ? "(답 없음)" : t.final)
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 4, bottomTrailingRadius: 14, topTrailingRadius: 14).fill(C.raised))
            .overlay(UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 4, bottomTrailingRadius: 14, topTrailingRadius: 14).strokeBorder(C.panel2, lineWidth: 1))
            .frame(maxWidth: 560, alignment: .leading)
            // 잘했어/틀렸어 — 평가 전만. 맡긴 일의 결과 턴(source=job)은 평가하지 않는다
            let r = t.rating ?? ui.rated[t.run]
            if t.status != "cancel" && !t.run.isEmpty && t.source != "job" {
                if let r { Text(r ? "👍 잘했어요" : "👎 틀렸어요").font(.fa(11.5)).foregroundStyle(C.dim) }
                else {
                    HStack(spacing: 6) {
                        TextBtn(label: "잘했어") { ui.rate(t.run, true) }
                        TextBtn(label: "틀렸어") { ui.rate(t.run, false) }
                    }
                }
            }
        }.padding(.trailing, 40).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 진행 중 턴 끝 줄 — 숨쉬는 점 · 상태 · 단계/경과 · ✋ · ■
private struct LiveRow: View {
    @EnvironmentObject var run: RunState
    @Environment(\.fa) private var C
    var body: some View {
        let waiting = run.confirm != nil
        HStack(spacing: 10) {
            if waiting { Circle().fill(C.glowWait).frame(width: 8, height: 8) } else { BreathingDot(color: C.accent) }
            VStack(alignment: .leading, spacing: 1) {
                Text(RunText.line(run)).font(.fa(13.5)).foregroundStyle(C.text).lineLimit(2)
                TimelineView(.periodic(from: .now, by: 1)) { _ in Text(RunText.meta(run)).font(.fa(11.5)).foregroundStyle(C.dim).monospacedDigit() }
            }.frame(maxWidth: .infinity, alignment: .leading)
            HandBtn()
            StopBtn { Agents.control.cancel() }
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: FaR.card).fill(waiting ? C.waitTint : C.accentTint))
        .padding(.bottom, 4)
    }
}

// ───────────── 첨부(이미지 썸네일·파일·링크) ─────────────

/// 화면용 판정 — Remote 갈래 AttachmentRules 와 이름이 겹치지 않게 ui 접두어
extension Attachment {
    var uiIsImage: Bool { kind == "image" || (mime ?? "").hasPrefix("image/") }
    var uiIsLink: Bool { kind == "link" }
    var uiFileURL: URL? { localPath.map { Paths.files.appendingPathComponent($0) } }
}

/// 썸네일 캐시 — 바이트로 묶는다(32MB). 크게 보기는 캐시에 넣지 않는다
enum ThumbCache {
    static let cache: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.totalCostLimit = 32 * 1024 * 1024; return c }()
    static func load(_ url: URL, maxPx: CGFloat) async -> UIImage? {
        let key = "\(url.path)@\(Int(maxPx))" as NSString
        if let i = cache.object(forKey: key) { return i }
        let img: UIImage? = await Task.detached(priority: .userInitiated) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let opt: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPx,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
            return CGImageSourceCreateThumbnailAtIndex(src, 0, opt as CFDictionary).map { UIImage(cgImage: $0) }
        }.value
        if let img, maxPx <= 1024 { cache.setObject(img, forKey: key, cost: Int(img.size.width * img.size.height * 4)) }
        return img
    }
}

private struct AttachList: View {
    let list: [Attachment]
    @Binding var preview: URL?
    @ObservedObject var ui = UIModel.shared
    @Environment(\.fa) private var C
    @Environment(\.openURL) private var openURL
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let imgs = list.filter(\.uiIsImage)
            if !imgs.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) { ForEach(imgs, id: \.self) { a in Thumb(a: a) { ui.bigImage = a } } }
                }
            }
            ForEach(list.filter { !$0.uiIsImage }, id: \.self) { a in
                let sub = a.uiIsLink ? (URL(string: a.url ?? "")?.host ?? "") : [a.mime, a.size.map { Fmt.size($0) }].compactMap { $0 }.joined(separator: " · ")
                HStack(spacing: 10) {
                    IcView(name: a.uiIsLink ? "link" : "note", color: C.accentText, size: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(a.title).font(.fa(13.5)).foregroundStyle(C.text).lineLimit(1)
                        if !sub.isEmpty { Text(sub).font(.fa(11.5)).foregroundStyle(C.dim).lineLimit(1) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                    if let s = shareItem(a) {
                        ShareLink(item: s) { IcView(name: "share", color: C.text, size: 20).frame(width: 44, height: 44) }.accessibilityLabel("공유")
                    }
                }
                .padding(.leading, 12).padding(.trailing, 2).frame(minHeight: 48)
                .background(RoundedRectangle(cornerRadius: 10).fill(C.panel))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(C.panel2, lineWidth: 1))
                .frame(maxWidth: 560)
                .contentShape(Rectangle())
                .onTapGesture { open(a) }
                .hoverEffect(.highlight)
            }
        }.padding(.trailing, 40)
    }
    private func shareItem(_ a: Attachment) -> URL? {
        if let f = a.uiFileURL, FileManager.default.fileExists(atPath: f.path) { return f }
        return a.url.flatMap(URL.init(string:))
    }
    private func open(_ a: Attachment) {
        if !a.uiIsLink, let f = a.uiFileURL, FileManager.default.fileExists(atPath: f.path) { preview = f; return }
        if let u = a.url.flatMap(URL.init(string:)) { openURL(u); return }
        ui.toast("\(a.uiIsLink ? "링크가" : "파일이") 없어요 — 파일이 지워졌을 수 있어요")
    }
}

private struct Thumb: View {
    let a: Attachment
    let onTap: () -> Void
    @State private var img: UIImage?
    @Environment(\.fa) private var C
    var body: some View {
        // 크기를 먼저 고정한다 — 디코딩이 늦게 끝나도 목록 높이가 안 바뀌어 맨 아래 자동 스크롤이 어긋나지 않는다
        ZStack {
            C.panel2
            if let img { Image(uiImage: img).resizable().scaledToFill() }
            else {
                VStack(spacing: 4) {
                    IcView(name: "camera", color: C.dim, size: 20)
                    Text(a.title).font(.fa(11)).foregroundStyle(C.dim).lineLimit(2)
                }.padding(8)
            }
        }
        .frame(width: 132, height: 132).clipShape(RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle()).onTapGesture(perform: onTap).accessibilityLabel("크게 보기 \(a.title)")
        .task(id: a.localPath) { if let u = a.uiFileURL { img = await ThumbCache.load(u, maxPx: 132 * 3) } }
    }
}

/// 크게 보기 — 공유
struct ImageViewer: View {
    let a: Attachment
    let onDismiss: () -> Void
    @State private var img: UIImage?
    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(a.title).font(.fa(14)).foregroundStyle(.white).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                IconBtn(icon: "x", desc: "닫기", tint: .white, action: onDismiss)
            }
            ZStack {
                if let img { Image(uiImage: img).resizable().scaledToFit() }
                else { Text("불러오는 중… (계속 안 보이면 지워졌거나 읽을 수 없는 이미지예요)").font(.fa(13)).foregroundStyle(.white.opacity(0.7)) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle()).onTapGesture(perform: onDismiss)
            if let u = a.uiFileURL {
                ShareLink(item: u) {
                    Text("공유").font(.fa(14, true)).foregroundStyle(.white).padding(.horizontal, 18).frame(minHeight: 44)
                        .overlay(Capsule().strokeBorder(.white.opacity(0.5), lineWidth: 1))
                }
            }
        }
        .padding(12).background(Color.black.opacity(0.92).ignoresSafeArea())
        .task { if let u = a.uiFileURL { img = await ThumbCache.load(u, maxPx: 2048) } }
    }
}
