import Foundation
import SwiftUI

// ─────────────────────────────────────────────────────────────────────────────
// 폴드 에이전트 iPad 판 — 세 갈래 공용 계약 (2026-11-08, 메인 세션 작성 · 동결)
//
//   UI(화면)        ios/FoldAgent/UI/*, Voice/*, FoldAgentControls/*   → RunState 를 읽고 AgentControl 을 부른다
//   Agent(루프)     ios/FoldAgent/Agent/*                              → AgentControl·LLM 을 구현, RunState 를 쓴다
//   Remote(원격·기록) ios/FoldAgent/Remote/*, Records/*                → RecordStore·ToolPack 을 구현
//
// 이 파일과 App/FoldAgentApp.swift 는 메인 세션 소유다. 바꿔야 하면 고치지 말고 보고서에 적는다.
// 안드로이드 원본 대응: records/RecordStore.kt · AgentService(confirm/choose/listeners) · Prefs.kt
// ─────────────────────────────────────────────────────────────────────────────

typealias JSON = [String: Any]

// MARK: - 경로

enum Paths {
    /// 앱 내부 파일(안드로이드 files/ 와 같은 배치): runs/<날짜>/<runId>.jsonl · sessions/ · records/ · knowledge.md · learned.json · recipes.jsonl · inbox/ · jobs/
    static var files: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("files", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    /// 사용자에게 보이는 곳(파일 앱 › 나의 iPad › 폴드 에이전트). save_to_downloads 는 Documents/다운로드
    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static func dir(_ name: String) -> URL {
        let u = files.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
}

// MARK: - 설정 (안드로이드 Prefs.kt 와 같은 키 이름 · UserDefaults)

enum Prefs {
    static let d = UserDefaults.standard
    /// 빌드 설정(project.yml 의 FOLDAGENT_* → Info.plist)에서 읽는 값. 공개본은 주소를 코드에 두지 않는다
    static func info(_ k: String) -> String {
        let v = (Bundle.main.object(forInfoDictionaryKey: k) as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return v.hasPrefix("$(") ? "" : v          // 치환되지 않은 빌드 변수는 빈 값으로
    }
    static let DEFAULT_BASE = info("FoldAgentLLMBase").isEmpty ? "https://api.openai.com/v1" : info("FoldAgentLLMBase")
    static let DEFAULT_MODEL = "gpt-6.1-sol"        // README 현재 값 확인 후 Agent 가 조정해도 된다
    static let DEFAULT_REPLAN_MODEL = "gpt-6-astra"
    static let DEFAULT_REPLAN_FALLBACK = "gpt-6-sol"
    /// 홈 서버 폰 라우트(docs/server-contract/CONTRACT.md). 비우면 비서·스킬·위임 도구는 「설정 없음」
    static let DEFAULT_ASSISTANT_BASE = info("FoldAgentAssistantBase")
    /// 직접 도구(web_search·read_url·image_gen) 주소. 비우면 LLM 주소(base)를 쓴다
    static let DEFAULT_OAI_TOOL_BASE = info("FoldAgentOaiToolBase")
    /// 메일 확인 창에 보일 발신 주소 · 「내 메일로」의 받는 주소(비우면 되묻는다)
    static let MAIL_FROM_LABEL = info("FoldAgentMailFrom")
    static let MAIL_SELF = info("FoldAgentMailSelf")
    static let DEFAULT_OAI_TOOL_MODEL = "gpt-6.1-sol"
    static let DEFAULT_IOSCTL = "http://127.0.0.1:8200"

    static func str(_ k: String, _ def: String) -> String { (d.string(forKey: k)).flatMap { $0.isEmpty ? nil : $0 } ?? def }
    static func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) == nil ? def : d.bool(forKey: k) }
    static func int(_ k: String, _ def: Int) -> Int { d.object(forKey: k) == nil ? def : d.integer(forKey: k) }
    static func double(_ k: String, _ def: Double) -> Double { d.object(forKey: k) == nil ? def : d.double(forKey: k) }
    static func set(_ k: String, _ v: Any?) { d.set(v, forKey: k) }

    static var base: String { str("base", DEFAULT_BASE) }
    static var model: String { str("model", DEFAULT_MODEL) }
    static var replanModel: String { str("replanModel", DEFAULT_REPLAN_MODEL) }
    static var replanFallback: String { str("replanFallback", DEFAULT_REPLAN_FALLBACK) }
    static var oaiToolBase: String { str("oaiToolBase", DEFAULT_OAI_TOOL_BASE.isEmpty ? base : DEFAULT_OAI_TOOL_BASE) }
    static var oaiToolModel: String { str("oaiToolModel", DEFAULT_OAI_TOOL_MODEL) }
    static var assistantBase: String { str("assistantBase", DEFAULT_ASSISTANT_BASE) }
    static var iosctlBase: String { str("iosctlBase", DEFAULT_IOSCTL) }
    static var autoListen: Bool { bool("autoListen", false) }
    static var popupAutoListen: Bool { bool("popupAutoListen", true) }
    static var speakAnswers: Bool { bool("speak", true) }
    static var theme: String { str("theme", "system") }          // system | light | dark
    static var trashDays: Int { int("trashDays", 30) }
    static var showTests: Bool { bool("showTests", false) }
    static var llmTitles: Bool { bool("llmTitles", true) }
    static var askWay: Bool { bool("askWay", true) }
    static var chooseWaitSec: Int { max(3, min(60, int("chooseWaitSec", 10))) }
    static var continueWindowSec: Int { int("continueWindowSec", 60) }
    static var ttsRate: Double { double("ttsRate", 1.0) }
    static var ttsLength: String { str("ttsLength", "all") }
    static var sessionId: String? { d.string(forKey: "session") }
    static func setSessionId(_ id: String) { d.set(id, forKey: "session") }
}

// MARK: - 비밀값 (키체인 · 출력·로그 금지)

enum SecretName: String { case llmKey = "key", assistantToken, iosctlToken }

enum Secrets {
    private static func q(_ n: SecretName) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "kr.joonlab.foldagent", kSecAttrAccount as String: n.rawValue]
    }
    static func set(_ n: SecretName, _ v: String?) {
        SecItemDelete(q(n) as CFDictionary)
        guard let v, !v.isEmpty else { return }
        var a = q(n); a[kSecValueData as String] = Data(v.utf8)
        a[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(a as CFDictionary, nil)
    }
    static func get(_ n: SecretName) -> String? {
        var a = q(n); a[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(a as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    /// 로그·화면용: 끝 4자만
    static func tail(_ n: SecretName) -> String { get(n).map { "…" + String($0.suffix(4)) } ?? "없음" }
}

// MARK: - 기록 (안드로이드 records/RecordStore.kt 그대로)

struct RecordSummary: Identifiable, Hashable {
    let id: String
    var title: String
    var titleSource: String          // rule | llm | user
    var summary: String
    var source: String               // text | voice | popup | control | shortcut | adb | job
    var pinned: Bool
    var archived: Bool
    var trashedAt: Date?
    var created: Date
    var updated: Date
    var turns: Int
    var lastStatus: String           // ok | failed | stuck | limit | cancel | error | paused | running
    var lastRequest: String
    var lastTool: String
}

struct StepLine: Hashable, Codable { var tool: String; var summary: String }

struct ConfirmMark: Hashable { var question: String; var result: String /* ok|denied|timeout */; var t: Date }

/// 도구가 만든 첨부(계약 cc-capabilities §1-3). kind = image | file | link
struct Attachment: Hashable, Codable {
    var kind: String
    var title: String
    var url: String?                 // 홈맥 링크·웹 링크
    var localPath: String?           // Paths.files 기준 상대 경로(썸네일·열기·공유)
    var mime: String?
    var size: Int?
    var jobId: String?
}

/// 사용자가 요청과 함께 보낸 파일 — 이름·크기·홈맥 업로드 id 만
struct UserFile: Hashable, Codable {
    var title: String; var mime: String?; var size: Int?; var fileId: String?
    /// 올리기 전 사본(Paths.files 기준 상대 경로, 예: inbox/ab12cd34-이름.pdf). 기록에는 남기지 않는다
    var localPath: String? = nil
}

struct TurnCard: Identifiable, Hashable {
    var id: String { run }
    var run: String
    var title: String
    var request: String
    var final: String
    var status: String
    var t: Date
    var ms: Int
    var source: String
    var rating: Bool?
    var steps: [StepLine]
    var confirms: [ConfirmMark]
    var attachments: [Attachment] = []
    var userFiles: [UserFile] = []
}

enum Shelf { case active, archived, trash }

struct RecordFilter {
    var shelf: Shelf = .active
    var includeTests = false
    var query = ""
    var status: String? = nil
    var pinnedOnly = false
    var since: Date? = nil
}

enum RecordEvent { case changed(String), removed(String, toTrash: Bool), restored(String), purged([String], runs: Int), rebuilt }

/// 구현: Remote 갈래의 FileRecordStore. 디스크 형식은 안드로이드 FileRecordStore 와 같은 JSON(세션 v2·index.json)으로.
/// 모든 메서드는 동기·스레드 안전(내부 락). 무거우니 UI 는 Task.detached 등으로 메인 밖에서 부른다.
protocol RecordStore: AnyObject {
    func list(_ filter: RecordFilter) -> [RecordSummary]      // pinned 먼저, updated 내림차순
    func get(_ id: String) -> [TurnCard]?
    func trace(_ runId: String) -> URL?
    func currentId() -> String
    func select(_ id: String) throws                         // 작업 중 방이 아닌 곳으로 바꾸려 하면 throw
    func startNew() -> String
    func appendTurn(_ id: String, turn: JSON, source: String)
    func historyMessages(_ id: String) -> [JSON]              // 최근 3턴 도구 내역 그대로 + 그 앞은 「요청 → 결과」 요약
    func rate(_ runId: String, good: Bool)
    func applyGenerated(_ id: String, title: String?, summary: String?, turnRun: String?, turnTitle: String?)
    func rename(_ id: String, title: String)
    func pin(_ id: String, _ on: Bool)
    func archive(_ id: String, _ on: Bool)
    func delete(_ id: String)                                 // 휴지통으로
    func restore(_ id: String) -> String
    @discardableResult func purge(_ ids: [String]?, olderThanDays: Int) -> Int
    func rebuildIndex()
}

extension Notification.Name {
    /// object = RecordEvent (메인 스레드로 보낸다)
    static let recordsChanged = Notification.Name("fa.records.changed")
    /// 맡긴 일 결과가 방에 붙었을 때. userInfo["room"]
    static let jobLanded = Notification.Name("fa.jobs.landed")
}

enum Records {
    static var store: RecordStore!
    static func post(_ e: RecordEvent) {
        DispatchQueue.main.async { NotificationCenter.default.post(name: .recordsChanged, object: e) }
    }
}

// MARK: - 실행 상태 (Agent 가 쓰고 UI 가 읽는다 — 안드로이드 AgentService 의 listeners·status·confirm·choose 자리)

enum RunPhase: String { case idle, running, thinking, confirming, choosing, paused, done }

struct ConfirmRequest: Identifiable {
    let id = UUID()
    var title: String                 // 「보내기 전에 확인할게요」 · 원격이면 「🤖 맡긴 일」
    var question: String              // 무엇을·누구에게·내용 (자르지 않는다)
    var deadline: Date                // 기본 90초 (사용자 결정 2026-10-01)
    let resolve: (Bool) -> Void       // 한 번만 부른다. 시간 초과·정지·화면 닫힘 = false
}

enum ChoiceAnswer { case pick(Int), stop, reply(String), timeout }

struct ChoiceRequest: Identifiable {
    let id = UUID()
    var question: String
    var options: [(title: String, detail: String)]
    var recommended: Int
    var deadline: Date
    let resolve: (ChoiceAnswer) -> Void
    /// UI 가 「✎ 직접 답하기」를 열 때 부른다 → Agent 가 시한을 60초로 늘리고 RunState.choice.deadline 을 고친다(안드로이드 REPLY_WAIT)
    var extendForReply: (() -> Void)? = nil
}

struct RunResult: Hashable { var runId: String; var roomId: String; var final: String; var status: String; var at: Date }

/// 조작 서버(iosctl) 연결 상태 — 설정·상태 카드에 보인다
enum ServerLink: Equatable { case unknown, ok(version: String), noToken, unauthorized, down(String) }

@MainActor
final class RunState: ObservableObject {
    static let shared = RunState()
    @Published var phase: RunPhase = .idle
    @Published var roomId: String?
    @Published var runId: String?
    @Published var request = ""
    @Published var status = ""               // 상태 문장(패널 한 줄 — 「설정 › 일반 여는 중」)
    @Published var steps: [StepLine] = []
    @Published var startedAt: Date?
    @Published var targetApp: String?        // 지금 조작 중인 앱 번들
    @Published var longWriting: Int?         // 「✍️ 긴 글을 쓰는 중… n자」
    @Published var confirm: ConfirmRequest?
    @Published var choice: ChoiceRequest?
    @Published var lastResult: RunResult?
    @Published var server: ServerLink = .unknown
    @Published var listening = false         // 음성 입력 중(UI 가 쓴다)
    var busy: Bool { phase != .idle && phase != .done }
}

struct TaskMeta {
    var source = "text"              // text | voice | popup | control | shortcut | job | adb
    var roomId: String? = nil        // nil = 지금 이어 가는 방(RoomChoice 규칙)
    var userFiles: [UserFile] = []
    var noScreen = false             // 맡긴 일 이어가기(화면 도구가 필요하면 paused)
    var stt: JSON? = nil             // 음성 후보·신뢰도
    var test = false                 // 시험 실행(기본 목록에서 숨김)
}

/// 구현: Agent 갈래의 AgentHost. UI·Intents·JobWatcher 가 부른다. 전부 메인 스레드에서 불러도 된다.
@MainActor
protocol AgentControl: AnyObject {
    @discardableResult func start(_ task: String, meta: TaskMeta) -> Bool   // 이미 실행 중이면 false
    func cancel()
    func pause() -> Bool                      // ✋ 내가 할게 (사람 개입)
    func resume(note: String?)                // ▶ 이어서 (+ 💬 한 말)
    func rate(runId: String, good: Bool)
    func checkServer() async                  // RunState.server 갱신
    func handlePair(token: String)            // foldagent://pair?t=… → 키체인 + checkServer
}

enum Agents { @MainActor static var control: AgentControl! }

// MARK: - LLM (Agent 갈래 구현, Remote 갈래의 제목 짓기·맡긴 일 요약이 쓴다)

protocol LLM: AnyObject {
    /// 도구 없는 한 번 호출. model nil = Prefs.model
    func text(system: String, user: String, model: String?, timeout: TimeInterval) async throws -> String
}
enum LLMs { static var shared: LLM! }

// MARK: - 원격 도구 묶음 (Remote 갈래: 홈 비서 11개 · web_search/read_url/image_gen · 스킬/run/code_run/mcp/job/claude_task)

/// Agent 루프가 도구를 부를 때 넘기는 문맥
protocol ToolContext: AnyObject {
    var runId: String { get }
    var roomId: String { get }
    var request: String { get }
    var isCancelled: Bool { get }
    var userFiles: [UserFile] { get }
    /// 확인 게이트(카드 + 90초 · 거부/시간 초과 = false). 앱이 뒤에 있으면 Agent 가 앱을 앞으로 불러 묻는다
    func confirm(_ question: String, title: String) async -> Bool
    func addAttachment(_ a: Attachment)
    func status(_ s: String)
    func trace(_ event: JSON)               // runs jsonl 에 한 줄
}

protocol ToolPack: AnyObject {
    var names: Set<String> { get }
    /// OpenAI chat tools 형식 [{"type":"function","function":{name,description,parameters}}]
    var schemas: [JSON] { get }
    /// 시스템 프롬프트에 붙일 규칙(짧게)
    var prompt: String { get }
    /// 결과 = 모델에게 돌려줄 글. 실패도 글로(「실패: …」). 화면을 쓰지 않는다
    func call(_ name: String, _ args: JSON, _ ctx: ToolContext) async -> String
}

extension ToolPack {
    /// 단계 줄 요약(「일정 조회 · 이번 주 3건」). nil 이면 Agent 가 결과 첫 줄 50자로 적는다
    func summarize(_ name: String, _ args: JSON, _ outcome: String) -> String? { nil }
}

enum ToolPacks { static var all: [ToolPack] = [] }

// MARK: - 작은 도우미

enum Plain {
    /// 로그용: 첫 줄 80자 + 길이 (개인 정보가 로그에 안 남게 — 안드로이드 Plain.logHead)
    static func logHead(_ s: String) -> String {
        let first = s.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        return String(first.prefix(80)) + (s.count > 80 ? "…(\(s.count)자)" : "")
    }
}

func jsonString(_ o: Any) -> String {
    guard JSONSerialization.isValidJSONObject(o), let d = try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes]) else { return "{}" }
    return String(data: d, encoding: .utf8) ?? "{}"
}
func jsonParse(_ s: String) -> Any? { s.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } }
