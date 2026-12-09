import WidgetKit
import SwiftUI
import AppIntents

// 제어 센터 버튼(iOS 18 ControlWidget) — 「폴드 에이전트에게 말하기」 → 앱을 열고 빠른 입력 카드 + 바로 듣기.
// 폴드의 핀치 인 → 빠른 입력 팝업 자리. 누른 시각은 OpenQuickAskIntent 가 UserDefaults quickAskRequestedAt 에 남긴다.
@main
struct FoldAgentControlsBundle: WidgetBundle {
    var body: some Widget { QuickAskControl() }
}

struct QuickAskControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "kr.joonlab.foldagent.quickask") {
            ControlWidgetButton(action: OpenQuickAskIntent()) {
                Label("폴드 에이전트에게 말하기", systemImage: "waveform")
            }
        }
        .displayName("폴드 에이전트에게 말하기")
        .description("앱을 열고 빠른 입력 카드에서 바로 듣습니다.")
    }
}
