import SwiftUI

/// 설정 — 좁은 창에선 한 화면, 넓은 창에선 오른쪽 칸(안드로이드 ui/Settings.kt).
/// 토큰 칸은 늘 비어 있다(저장된 값을 다시 채우지 않는다). 저장된 건 끝 4자만 보인다.
/// 조작 서버 토큰은 앱에서 넣지 않는다 — 맥에서 `iosctl ipad pair` 가 foldagent://pair 로 넣는다(클립보드 붙여넣기 버튼 없음: 사용자 규칙)
struct SettingsView: View {
    var showBack: Bool
    @EnvironmentObject var run: RunState
    @ObservedObject var ui = UIModel.shared
    @ObservedObject var theme = ThemeState.shared
    @Environment(\.fa) private var C

    @State private var autoListen = Prefs.autoListen
    @State private var speak = Prefs.speakAnswers
    @State private var popupListen = Prefs.popupAutoListen
    @State private var rate = Prefs.ttsRate
    @State private var ttsLen = Prefs.ttsLength
    @State private var contSec = Prefs.continueWindowSec
    @State private var askWay = Prefs.askWay
    @State private var chooseSec = Prefs.chooseWaitSec
    @State private var llm = Prefs.llmTitles
    @State private var trashDays = Prefs.trashDays
    @State private var base = Prefs.base
    @State private var model = Prefs.model
    @State private var keyInput = ""
    @State private var keySaved = Secrets.tail(.llmKey)
    @State private var aBase = Prefs.assistantBase
    @State private var aTokenInput = ""
    @State private var aTokenSaved = Secrets.tail(.assistantToken)
    @State private var iBase = Prefs.iosctlBase
    @State private var iTokenSaved = Secrets.tail(.iosctlToken)
    @State private var checking = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if showBack { IconBtn(icon: "back", desc: "뒤로") { ui.goHome() } }
                Text("설정").font(.fa(18, true)).foregroundStyle(C.text).frame(maxWidth: .infinity, alignment: .leading)
                if !showBack { IconBtn(icon: "x", desc: "닫기") { ui.goHome() } }
            }.padding(.leading, showBack ? 2 : 16).padding(.trailing, 6).frame(height: 56)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    SectionHead(t: "부르기")
                    Text("제어 센터에 「폴드 에이전트에게 말하기」 버튼을 두면 어느 화면에서든 앱이 열리며 바로 듣습니다. 앱 안에서는 ⌘K. 옆 창(창 나란히)으로 두면 다른 앱을 조작하는 동안에도 진행·정지·확인이 보입니다.")
                        .font(.fa(14)).foregroundStyle(C.text).lineSpacing(5)

                    SectionHead(t: "조작 서버")
                    Text("같은 iPad 안의 iosctl 조작 서버가 다른 앱을 조작합니다. 맥에서 `iosctl ipad serve` 를 띄운 뒤 `iosctl ipad pair` 를 실행하면 토큰이 이 앱에 들어옵니다.")
                        .font(.fa(12)).foregroundStyle(C.dim).lineSpacing(4)
                    Field(hint: "주소", v: $iBase)
                    HStack(spacing: 8) {
                        Circle().fill(serverColor).frame(width: 8, height: 8)
                        Text(ServerText.line(run.server)).font(.fa(13)).foregroundStyle(C.text)
                        Spacer()
                        Text("토큰 \(iTokenSaved)").font(.fa(12)).foregroundStyle(C.dim)
                    }.padding(.vertical, 8)
                    HStack(spacing: 8) {
                        TextBtn(label: "주소 저장", color: C.onAccent, border: C.accent, fill: C.accent) {
                            Prefs.set("iosctlBase", iBase.trimmingCharacters(in: .whitespaces)); iBase = Prefs.iosctlBase; ui.toast("저장했어요")
                        }
                        TextBtn(label: checking ? "확인 중…" : "다시 확인") {
                            guard !checking else { return }
                            checking = true
                            Task { await Agents.control.checkServer(); checking = false; iTokenSaved = Secrets.tail(.iosctlToken) }
                        }
                    }

                    SectionHead(t: "말하기")
                    ToggleRow(label: "열자마자 듣기", sub: "앱을 열면 바로 마이크를 켭니다", on: autoListen) { autoListen = $0; Prefs.set("autoListen", $0) }
                    ToggleRow(label: "답변 읽기", sub: "끝나면 결과를 소리 내어 읽습니다", on: speak) { speak = $0; Prefs.set("speak", $0); if !$0 { Speaker.shared.stop() } }
                    ToggleRow(label: "빠른 입력 자동 듣기", sub: "빠른 입력 카드가 뜨면 바로 듣습니다", on: popupListen) { popupListen = $0; Prefs.set("popupAutoListen", $0) }
                    ChoiceLine(label: "음성 속도", desc: "답을 읽는 빠르기(배)",
                               options: [("0.80", "0.8×"), ("1.00", "1×"), ("1.20", "1.2×"), ("1.50", "1.5×"), ("2.00", "2×")],
                               value: String(format: "%.2f", rate)) { rate = Double($0) ?? 1; Prefs.set("ttsRate", rate) }
                    ChoiceLine(label: "음성 답변 길이", desc: "첫 문장만 읽으면 나머지는 화면으로 봅니다",
                               options: [("all", "전부"), ("first", "첫 문장만")], value: ttsLen) { ttsLen = $0; Prefs.set("ttsLength", $0) }
                    TextBtn(label: "들어 보기") {
                        if !Prefs.speakAnswers { ui.toast("「답변 읽기」를 켜야 들을 수 있어요") }
                        else { Speaker.shared.speak("이 빠르기로 답을 읽어 드려요. 읽는 동안에는 언제든 멈출 수 있어요.", force: true) }
                    }.padding(.top, 4)

                    SectionHead(t: "대화")
                    ChoiceLine(label: "대화 이어 가기", desc: "이 시간 안에 다시 시키면 방금 대화에 이어 붙입니다. 끄면 늘 새 대화가 기본이고, 칩으로 언제든 고를 수 있어요",
                               options: [("0", "끔"), ("30", "30초"), ("60", "1분"), ("180", "3분"), ("300", "5분"), ("600", "10분")],
                               value: "\(contSec)") { contSec = Int($0) ?? 60; Prefs.set("continueWindowSec", contSec); ui.rebuildChoice() }
                    ToggleRow(label: "방법 고르기", sub: "길이 여러 개면 처음에 골라요 · \(chooseSec)초 지나면 추천안", on: askWay) { askWay = $0; Prefs.set("askWay", $0) }
                    ChoiceLine(label: "고르기 기다림", desc: nil, options: [("5", "5초"), ("10", "10초"), ("20", "20초"), ("30", "30초")],
                               value: "\(chooseSec)") { chooseSec = Int($0) ?? 10; Prefs.set("chooseWaitSec", chooseSec) }

                    SectionHead(t: "표시")
                    HStack {
                        Text("테마").font(.fa(15)).foregroundStyle(C.text).frame(maxWidth: .infinity, alignment: .leading)
                        Segmented(options: [("system", "기기"), ("light", "밝게"), ("dark", "어둡게")], value: theme.mode) { theme.set($0) }
                    }.frame(minHeight: 52)

                    SectionHead(t: "기록")
                    ToggleRow(label: "시험 기록 보기", sub: "맥에서 보낸 시험 대화를 「시험」 칩으로 봅니다", on: ui.showTests) {
                        ui.showTests = $0; Prefs.set("showTests", $0)
                        if !$0 && ui.chip == "tests" { ui.pickChip("all") }
                    }
                    ToggleRow(label: "LLM 제목", sub: "대화 제목을 모델로 다듬습니다(규칙 제목은 늘 바로)", on: llm) { llm = $0; Prefs.set("llmTitles", $0) }
                    ChoiceLine(label: "휴지통 보관", desc: "지나면 휴지통의 대화와 실행 기록을 영구 삭제합니다",
                               options: [("7", "7일"), ("30", "30일"), ("90", "90일")], value: "\(trashDays)") { trashDays = Int($0) ?? 30; Prefs.set("trashDays", trashDays) }

                    SectionHead(t: "모델")
                    Field(hint: "엔드포인트(/v1 까지)", v: $base)
                    Field(hint: "모델", v: $model)
                    Field(hint: "API 키(저장된 것: \(keySaved) — 바꿀 때만 입력, 프록시는 비워 둠)", v: $keyInput, secret: true)
                    TextBtn(label: "모델 설정 저장", color: C.onAccent, border: C.accent, fill: C.accent) {
                        Prefs.set("base", base.trimmingCharacters(in: .whitespaces)); Prefs.set("model", model.trimmingCharacters(in: .whitespaces))
                        if !keyInput.isEmpty { Secrets.set(.llmKey, keyInput) }
                        keyInput = ""; keySaved = Secrets.tail(.llmKey); base = Prefs.base; model = Prefs.model
                        ui.toast("저장했어요")
                    }.padding(.top, 8)

                    SectionHead(t: "홈 비서")
                    Text("홈맥의 일정·메일·기억·브리핑을 부르는 연결입니다. 토큰은 홈 서버에 설정한 폰 연결 토큰(PHONE_API_TOKEN)입니다.")
                        .font(.fa(12)).foregroundStyle(C.dim).lineSpacing(4)
                    Field(hint: "주소(/api/phone 까지)", v: $aBase)
                    Field(hint: "토큰(저장된 것: \(aTokenSaved) — 바꿀 때만 입력)", v: $aTokenInput, secret: true)
                    TextBtn(label: "비서 설정 저장", color: C.onAccent, border: C.accent, fill: C.accent) {
                        // https 만 — 토큰이 평문으로 나가지 않게. 빈 칸은 기본 주소로 돌아간다
                        let b = aBase.trimmingCharacters(in: .whitespaces)
                        if !b.isEmpty && !b.lowercased().hasPrefix("https://") { ui.toast("주소는 https:// 로 시작해야 해요"); return }
                        Prefs.set("assistantBase", b)
                        if !aTokenInput.isEmpty { Secrets.set(.assistantToken, aTokenInput) }
                        aTokenInput = ""; aBase = Prefs.assistantBase; aTokenSaved = Secrets.tail(.assistantToken)
                        ui.toast("저장했어요")
                    }.padding(.top, 8)

                    Text("build \(Fmt.buildTime)").font(.fa(11)).foregroundStyle(C.dim).padding(.top, 24)
                }.padding(.horizontal, 16).padding(.bottom, 32)
            }
        }.background(C.bg)
        .onChange(of: run.server) { _, _ in iTokenSaved = Secrets.tail(.iosctlToken) }
    }

    private var serverColor: Color {
        switch run.server { case .ok: return C.ok; case .unknown: return C.stop; default: return C.warn }
    }
}

/// 이름·설명 아래에 고르는 칩 한 줄(가로 스크롤)
private struct ChoiceLine: View {
    let label: String; let desc: String?; let options: [(String, String)]; let value: String; let onPick: (String) -> Void
    @Environment(\.fa) private var C
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.fa(15)).foregroundStyle(C.text)
            if let desc { Text(desc).font(.fa(12)).foregroundStyle(C.dim).lineSpacing(3) }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) { ForEach(options, id: \.0) { k, l in FaChip(label: l, on: k == value) { onPick(k) } } }
            }
        }.padding(.vertical, 8)
    }
}

private struct Field: View {
    let hint: String
    @Binding var v: String
    var secret = false
    @Environment(\.fa) private var C
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(hint).font(.fa(12)).foregroundStyle(C.dim)
            Group {
                if secret { SecureField("", text: $v) } else { TextField("", text: $v) }
            }
            .font(.fa(16)).foregroundStyle(C.text).tint(C.accent).textInputAutocapitalization(.never).autocorrectionDisabled()
            .padding(12).background(RoundedRectangle(cornerRadius: FaR.small).fill(C.panel2))
        }.padding(.vertical, 4)
    }
}
