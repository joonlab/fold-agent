import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// 입력줄 — 둥근 입력칸 16pt + 📎 + 마이크 + 원형 보내기(안드로이드 Parts.Composer).
/// line = 이 줄의 이름(home · room). 넓은 창엔 홈·대화방 입력줄이 함께 보여 글·첨부·듣기를 줄마다 따로 든다.
/// 하드웨어 키보드: Return 보내기 · ⇧Return 줄바꿈.
struct Composer<Header: View>: View {
    let line: String
    let hint: String
    let enabled: Bool
    var disabledWhy = ""
    @Binding var text: String
    var primary = true
    var hPad: CGFloat = 12
    let onSend: (_ text: String, _ source: String, _ stt: JSON?) -> Void
    @ViewBuilder var header: () -> Header

    @EnvironmentObject var run: RunState
    @ObservedObject private var ui = UIModel.shared
    @ObservedObject private var voice = VoiceInput.shared
    @ObservedObject private var speaker = Speaker.shared
    @Environment(\.fa) private var C
    @FocusState private var focused: Bool
    @State private var seenTick = UIModel.shared.focusTick
    @State private var photoOpen = false
    @State private var fileOpen = false
    @State private var picks: [PhotosPickerItem] = []

    private var listening: Bool { voice.active && voice.target == line }
    private var files: [PendingFile] { ui.filesOf(line) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 답을 읽는 동안 — 언제든 멈출 수 있게
            if speaker.speaking {
                HStack(spacing: 10) {
                    BreathingDot(color: C.accent)
                    Text("답변을 읽는 중").font(.fa(14)).foregroundStyle(C.text).frame(maxWidth: .infinity, alignment: .leading)
                    TextBtn(label: "■ 읽기 멈춤", color: C.accentText, border: C.accent) { speaker.stop() }
                }.padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: FaR.card).fill(C.accentTint))
            }
            header()
            // 음성 미리보기 — 준비 중/듣는 중/끝 기다리는 중
            if listening {
                HStack(spacing: 8) {
                    BreathingDot(color: C.accent)
                    Text(heardLine).font(.fa(14)).foregroundStyle(voice.transcript.isEmpty ? C.dim : C.text).lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    TextBtn(label: "취소") { voice.cancel() }
                }
            }
            if let n = voice.notice, !listening, voice.target.isEmpty || voice.target == line {
                Text(n).font(.fa(12)).foregroundStyle(C.warn).fixedSize(horizontal: false, vertical: true)
                    .onTapGesture { voice.notice = nil }
            }
            if !enabled && !disabledWhy.isEmpty { Text(disabledWhy).font(.fa(12)).foregroundStyle(C.dim) }
            if !files.isEmpty { fileChips }
            HStack(alignment: .bottom, spacing: 8) {
                attachButton
                ZStack(alignment: .leading) {
                    if text.isEmpty { Text(hint).font(.fa(16)).foregroundStyle(C.dim).lineLimit(1).allowsHitTesting(false) }
                    TextField("", text: $text, axis: .vertical)
                        .font(.fa(16)).foregroundStyle(C.text).tint(C.accent).lineLimit(1...4)
                        .focused($focused).disabled(!enabled)
                        .onKeyPress(.return, phases: .down) { p in
                            if p.modifiers.contains(.shift) { return .ignored }
                            send(); return .handled
                        }
                }
                .padding(.horizontal, 14).padding(.vertical, 13).frame(minHeight: 48)
                .background(RoundedRectangle(cornerRadius: FaR.card).fill(C.panel2))
                micButton
                sendButton
            }
        }
        .padding(.horizontal, hPad).padding(.vertical, 8)
        .background(C.bg)
        .onChange(of: ui.focusTick) { _, t in if primary && t != seenTick { seenTick = t; focused = true } }
        .photosPicker(isPresented: $photoOpen, selection: $picks, maxSelectionCount: max(1, PendingFile.MAX_FILES - files.count), matching: .any(of: [.images, .videos]))
        .onChange(of: picks) { _, items in loadPicks(items) }
        .fileImporter(isPresented: $fileOpen, allowedContentTypes: [.item], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r {
                for u in urls { ui.addFile(line, name: u.lastPathComponent, data: nil, from: u, mime: UTType(filenameExtension: u.pathExtension)?.preferredMIMEType) }
            }
        }
    }

    private var heardLine: String {
        if voice.finishing { return voice.transcript.isEmpty ? "…" : voice.transcript }
        if !voice.ready && voice.transcript.isEmpty { return "준비 중…" }
        return voice.transcript.isEmpty ? "듣고 있어요" : voice.transcript
    }

    private var attachButton: some View {
        let ok = enabled && !listening && files.count < PendingFile.MAX_FILES
        return Menu {
            Button { photoOpen = true } label: { Label("사진·동영상", systemImage: "photo") }
            Button { fileOpen = true } label: { Label("파일", systemImage: "doc") }
        } label: {
            IcView(name: "clip", color: C.text, size: 21).frame(width: 36, height: 48).contentShape(Rectangle())
        }
        .disabled(!ok).opacity(ok ? 1 : 0.35).accessibilityLabel("파일 첨부")
    }

    private var micButton: some View {
        Button(action: mic) {
            ZStack {
                Circle().fill(listening ? C.accentTint : C.panel2)
                Circle().strokeBorder(listening ? C.accent : .clear, lineWidth: 1)
                if listening && voice.finishing { Text("…").font(.fa(18)).foregroundStyle(C.accentText) }
                else if listening { RoundedRectangle(cornerRadius: 3).fill(C.accent).frame(width: 14, height: 14) }
                else { IcView(name: "mic", color: C.text, size: 22) }
            }.frame(width: 48, height: 48).contentShape(Circle())
        }.buttonStyle(.plain).disabled(!(enabled || listening)).opacity(enabled || listening ? 1 : 0.4)
            .accessibilityLabel(listening ? "말하기 끝" : "말하기").hoverEffect(.lift)
    }

    private var sendButton: some View {
        let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let can = enabled && (hasText || !files.isEmpty)
        return Button(action: send) {
            ZStack {
                Circle().fill(can && hasText ? C.accent : C.panel2)
                IcView(name: "send", color: can && hasText ? C.onAccent : C.dim, size: 22)
            }.frame(width: 48, height: 48).contentShape(Circle())
        }.buttonStyle(.plain).disabled(!can).accessibilityLabel("보내기").hoverEffect(.lift)
    }

    private var fileChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(files) { f in
                    Button { ui.removeFile(line, f) } label: {
                        Text(f.chipLabel).font(.fa(13)).foregroundStyle(f.tooBig ? C.warn : C.text).lineLimit(1)
                            .padding(.horizontal, 12).frame(height: 32)
                            .background(Capsule().fill(f.tooBig ? C.warnTint : C.panel))
                            .overlay(Capsule().strokeBorder(f.tooBig ? C.warn : C.border, lineWidth: 1))
                    }.buttonStyle(.plain).accessibilityLabel("첨부 \(f.name) 빼기")
                }
            }
        }
    }

    private func send() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard enabled else { return }
        if t.isEmpty { if !files.isEmpty { ui.toast(PendingFile.HINT_NO_TEXT) }; return }
        text = ""
        onSend(t, "text", nil)
    }

    private func mic() {
        if listening { voice.finish(); return }
        focused = false
        voice.start(target: line) { heard, meta in
            guard !heard.isEmpty else { return }
            onSend(heard, "voice", meta)
        }
    }

    private func loadPicks(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        picks = []
        for (i, it) in items.enumerated() {
            let type = it.supportedContentTypes.first
            Task {
                guard let data = try? await it.loadTransferable(type: Data.self) else { await MainActor.run { ui.toast("사진을 읽지 못했어요") }; return }
                let ext = type?.preferredFilenameExtension ?? "jpg"
                let name = "사진-\(Int(Date().timeIntervalSince1970) % 100000)-\(i + 1).\(ext)"
                await MainActor.run { ui.addFile(line, name: name, data: data, from: nil, mime: type?.preferredMIMEType) }
            }
        }
    }
}

extension Composer where Header == EmptyView {
    init(line: String, hint: String, enabled: Bool, disabledWhy: String = "", text: Binding<String>, primary: Bool = true, hPad: CGFloat = 12,
         onSend: @escaping (String, String, JSON?) -> Void) {
        self.init(line: line, hint: hint, enabled: enabled, disabledWhy: disabledWhy, text: text, primary: primary, hPad: hPad, onSend: onSend, header: { EmptyView() })
    }
}

/// 대화방 칩 한 줄 — 가로 스크롤, 하나만 선택, 고른 칩은 accent 로 채움 + ✓. 말하는 중에도 바꿀 수 있다
struct RoomChips: View {
    @ObservedObject var ui = UIModel.shared
    @Environment(\.fa) private var C
    var body: some View {
        if !ui.options.isEmpty {
            ScrollViewReader { sp in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(ui.options.enumerated()), id: \.offset) { i, o in
                            let on = i == ui.pickedIndex
                            Button { ui.pickKey = ui.key(o) } label: {
                                Text((on ? "✓ " : "") + o.label).font(.fa(13, on)).foregroundStyle(on ? C.onAccent : C.text).lineLimit(1)
                                    .padding(.horizontal, 12).frame(height: 34)
                                    .background(Capsule().fill(on ? C.accent : C.panel))
                                    .overlay(Capsule().strokeBorder(on ? C.accent : C.border, lineWidth: 1))
                            }.buttonStyle(.plain).id(i)
                                .accessibilityLabel(o.id == nil ? "새 대화로 보내기" : "이 대화에 이어서 보내기: \(o.room)")
                        }
                    }
                }.onChange(of: ui.pickedIndex) { _, i in withAnimation { sp.scrollTo(i) } }
            }
        }
    }
}
