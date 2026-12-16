# 폴드 에이전트 iPad 판 (ios/)

안드로이드 폴드 에이전트(`../app`)를 iPad 로 옮긴 SwiftUI 앱입니다. 말이나 글로 시키면 LLM 이 화면을 읽고 눌러 일을 끝냅니다.
다른 앱을 읽고 누르는 일은 같은 iPad 안에서 도는 **iosctl 조작 서버**(XCUITest 러너, `127.0.0.1:8200`)가 합니다. 이 조작 서버는 이 저장소에 들어 있지 않습니다(아래 **준비물**).

- iOS 17 이상 · 외부 패키지 없음 · Swift 약 1.2만 줄 · 시험한 기기는 iPad Air 13(M2), iPadOS 26
- 만든 날 2026-11-08. 설계와 결정은 [`DESIGN-iPad.md`](DESIGN-iPad.md), 설계 전에 잰 값은 [`Probe/RESULTS.md`](Probe/RESULTS.md)
- 홈 서버 도구(비서·스킬·job·위임)는 안드로이드와 같은 계약을 씁니다: [`../docs/server-contract/CONTRACT.md`](../docs/server-contract/CONTRACT.md)

## 폴더

| 경로 | 내용 |
|---|---|
| `FoldAgent/Contract/` | 여러 부분이 함께 쓰는 계약: 경로·설정(Prefs, 안드로이드와 같은 키)·키체인(Secrets)·기록 타입·RunState·ToolPack |
| `FoldAgent/App/` | 진입점, URL(`foldagent://pair` · `secret` · `ask` · `room/<id>`) |
| `FoldAgent/UI/` · `Voice/` | 홈·대화방·설정·빠른 입력·진행 줄·확인/선택 카드·창 안 테두리 빛. 창 폭 700pt 기준 2단/1단 · 기기 안 음성 입력·답 읽기 |
| `FoldAgent/Agent/` | 루프(`Agent.swift`)·도구·iPad 시스템 프롬프트·확인 게이트·재계획·본 화면 기억·사람 개입·무음 오디오·iosctl 클라이언트·화면 목록(`ScreenReader`) |
| `FoldAgent/Records/` | 작업 기록(안드로이드와 같은 JSON)·성공 경로·제목 |
| `FoldAgent/Remote/` | 홈 비서 12개·web_search/read_url/image_gen·스킬/run/code_run/MCP/job/claude_task·맡긴 일 감시·원격 확인·업로드 |
| `FoldAgentControls/` | 제어 센터 버튼 "폴드 에이전트에게 말하기"(iOS 18) |
| `knowledge/knowledge-ipad.md` | iPad 지식 노트 원본. 앱 리소스 사본은 `FoldAgent/Resources/knowledge-ipad.md` |
| `tools/ask.sh` | 실기 시험: 요청을 넣고 끝날 때까지 기다려 단계와 결과를 보인다. 기록은 `_data/runs/`(git 제외) |
| `tools/push-secret.sh` | `pair`(iosctl 토큰) · `assistant`(홈 서버 토큰, 표준 입력으로 받음). 값은 출력하지 않는다 |
| `Probe/` | 설계 전 검증용 시험 앱 FAProbe |

## 준비물

- 맥: Xcode(iOS 17 SDK 이상), [XcodeGen](https://github.com/yonaskolb/XcodeGen)
- iPad: 개발자 모드, 맥과 페어링
- 조작 서버 iosctl: iPad 에서 XCUITest 러너로 다른 앱의 화면을 읽고 누르는 별도 도구입니다. 제가 따로 만들어 쓰는 것이라 이 저장소에 넣지 않았습니다. 앱은 `POST http://127.0.0.1:8200/cmd`(헤더 `X-Iosctl-Token`)로 `tree`·`tap`·`type`·`swipe`·`shot`·`open`·`url` 같은 명령을 보냅니다. 클라이언트 쪽 모양은 `FoldAgent/Agent/Iosctl.swift` 를 보세요. 조작 서버가 없으면 화면 도구는 "조작 서버 연결 안 됨"으로 실패하고, 화면을 쓰지 않는 도구(비서·웹·스킬)는 그대로 됩니다.
- LLM: OpenAI 호환 `/v1/chat/completions`·`/v1/responses` 주소와 API 키

## 설정

빌드 설정의 기본값은 `Config.xcconfig` 에 있고, `project.yml` 이 Debug·Release 에 이 파일을 붙입니다. 개인 값은 레포에 넣지 않습니다. `Local.xcconfig.example` 을 `Local.xcconfig` 로 복사해 필요한 줄만 채우세요.

```
// ios/Local.xcconfig  (.gitignore 에 있음)
DEVELOPMENT_TEAM = XXXXXXXXXX
FOLDAGENT_ASSISTANT_BASE = https:/$()/<home-server-host>/api/phone
```

`Config.xcconfig` 끝의 `#include? "Local.xcconfig"` 가 이 파일을 읽습니다. `#include?` 는 파일이 없으면 건너뛰므로 `Local.xcconfig` 가 없어도 빌드됩니다. xcconfig 에서 `//` 는 주석이라 주소의 `//` 는 `/$()/` 로 적습니다. `project.yml` 의 `settings` 에 같은 키를 다시 쓰면 xcconfig 값을 덮어쓰니 그곳에는 두지 않습니다. 토큰과 API 키는 어느 파일에도 넣지 않고 앱 설정 화면에서 넣습니다(키체인에 저장).

| 빌드 설정 | 기본값 | 뜻 |
|---|---|---|
| `DEVELOPMENT_TEAM` | (비어 있음) | 자기 Apple 개발 팀 ID. `Local.xcconfig` 에만 적는다 |
| `FOLDAGENT_LLM_BASE` | `https://api.openai.com/v1` | OpenAI 호환 LLM 주소 |
| `FOLDAGENT_ASSISTANT_BASE` | (비어 있음) | 홈 서버 `/api/phone` 주소. 비우면 비서·스킬·위임 도구는 "설정 없음" |
| `FOLDAGENT_OAI_TOOL_BASE` | (비어 있음) | 직접 도구 주소. 비우면 LLM 주소 |
| `FOLDAGENT_MAIL_FROM` | (비어 있음) | 메일 확인 창에 보일 발신 주소 |
| `FOLDAGENT_MAIL_SELF` | (비어 있음) | 받는 사람 없이 "내 메일로 보내 줘"라고 했을 때 보낼 주소. 비우면 되묻는다 |

번들 ID 는 `kr.joonlab.foldagent`(확장 `kr.joonlab.foldagent.controls`)입니다. 자기 팀으로 서명할 때 번들 ID 가 겹치면 `project.yml` 에서 바꿉니다.

모델 이름은 빌드 설정이 아니라 앱 설정 화면의 **모델** 칸에서 바꿉니다. 기본값(`Contract.swift` 의 `Prefs.DEFAULT_*`)은 제가 쓰는 OpenAI 호환 프록시가 받는 이름이니, 다른 OpenAI 호환 엔드포인트를 쓰면 그곳이 받는 이름으로 바꾸세요.

## 빌드·설치

```bash
cd ios && xcodegen generate
# 시뮬레이터(서명 없이)
xcodebuild -project FoldAgent.xcodeproj -scheme FoldAgent -sdk iphonesimulator -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
# 실기
xcodebuild -project FoldAgent.xcodeproj -scheme FoldAgent -destination "id=<iPad UDID>" -derivedDataPath build -allowProvisioningUpdates build
xcrun devicectl device install app --device <iPad UDID> build/Build/Products/Debug-iphoneos/FoldAgent.app
```

시뮬레이터 QA 인자(DEBUG): `-qaSeed 1`(가짜 기록) · `-qaState running|confirm|choose|paused|done` · `-qaServer ok|notoken|unauthorized|down` · `-qaScreen settings|trash|archived|room|search` · `-qaQuick ask|reply|note` · `-qaWidth <pt>` · `-qaRemoteSelfTest 1`(기록·원격 읽기 자가 시험 → `files/selftest.json`).

## 쓰는 법

```bash
iosctl ipad serve                                  # 조작 서버
ios/tools/push-secret.sh pair                      # serve 마다 바뀌는 토큰을 앱 키체인에
pbpaste | ios/tools/push-secret.sh assistant       # 홈 서버 토큰(앱을 지우면 다시)
UDID=<iPad UDID> ios/tools/ask.sh "설정에서 배터리 상태 알려 줘"   # 시험(시험 방은 목록 "시험" 칩에만 보인다)
```

iPad 에서는 앱 입력줄에 쓰거나 🎙 를 누르고, 제어 센터 버튼(제어 센터 편집 › 컨트롤 추가 › 폴드 에이전트)이나 하드웨어 키보드 ⌘K(빠른 입력)·⌘N·⌘.(정지)·⌘, 를 씁니다.
iPadOS 창 모드에서 폴드 에이전트를 옆 창으로 두면 다른 앱을 조작하는 동안 진행 줄·정지·확인 카드가 보입니다. 전체 화면이면 확인이 필요할 때 앱이 앞으로 오고, 답하면 대상 앱으로 돌아갑니다.

## 실기 시험 (2026-11-08)

| # | 요청 | 결과 | 단계 · 시간 |
|---|---|---|---|
| 1 | 설정에서 배터리 상태 | 성공 | 2 · 17초 |
| 2 | Safari 로 검색하고 첫 결과 요약 | 성공 | 6 · 54초 |
| 3 | 메모에 새 시험 메모(제목·본문) | 성공 | 3 · 23초 |
| 4 | 사진 › 최근 스크린샷 3장으로 새 앨범 | 성공(이름 입력 창은 look + 좌표 탭, 확인 2번) | 15 · 167초 |
| 5 | 시험 메모 삭제 → 확인 카드에서 취소 | 의도대로 거부 | 5 · 46초 |
| 6 | 이번 주 남은 내 일정(홈 비서) | 성공 | 1 · 15초 |
| 7 | 웹에서 오늘 날씨 한 줄 | 성공(출처 링크 카드 2개) | 1 · 22초 |
| 8 | 실행 중 앱을 열고 ✋ → ▶ 이어서 | 성공(고친 뒤) | 6 · 138초 |
| 9 | 📎 사진 1장 첨부 → "이 사진에 뭐가 있어?" | 성공(look 에 `files` 를 넣은 뒤) | 1 |
| 10 | code_run "1~1000 소수 개수" | 성공(168개) | 1 · 9초 |

앱이 뒤로 간 채 가장 긴 167초 실행이 끝까지 돌았습니다(실행 중 무음 오디오). 끄면 17~30초에 멈춥니다(`Probe/RESULTS.md`).

## 아직 확인 못 한 것

- 음성 인식 정확도, 답 읽기와 무음 오디오가 함께 끊기지 않는지
- 제어 센터 버튼, 방법 고르기 카드의 실기 화면(시뮬레이터 QA 캡처만 확인)
- 창이 겹칠 때 조작 서버의 "앞 앱" 판정이 맨 위 창과 다를 수 있습니다. `open_app` 으로 대상을 정하면 문제가 없었습니다.
- 조작 서버는 명령을 하나씩 처리합니다. 맥에서 시험 명령을 자주 보내면 앱 요청이 12초 시간 초과로 실패합니다.
- 사진 고르기·이름 입력처럼 별도 프로세스 창은 화면 목록이 비어 look + 좌표 탭으로 하고, 매번 확인 카드가 뜹니다.

## iPad 에서 빠진 것

다른 앱 위 오버레이·테두리 빛, 알림·문자 읽기, 시스템 설정 직접 쓰기, 손전등(iPad Air 에 없음), 화면 잠금, 삼성 노트 전용 절차, 클립보드 읽기(맥 유니버설 클립보드가 붙어서 뺐습니다). 표는 `DESIGN-iPad.md` §4·§6 에 있습니다.
조작 서버가 맥에 매여 있어서, 맥이 잠들거나 serve 가 끝나면(30분 동안 명령이 없으면 스스로 끝남) 화면 도구가 "조작 서버 연결 안 됨"으로 실패합니다.

## 보안 제보

보안 문제는 GitHub 저장소의 Security 탭 → Report a vulnerability(비공개 제보)로 알려 주세요.
