import AppIntents

// 앱과 제어 센터 확장(FoldAgentControls) 양쪽에 들어가는 파일. 메인 세션 소유.
// 제어 센터 버튼 → 앱을 열고 곧바로 듣는다(폴드의 핀치 인 → 빠른 입력 팝업 자리).

struct OpenQuickAskIntent: AppIntent {
    static var title: LocalizedStringResource = "폴드 에이전트에게 말하기"
    static var description = IntentDescription("폴드 에이전트를 열고 바로 듣습니다.")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        UserDefaults(suiteName: nil)?.set(Date().timeIntervalSince1970, forKey: "quickAskRequestedAt")
        await MainActor.run { NotificationCenter.default.post(name: Notification.Name("fa.quickask"), object: nil) }
        return .result()
    }
}
