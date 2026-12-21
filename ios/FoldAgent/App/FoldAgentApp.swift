import SwiftUI

// 앱 진입점 — 메인 세션 소유. 각 갈래가 만들어야 하는 이름:
//   UI      RootView                       (UI/)
//   Agent   AgentHost: AgentControl · LlmClient: LLM  (Agent/)
//   Remote  FileRecordStore: RecordStore · AssistantPack · OaiPack · CapPack: ToolPack · JobWatcher  (Records/, Remote/)

@main
struct FoldAgentApp: App {
    @Environment(\.scenePhase) private var phase
    @StateObject private var run = RunState.shared

    init() {
        Records.store = FileRecordStore()
        LLMs.shared = LlmClient.shared
        ToolPacks.all = [AssistantPack(), OaiPack(), CapPack()]
        Agents.control = AgentHost.shared
        JobWatcher.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(run)
                .onOpenURL { DeepLink.handle($0) }
                .task { await Agents.control.checkServer() }
        }
        .onChange(of: phase) { _, p in
            if p == .active {
                JobWatcher.shared.appBecameActive()
                Task { await Agents.control.checkServer() }
            }
        }
    }
}

/// foldagent://pair?t=<iosctl 토큰>   — 맥 `iosctl ipad pair` 가 serve 뒤에 연다(토큰은 화면·로그에 안 남긴다)
/// foldagent://secret?name=assistantToken|key&v=<값> — 맥 tools/push-secret.sh 가 조작 서버로 연다
/// foldagent://ask?text=<요청>        — 시험·단축어용(text 없으면 빠른 입력만 연다)
/// foldagent://room/<id>              — 그 대화방 열기(알림·맡긴 일)
enum DeepLink {
    @MainActor static func handle(_ url: URL) {
        guard url.scheme == "foldagent" else { return }
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func v(_ k: String) -> String? { q.first(where: { $0.name == k })?.value }
        switch url.host {
        case "pair":
            if let t = v("t"), !t.isEmpty { Agents.control.handlePair(token: t) }
        case "secret":
            // 맥 ios/tools/push-secret.sh 가 조작 서버로 연다: foldagent://secret?name=assistantToken&v=… (값은 출력하지 않는다)
            if let n = v("name").flatMap(SecretName.init(rawValue:)), n != .iosctlToken, let val = v("v"), !val.isEmpty {
                Secrets.set(n, val)
            }
        case "ask":
            if let t = v("text"), !t.isEmpty {
                var m = TaskMeta(); m.source = v("source") ?? "adb"; m.test = v("test") == "1"
                if let r = v("room") { m.roomId = r }
                Agents.control.start(t, meta: m)
            } else {
                NotificationCenter.default.post(name: Notification.Name("fa.quickask"), object: nil)
            }
        case "room":
            let id = url.pathComponents.dropFirst().first ?? ""
            if !id.isEmpty { NotificationCenter.default.post(name: Notification.Name("fa.openroom"), object: id) }
        default: break
        }
    }
}
