import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// 빠른 입력 카드 — 아래에서 올라오는 입력 카드 하나(안드로이드 QuickAskView).
/// 구성: [답하기 질문] · 대화방 칩 · [첨부 칩] · 입력줄(표식·입력칸/듣는 중 파형·🎙·보내기·📎) · [작업 중 줄] · 안내 한 줄.
/// 모드: ask(새 요청) · reply(선택 카드 「✎ 직접 답하기」) · note(사용자 차례 💬 말하기 → ▶ 이어서와 함께 보냄)
struct QuickAskCard: View {
    @EnvironmentObject var run: RunState
    @ObservedObject var ui = UIModel.shared
    @ObservedObject var voice = VoiceInput.shared
    @Environment(\.fa) private var C
    @State private var text = ""
    @State private var stt: JSON?
    @FocusState private var focused: Bool
    @State private var photoOpen = false
    @State private var fileOpen = false
    @State private var picks: [PhotosPickerItem] = []

    private var mode: QuickMode { ui.quickMode }
    private var listening: Bool { voice.active && voice.target == "quick" }
    /// 답하기·말하기는 실행 중에도 입력줄 — 도는 실행이 바로 이 답을 기다린다
    private var busyMode: Bool { run.busy && mode == .ask }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.3).ignoresSafeArea().contentShape(Rectangle()).onTapGesture { close() }
            VStack(alignment: .leading, spacing: 8) {
                switch mode {
                case .reply(let q): Text("✎ " + (q.isEmpty ? "어떻게 할까요?" : q)).font(.fa(14, true)).foregroundStyle(C.text).lineLimit(3).padding(.horizontal, 4)
                case .note: Text("💬 에이전트에게 할 말 — 보내면 ▶ 이어서와 함께 전해요").font(.fa(14, true)).foregroundStyle(C.text).padding(.horizontal, 4)
                case .ask: if !busyMode { RoomChips() }
                }
                if mode == .ask && !busyMode && !ui.quickFiles.isEmpty { files }
                if busyMode { busyRow } else { inputRow }
                hintRow
            }
            .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 10)
            .background(RoundedRectangle(cornerRadius: 26).fill(C.raised))
            .overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(C.dark ? Color.white.opacity(0.06) : Color.black.opacity(0.08), lineWidth: 1))
            .shadow(color: .black.opacity(0.25), radius: 16, y: 4)
            .frame(maxWidth: 640)
            .padding(.horizontal, 12).padding(.bottom, 12)
        }
        .onAppear(perform: appear)
        .onDisappear { if listening { voice.cancel() } }
        .photosPicker(isPresented: $photoOpen, selection: $picks, maxSelectionCount: max(1, PendingFile.MAX_FILES - ui.quickFiles.count), matching: .any(of: [.images, .videos]))
        .onChange(of: picks) { _, items in
            guard !items.isEmpty else { return }; picks = []
            for (i, it) in items.enumerated() {
                let type = it.supportedContentTypes.first
                Task { if let d = try? await it.loadTransferable(type: Data.self) {
                    await MainActor.run { ui.addFile("quick", name: "사진-\(i + 1).\(type?.preferredFilenameExtension ?? "jpg")", data: d, from: nil, mime: type?.preferredMIMEType) } } }
            }
        }
        .fileImporter(isPresented: $fileOpen, allowedContentTypes: [.item], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { for u in urls { ui.addFile("quick", name: u.lastPathComponent, data: nil, from: u, mime: UTType(filenameExtension: u.pathExtension)?.preferredMIMEType) } }
        }
    }

    private var inputRow: some View {
        HStack(spacing: 6) {
            Mark(d: 26).padding(.trailing, 3)
            ZStack(alignment: .leading) {
                if listening {
                    VStack(alignment: .leading, spacing: 4) {
                        Wave()
                        Text(heard).font(.fa(16)).foregroundStyle(voice.ready || !voice.transcript.isEmpty ? C.text : C.dim).lineLimit(4).truncationMode(.head)
                    }.padding(.vertical, 4).contentShape(Rectangle())
                        .onTapGesture { editTranscript() }   // 듣기를 멈추고 들은 글을 입력칸에서 고치게
                } else {
                    if text.isEmpty { Text(mode == .ask ? "무엇을 해 드릴까요?" : "답을 말하거나 써 주세요").font(.fa(16)).foregroundStyle(C.dim).allowsHitTesting(false) }
                    TextField("", text: $text, axis: .vertical).font(.fa(16)).foregroundStyle(C.text).tint(C.accent).lineLimit(1...4)
                        .focused($focused).padding(.vertical, 8)
                        .onChange(of: text) { _, t in if t.isEmpty { stt = nil } }
                        .onKeyPress(.return, phases: .down) { p in p.modifiers.contains(.shift) ? .ignored : { send(); return .handled }() }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if mode == .ask {
                Menu {
                    Button { photoOpen = true } label: { Label("사진·동영상", systemImage: "photo") }
                    Button { fileOpen = true } label: { Label("파일", systemImage: "doc") }
                } label: { IcView(name: "clip", color: C.dim, size: 20).frame(width: 36, height: 42) }
                    .disabled(listening || ui.quickFiles.count >= PendingFile.MAX_FILES).accessibilityLabel("파일 첨부")
            }
            Button { listening ? voice.finish() : listen() } label: {
                ZStack {
                    if listening { Circle().fill(C.accentTint); Circle().fill(C.accent).padding(4) } else { Circle().fill(C.panel2) }
                    IcView(name: "mic", color: listening ? C.onAccent : C.dim, size: 20)
                }.frame(width: 42, height: 42)
            }.buttonStyle(.plain).accessibilityLabel(listening ? "말하기 끝" : "말하기")
            let on = listening || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            Button(action: send) {
                ZStack { Circle().fill(on ? C.accent : C.panel2); IcView(name: "send", color: on ? C.onAccent : C.dim, size: 20) }.frame(width: 42, height: 42)
            }.buttonStyle(.plain).disabled(!on).padding(.leading, 2).accessibilityLabel("보내기")
        }
    }

    private var busyRow: some View {
        HStack(spacing: 12) {
            Circle().fill(C.glow).frame(width: 10, height: 10).padding(.leading, 8)
            Text("작업 중 — " + RunText.line(run)).font(.fa(15)).foregroundStyle(C.text).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            Button { Agents.control.cancel() } label: {
                Text("■ 정지").font(.fa(14, true)).foregroundStyle(C.onAccent).padding(.horizontal, 14).frame(height: 40).background(Capsule().fill(C.accent))
            }.buttonStyle(.plain).accessibilityLabel("작업 정지")
        }.frame(minHeight: 48)
    }

    private var hintRow: some View {
        HStack {
            Text(hint).font(.fa(11)).foregroundStyle(voice.notice != nil ? C.warn : C.dim).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            if mode == .ask {
                Button { close(); if let r = run.roomId ?? Optional(ui.currentId), !r.isEmpty { ui.openRoom(r) } } label: {
                    Text("기록 보기 ›").font(.fa(11)).foregroundStyle(C.dim).padding(.leading, 10).padding(.vertical, 6)
                }.buttonStyle(.plain)
            }
        }.padding(.leading, 4)
    }

    private var hint: String {
        if let n = voice.notice { return n }
        if busyMode { return "작업은 뒤에서 계속돼요" }
        if case .reply = mode { return "말하거나 써서 답해요 · 창을 닫으면 추천안" }
        return "마이크를 한 번 더 누르면 말하기 끝 · Return 보내기"
    }

    private var heard: String {
        if voice.finishing { return voice.transcript.isEmpty ? "…" : voice.transcript }
        if !voice.ready && voice.transcript.isEmpty { return "준비 중…" }
        return voice.transcript.isEmpty ? "듣고 있어요" : voice.transcript
    }

    private var files: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(ui.quickFiles) { f in
                    Button { ui.removeFile("quick", f) } label: {
                        Text(f.chipLabel).font(.fa(13)).foregroundStyle(f.tooBig ? C.warn : C.text).padding(.horizontal, 12).frame(height: 32)
                            .background(Capsule().fill(C.panel2))
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    // ---- 동작

    private func appear() {
        text = ""; stt = nil; voice.notice = nil
        // 답하기·말하기는 늘 바로 듣는다. 새 요청은 「빠른 입력 자동 듣기」가 켜져 있을 때
        let auto: Bool = { if case .ask = mode { return Prefs.popupAutoListen && !run.busy } else { return true } }()
        if auto { listen() } else if !busyMode { focused = true }
    }

    private func listen() {
        focused = false
        voice.start(target: "quick") { t, meta in
            guard !t.isEmpty else { return }
            text = t; stt = meta
            send()
        }
        // 온디바이스 인식을 못 쓰면 입력칸으로
        if voice.notice != nil { focused = true }
    }

    private func editTranscript() {
        guard listening, !voice.finishing else { return }
        let t = voice.transcript
        voice.cancel()
        if !t.isEmpty { text = t }
        focused = true
    }

    private func send() {
        if listening { voice.finish(); return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { if !ui.quickFiles.isEmpty { ui.toast(PendingFile.HINT_NO_TEXT) }; return }
        switch mode {
        case .reply:
            CardGate.shared.reply(t)
            ui.closeQuick()
        case .note:
            Agents.control.resume(note: t)
            ui.closeQuick()
        case .ask:
            if run.busy { return }
            let src = stt != nil ? "voice" : ui.quickSource
            ui.sendViaChoice(t, source: src, files: "quick", stt: stt)
            ui.closeQuick()
        }
        text = ""
    }

    private func close() {
        if listening { voice.cancel() }
        if case .reply = mode { CardGate.shared.replyClosed() }
        ui.closeQuick()
    }
}

/// 듣는 중 파형 막대 7개
private struct Wave: View {
    @Environment(\.fa) private var C
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var on = false
    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<7, id: \.self) { k in
                Capsule().fill(C.accent).frame(width: 3, height: 18)
                    .scaleEffect(y: reduce ? 0.6 : (on ? 1 : 0.25), anchor: .center)
                    .animation(reduce ? nil : .easeInOut(duration: 0.42 + Double(k * 53 % 5) * 0.06).repeatForever().delay(Double(k * 137 % 7) * 0.06), value: on)
            }
        }.frame(height: 18).onAppear { on = true }
    }
}
