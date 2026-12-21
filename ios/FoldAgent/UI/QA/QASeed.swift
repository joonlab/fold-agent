import SwiftUI
import UIKit

/// 시험용 실행 인자(DEBUG 전용). 실행 인자 `-키 값` 은 UserDefaults 인자 영역으로 들어온다.
///   -qaWidth <pt>   창 폭 강제(1366·1024·507 등) — 가운데 그 폭으로 그리고 붉은 테두리
///   -qaSeed 1       가짜 저장소(방 8개·턴·단계·확인 기록·첨부·실패/취소·휴지통·보관)
///   -qaState running|confirm|choose|paused|done     RunState 를 가짜 실행으로 채운다
///   -qaServer ok|notoken|unauthorized|down          조작 서버 상태
///   -qaScreen home|room|settings|trash|archived|search   처음 화면
///   -qaRoom <id>    처음 여는 방 · -qaQuick ask|reply|note  빠른 입력 카드
///   -qaHeight <pt>  강제 폭이 화면보다 클 때 그릴 높이(가로 1366×1000 등) — 그린 뒤 화면에 맞게 줄인다
///   (iPadOS 26 창 모드는 코드로 회전할 수 없다: UISceneErrorDomain 101)
///   -theme light|dark   테마(Prefs 키 그대로)
enum QASeed {
    static var forcedWidth: CGFloat? {
        #if DEBUG
        let w = UserDefaults.standard.double(forKey: "qaWidth")
        return w > 0 ? CGFloat(w) : nil
        #else
        return nil
        #endif
    }

    static var forcedHeight: CGFloat? {
        #if DEBUG
        let h = UserDefaults.standard.double(forKey: "qaHeight")
        return h > 0 ? CGFloat(h) : nil
        #else
        return nil
        #endif
    }

    #if DEBUG
    private static var arg: (String) -> String? = { UserDefaults.standard.string(forKey: $0) }

    static func installStore() {
        guard arg("qaSeed") == "1", !(Records.store is PreviewRecordStore) else { return }
        Records.store = PreviewRecordStore()
    }

    @MainActor static func applyLaunchState() {
        let run = RunState.shared, ui = UIModel.shared
        switch arg("qaServer") ?? "ok" {
        case "notoken": run.server = .noToken
        case "unauthorized": run.server = .unauthorized
        case "down": run.server = .down("연결 거부")
        default: run.server = .ok(version: "0.2.0")
        }
        if let s = arg("qaState") { fillRun(s) }
        switch arg("qaScreen") ?? "" {
        case "settings": ui.openSettings()
        case "trash": ui.pickChip("trash"); ui.screen = "home"
        case "archived": ui.pickChip("archived")
        case "search": ui.searchOpen = true; ui.query = "문자"; ui.reload()
        case "room": ui.openRoom(arg("qaRoom") ?? "r2")
        default: if let r = arg("qaRoom") { ui.openRoom(r) }
        }
        switch arg("qaQuick") ?? "" {
        case "ask": ui.openQuick(.ask)
        case "reply": ui.openQuick(.reply("어느 방법으로 보낼까요?"))
        case "note": ui.openQuick(.note)
        default: break
        }
    }

    @MainActor private static func fillRun(_ s: String) {
        let run = RunState.shared
        if s == "done" {
            run.phase = .done
            run.lastResult = RunResult(runId: "run-r2-2", roomId: "r2", final: "「기차 타고 가요」를 이어서 보냈어요.", status: "ok", at: Date())
            return
        }
        run.phase = s == "paused" ? .paused : .running
        run.roomId = "r1"; run.runId = "run-live"
        run.request = "화면 밝기 40%로 낮춰 줘"
        run.status = "설정 › 디스플레이에서 밝기 막대를 옮기는 중"
        run.steps = [StepLine(tool: "open_app", summary: "설정"), StepLine(tool: "tap", summary: "디스플레이 및 밝기"), StepLine(tool: "look", summary: "밝기 막대 위치 확인")]
        run.startedAt = Date().addingTimeInterval(-12)
        run.targetApp = "com.apple.Preferences"
        if s == "confirm" {
            run.status = "메시지 보내기 전에 확인을 기다려요"
            run.confirm = ConfirmRequest(title: "보내기 전에 확인할게요",
                question: "메시지 앱에서 「엄마」에게 보냅니다.\n\n내용: 「오늘 7시쯤 도착해요. 기차 타고 가요. 저녁은 먹고 갈게요 — 늦으면 다시 연락할게요.」\n\n보내면 되돌릴 수 없어요.",
                deadline: Date().addingTimeInterval(90)) { ok in print("QA confirm →", ok) }
        }
        if s == "choose" {
            run.choice = ChoiceRequest(question: "엄마에게 도착 시간을 어떻게 알릴까요?",
                options: [("문자 보내기", "메시지 앱으로 「7시쯤 도착」을 보냅니다"), ("카카오톡", "카카오톡 엄마 방에 보냅니다"), ("전화 걸기", "통화로 직접 알립니다")],
                recommended: 0, deadline: Date().addingTimeInterval(TimeInterval(Prefs.chooseWaitSec))) { a in print("QA choice →", a) }
        }
        if s == "paused" { run.status = "넘겨받았어요" }
    }
    #endif
}
