# 폴드 에이전트 (fold-agent)

말로 시키면 폰이 스스로 앱을 열고, 누르고, 결과를 말해 주는 안드로이드 에이전트 앱.

> **English** — fold-agent is a Claude Code–style agent that runs on the phone: an accessibility service reads the screen, on-device speech recognition takes the request, and an LLM tool loop taps, types and scrolls until the job is done.
> Every irreversible action goes through a confirm gate decided by code, not by the model; when the agent gets stuck it re-plans, and a human can take over mid-run and hand back.
> Optional home-server tools add calendar/mail/memory, a policy-gated skill runner, and delegation to a headless Claude Code — with each side effect confirmed on the phone.

동작 확인: Galaxy Z Fold8 (Android 17) · macOS 26

![폴드 에이전트 구성 — 펼친 화면·커버 화면과 맥](docs/images/hero.png)
화면은 설명용 목업입니다.

## 왜 만들었나

저는 10년 가까이 아이폰을 쓰다가 Galaxy Z Fold8 로 옮겼습니다. 맥과 폰 사이에서 필요한 연동을 하나씩 직접 만들고 있는데, 폴드 에이전트는 그중 가장 큰 프로젝트입니다.

출발은 「맥에서 Claude Code 를 쓰듯이, 폰 안에서도 에이전트가 앱을 직접 만지게 할 수 있나?」라는 질문이었습니다. 안드로이드는 접근성 서비스로 화면 트리를 읽고 대신 누를 수 있어서, 여기에 음성 입력과 LLM 도구 루프를 붙였습니다. 사흘 동안 Claude Code 와 함께 만들었고 원래 저장소의 커밋은 200개였습니다. 지금도 제 폰에 설치해 매일 씁니다.

## 실제로 이렇게 씁니다

![커버 화면에서 에이전트가 메시지 앱을 열어 목록을 읽는 중 — 가장자리 빛과 진행 패널](docs/images/scenes/01-cover-voice-task.jpg)
맥으로 문서를 쓰다가 폰에 「민지가 보낸 장보기 목록 노트로 정리해 줘」라고 말하면, 접힌 폰이 직접 메시지 앱을 열어 읽고 진행 패널로 몇 단계째인지 보여 줍니다.

![펼친 화면에 홈 서버 Claude Code 의 파일 쓰기 확인 카드가 뜬 모습](docs/images/scenes/02-open-remote-confirm.jpg)
회의 메모 요약을 홈 서버 Claude Code 에 맡기면, 파일을 쓰기 직전에 쓸 내용 원문이 폰에 뜨고 제가 허용해야 진행됩니다.

![맥 터미널의 dev.sh ask 출력과 펼친 폰의 같은 대화방](docs/images/scenes/03-mac-dev-ask.jpg)
만드는 동안에는 맥에서 `./dev.sh ask` 로 말하듯 요청을 보내고, 터미널의 단계 로그와 폰의 대화방 기록을 나란히 맞춰 봅니다.

책상 사진은 AI로 만든 배경이고, 화면은 설명용 목업을 합성했습니다.

## 스크린샷

![확인 게이트 — 일정 만들기 확인과 홈 서버 Claude Code 의 원격 확인](docs/images/confirm.png)
화면은 설명용 목업입니다.

![사람 개입 — 넘겨받아 조작한 뒤 이어서](docs/images/hitl.png)
화면은 설명용 목업입니다.

![방법 고르기 · 격리 코드 실행 · 맡긴 일 알림](docs/images/tools.png)
화면은 설명용 목업입니다.

## 기능

**폰 안에서 도는 에이전트**
- 음성(온디바이스 인식) 또는 글로 요청 → 접근성 트리를 읽고 → LLM 이 도구를 골라 → 탭·입력·스크롤·스와이프 → 결과를 글과 음성으로. 「설정에서 배터리 잔량」은 5단계 15초였습니다.
- 접근성 클릭을 「성공」이라 하고 무시하는 앱이 있어서, 화면이 안 바뀌면 좌표 탭으로 다시 누르고 같은 동작 반복을 감시합니다.
- 기기 도구 20여 개: 알람·타이머·스톱워치(`alarms` 로 알람 여러 개를 한 번에 켜고 끄기), 손전등·음량·밝기·방해금지, `quick_toggle`(블루투스·자동 회전·NFC·절전·다크), 스크린샷·영역 캡처(`capture`), 삼성 노트 쓰기·이어쓰기(`write_note`), 사진 공유(`share_images`), 클립보드, 지오코더, 화면을 비전 모델로 보기(`look`), 알림·문자 읽기, 설정값 읽기·쓰기(`system_setting`, 쓰기는 허용 목록 3키만), 화면 트리에 안 잡히는 시스템 팝업 버튼을 `look` 사진 좌표로 누르는 `tap_point`(늘 확인을 받음). 와이파이·비행기 모드·데이터 끄기는 일부러 넣지 않았습니다.
- 문서나 메일 본문처럼 긴 글을 쓰는 모델 호출은 스트리밍으로 받습니다. 예전에는 60초에서 끊겨 같은 요청을 세 번 다시 보냈는데, 지금은 조각 사이 45초·전체 420초까지 기다리고 300자를 넘기면 패널에 「긴 글을 쓰는 중」을 보입니다.

**확인 게이트**
- 발송·결제·삭제처럼 되돌릴 수 없는 동작은 **실행 버튼을 누르는 순간** 확인을 받습니다. 처음엔 화면에 「송금」 글자만 보여도 물었는데, 48종 대상으로 비교한 뒤 지금 방식으로 바꿨습니다.
- 비서 도구의 쓰기 동작은 모델 판단과 무관하게 도구 종류만 보고 무조건 묻습니다. 90초 무응답은 거부입니다(40초일 때 카드를 자주 놓쳐 늘렸습니다). 확인 대기 중에는 화면 가장자리 빛이 호박색으로 바뀝니다.

**폰 지식 베이스** (`knowledge/`)
- 앱별 요령·검증된 딥링크·설정 바로가기·별칭을 시스템 프롬프트에 넣습니다. 제 폰에서 쇼핑 앱 검색이 6단계 38초 → 2단계 14초, 내비 검색이 25단계 실패 → 2단계가 됐습니다. 공개본에는 개인 정보를 뺀 일반 앱 요령 17개만 넣었고, `tools/build_knowledge.py` 로 자기 폰 인벤토리에서 다시 만들 수 있습니다.

**막히면 재계획**
- 같은 화면을 다시 보거나 진척이 없으면 한 번 물러나 「본 것 → 가설 → 다음 전략」을 새로 세웁니다(최대 2회). 본 화면은 한 줄로 기억하고, 민감 앱은 이름과 항목 수만 남깁니다. 「충전 중 화면 켜기」가 16단계 헤매다 취소되던 것이 1단계가 됐습니다. 분석은 [`docs/design/reasoning/`](docs/design/reasoning/).

**화면과 기록**
- 핀치 인 제스처(Good Lock Home Up 에서 설정)로 부르는 빠른 입력 팝업, 일하는 동안 숨쉬는 붉은 테두리 빛(터치 통과, 캡처 때 숨김), 떠 있는 진행 패널(정지·끌어 옮기기·탭하면 대화방).
- 채팅식 작업 기록(멀티턴, 이어하기, 보관·휴지통), 폴드 자세별 배치(커버 세로/가로·펼침 2칸·테이블톱), 펼친 화면 2칸 모두 읽기.
- 실행 중에 대화방을 열면 에이전트가 화면 도구를 쓰기 직전에 기다립니다(방을 나가거나 ▶ 를 누를 때까지, 최대 2분). 빠른 입력 팝업으로 시킨 실행도 방에 요청과 지난 단계가 처음부터 보입니다.

**사람 개입(HITL)**
- 헤맬 때 「내가 할게」로 넘겨받아 몇 번 누르거나 말로 알려 주고 「이어서」를 누르면, 처음부터가 아니라 그 화면에서 이어 갑니다. 누른 것·화면 전환·말한 것을 요약해 모델에 넘깁니다(비밀번호 칸 입력은 기록하지 않음).

**홈 서버 도구(선택)** — [`docs/server-contract/`](docs/server-contract/)
- 비서 도구 12개: 일정·브리핑·메일·기억 조회와 게이트를 거치는 일정 생성/고치기/삭제·메일 발송/답장·기억 추가. 일정은 지우고 다시 만들지 않고 `event_update` 로 바꿀 칸만 고칩니다. 메일에는 글 파일(.md·.txt·.csv, 3개·합계 300KB)을 붙일 수 있습니다.
- 스킬·MCP 게이트웨이: 폰 모델이 스킬 문서를 찾아 읽고(`skill_search`·`skill_view`) 홈 서버에서 argv 로 실행(`run`). 판정은 서버 정책 파일이 하고 확인 창에는 실행할 명령 원문이 뜹니다. 웹 검색·링크 읽기·그림 생성은 LLM 주소(또는 따로 준 직접 도구 주소)로 바로, 계산은 네트워크 없는 격리 컨테이너(`code_run`).
- 오래 걸리는 일은 job 으로 맡기고 끝나면 알림 → 맡긴 대화방에 결과. 방법이 여럿이면 먼저 고르게 하는 카드(`choose_way`).
- Claude Code 위임(`claude_task`): 홈 서버의 헤드리스 Claude Code 가 부작용이 있는 도구를 쓸 때마다 폰에 원문 확인 카드가 뜹니다.
- 홈 서버는 제 개인 인프라에 묶여 있어 공개하지 않았습니다. 대신 API 계약서와 가짜 응답을 주는 목 서버(`mock_server.py`)를 넣었습니다.

**iPad 판(`ios/`, 2026-11-08)**
- 같은 에이전트를 SwiftUI 로 옮긴 iPad 앱입니다. 다른 앱을 읽고 누르는 일은 같은 iPad 에서 도는 XCUITest 조작 서버(iosctl, 이 저장소에 없음)가 맡습니다. 빌드·설정·빠진 기능은 [`ios/README.md`](ios/README.md).

## 구조

```mermaid
flowchart LR
  subgraph Phone["폴드8 — 앱 kr.joonlab.foldagent"]
    Voice["음성 입력<br/>온디바이스 인식"] --> Loop["Agent 루프<br/>Agent.kt"]
    Popup["빠른 입력 팝업·대시보드"] --> Loop
    Loop <-->|"화면 트리·탭·입력"| A11y["접근성 서비스<br/>AgentService"]
    Loop --> Gate["확인 게이트<br/>오버레이 카드"]
    Loop --> Replan["재계획·본 화면 기억"]
    Loop --> Tools["기기 도구<br/>알람·캡처·노트·설정…"]
    KB["지식 베이스<br/>knowledge/"] --> Loop
    Glow["가장자리 빛·진행 패널<br/>사람 개입"] --- Loop
  end
  Loop <-->|"OpenAI 호환 /v1<br/>도구 호출"| LLM["LLM 엔드포인트"]
  Loop <-->|"https /api/phone<br/>Bearer 토큰"| Home["홈 서버(선택·비공개)<br/>비서 도구·스킬 정책·job"]
  Home --> CC["헤드리스 Claude Code<br/>권한 요청 → 폰 확인"]
  Mac["맥: dev.sh·tools/"] -.->|"adb 빌드·설치·로그·지식 반영"| Phone
```

| 경로 | 내용 |
|---|---|
| `app/src/main/java/kr/joonlab/foldagent/` | 앱 전체. `Agent.kt`(루프·도구) · `AgentService.kt`(접근성) · `Replanner.kt` · `SeenScreens.kt` · `Hitl.kt` · `Overlay.kt`·`EdgeGlow.kt` · `AssistantTools.kt`·`CapTools.kt`·`OaiTools.kt` · `jobs/` · `records/` · `ui/`(Compose) |
| `knowledge/` | 폰 지식 베이스 샘플(일반 앱 요령·딥링크·별칭) |
| `tools/` | 맥 쪽 스크립트: 인벤토리 수집·UI 캡처·딥링크 검증·지식 빌드·실행 기록 분석 |
| `dev.sh` | 빌드·무선 설치·권한 부여·말로 시험(`ask`)·로그 수거 |
| `docs/design/` | 설계 문서(UI·기록·추론 유연화 조사). 앱 코드 주석이 가리키는 § 번호의 원문 |
| `docs/server-contract/` | 홈 서버 API 계약서와 목 서버 |
| `docs/JOURNEY.md` | 사흘 동안의 개발 흐름 요약 |

## 준비물

- 폰: Android 11 이상(minSdk 30). 확인은 Galaxy Z Fold8 · One UI 9 에서만 했습니다. 개발자 옵션의 무선 디버깅
- 맥(또는 빌드 머신): JDK 21, Android SDK(compileSdk 36), `adb`
- LLM: OpenAI 호환 `/v1/chat/completions`·`/v1/responses` 를 주는 엔드포인트와 API 키. 도구 호출을 지원하는 모델이어야 합니다
- (선택) 홈 서버: `docs/server-contract/CONTRACT.md` 를 만족하는 https 서버
- (선택) 빠른 입력 팝업 제스처: Good Lock Home Up 의 멀티핑거 제스처에 「에이전트 빠른 입력」을 연결

## 설치

```bash
git clone https://github.com/joonlab/fold-agent.git && cd fold-agent
cp config.example.properties local.properties     # sdk.dir 과 필요한 줄만 채운다

./dev.sh pair <폰IP:페어링포트> <6자리 코드>          # 처음 한 번(무선 디버깅)
./dev.sh connect <폰IP:포트>
./dev.sh run                                       # 빌드 → 설치 → 접근성 연결 확인 → 실행
./dev.sh grant                                     # 마이크·접근성·밝기·방해금지·WRITE_SECURE_SETTINGS
./dev.sh push-knowledge                            # knowledge/ 를 폰으로
```

`grant` 는 민감한 권한(화면 읽기·대신 조작)을 켭니다. 무엇을 켜는지 `dev.sh` 를 먼저 읽어 보세요. 알림 읽기·문자 읽기·연락처는 필요할 때 폰 설정에서 따로 허용합니다.

설치한 뒤 앱 설정 화면에서 LLM API 키를, 홈 서버를 쓴다면 홈 서버 주소와 토큰을 넣습니다. 키와 토큰은 폰의 앱 저장소에만 남고 로그·기록에는 쓰지 않습니다.

말로 시험하기:

```bash
./dev.sh ask "배터리 몇 퍼센트야"      # 요청을 보내고 끝날 때까지 단계·결과만 출력
```

## 설정

빌드할 때 들어가는 값입니다. 우선순위는 gradle 속성(`-Pfoldagent.llmBase=…`) > 환경변수(`FOLDAGENT_LLM_BASE`) > 루트 `local.properties` > 기본값. 예시는 [`config.example.properties`](config.example.properties).

| 키 | 기본값 | 뜻 |
|---|---|---|
| `foldagent.llmBase` | `https://api.openai.com/v1` | OpenAI 호환 LLM 주소(앱 설정에서도 바꿀 수 있음) |
| `foldagent.model` | `gpt-5.6-sol` | 화면 조작 루프 모델 |
| `foldagent.replanModel` / `foldagent.replanFallback` | `gpt-6-astra` / `gpt-6-sol` | 재계획 모델과 30초 대체 모델 |
| `foldagent.oaiToolModel` | `gpt-6.1-sol` | web_search·read_url·image_gen 모델. 예전 기본값 gpt-5.5 는 은퇴해, 그 값으로 저장된 설정은 새 기본값으로 돌린다 |
| `foldagent.oaiToolBase` | (비어 있음) | 직접 도구 주소. 비우면 `llmBase`. 빌트인 툴(web_search·image_generation)을 지우는 프록시 뒤라면 그 툴을 살려 두는 주소를 따로 준다 |
| `foldagent.assistantBase` | (비어 있음) | 홈 서버 `/api/phone` 주소. 비우면 비서·스킬·위임 도구는 「연결 설정 없음」 |
| `foldagent.trustedHostSuffix` | (비어 있음) | 디버그 인텐트로 홈 서버 주소를 바꿀 때 허용할 호스트 접미사 |
| `foldagent.mailFrom` | (비어 있음) | 메일 확인 창에 보일 발신 주소 |
| `foldagent.mailSelf` | (비어 있음) | 받는 사람 없이 「내 메일로 보내 줘」라고 했을 때 보낼 본인 주소. 비우면 에이전트가 주소를 되묻는다 |

### 모델 이름 바꾸기

기본 모델 이름(`gpt-5.6-sol`, `gpt-6.1-sol` 등)은 제가 쓰는 OpenAI 호환 프록시가 받는 이름입니다. OpenAI 호환 엔드포인트(`/v1/chat/completions`·`/v1/responses`)라면 어느 것이든 쓸 수 있으니, 그 엔드포인트가 받는 모델 이름으로 바꿔 쓰세요. 바꾸는 곳은 다음과 같습니다.

- 빌드 전: 루트 `local.properties` 의 `foldagent.model`, `foldagent.replanModel`, `foldagent.replanFallback`, `foldagent.oaiToolModel`. 같은 이름의 gradle 속성이나 환경변수(`FOLDAGENT_MODEL` 등)로 줘도 됩니다.
- 설치 뒤: 앱 설정 화면의 **모델** 칸(화면 조작 루프 모델)과 **엔드포인트** 칸. 재계획·직접 도구 모델은 빌드 설정으로만 바꿉니다.
- iPad 판: 앱 설정 화면의 **모델** 칸. 기본값은 `ios/FoldAgent/Contract/Contract.swift` 의 `Prefs.DEFAULT_*` 에 있습니다.

화면 조작·재계획 모델은 도구 호출(function calling)을 지원해야 합니다. 직접 도구 모델은 `/v1/responses` 의 `web_search`·`image_generation` 도구를 받아야 합니다.

### iPad 판 서명(팀 ID)

Apple 개발 팀 ID 는 저장소에 넣지 않습니다. `ios/Local.xcconfig` 를 만들어 `DEVELOPMENT_TEAM = XXXXXXXXXX` 한 줄을 적으세요(`ios/Local.xcconfig.example` 참고). 이 파일은 `.gitignore` 에 있습니다. `ios/project.yml` 이 붙이는 `ios/Config.xcconfig` 가 이 파일을 선택 포함(`#include?`)하므로, 파일이 없어도 빌드는 그대로 됩니다. 내 서버 주소 같은 다른 개인 빌드 값(`FOLDAGENT_*`)도 같은 파일에 적습니다. 자세한 것은 [`ios/README.md`](ios/README.md).

## 보안 모델

이 앱은 접근성 권한으로 다른 앱의 화면을 읽고 대신 누릅니다. 권한이 큰 만큼 무엇을 어디서 막는지 적어 둡니다.

### 접근성 서비스가 하는 일

`app/src/main/res/xml/agent_service.xml` 에 선언한 범위입니다.

| 권한·플래그 | 쓰는 곳 |
|---|---|
| `canRetrieveWindowContent`, `flagRetrieveInteractiveWindows`, `flagIncludeNotImportantViews` | 지금 화면의 접근성 트리를 읽어 모델에 넘긴다 |
| `canPerformGestures` | 탭·스와이프·좌표 탭 |
| `canTakeScreenshot` | 트리가 빈약한 화면에서 `look`(스크린샷 비전) |
| `flagInputMethodEditor` | 입력칸에 글 넣기 |

- 서비스는 사용자가 요청을 보냈을 때만 화면을 읽고 조작합니다. 요청이 없을 때는 마지막 접근성 이벤트 시각만 기록하고 화면 내용을 모으지 않습니다. 실행 중 사람이 직접 조작하는 동안에는 그 조작(누른 항목 등)을 모아 에이전트에게 알려 줍니다.
- 읽은 화면은 요청한 LLM 엔드포인트로 갑니다. 금융·인증 화면이 들어간 요청은 그 화면 내용이 LLM 에 보내진다는 뜻입니다.
- 알림 읽기(`NotifyListener`)는 본문을 메모리에만 최대 200건 두고 디스크·로그에 쓰지 않습니다.
- 두 서비스 모두 시스템만 붙을 수 있는 `BIND_ACCESSIBILITY_SERVICE`·`BIND_NOTIFICATION_LISTENER_SERVICE` 권한으로 묶여 있어 다른 앱이 직접 부를 수 없습니다.

### 실행 전 확인 창

되돌리기 어려운 동작은 사용자가 확인 창에서 승인해야 실행됩니다. 90초 안에 답이 없으면 거부로 칩니다.

- **화면 조작**: 모델이 `irreversible` 로 표시한 동작과, 누를 버튼 이름이 보내기·결제·삭제 같은 실행 버튼으로 판정된 동작(`Agent.isRiskyAction`)에 확인 창을 띄웁니다. 둘 중 하나라도 걸리면 띄웁니다.
- **홈 서버 비서 도구**: 쓰기 도구(`AssistantTools.GATED`: 메모 추가, 일정 만들기·고치기·지우기, 메일 보내기·답장)는 모델 인자와 상관없이 늘 확인 창을 거칩니다. 승인하면 `confirmId`(UUID)를 붙여 보내고, 서버는 같은 `confirmId` 를 두 번 실행하지 않습니다. 폰은 쓰기 요청을 재시도하지 않습니다.
- **스킬·명령 실행·MCP 도구**: 승인 여부는 서버 정책이 정합니다. 확인이 필요하면 서버가 정규화한 요청의 해시 `confirmToken` 을 함께 줍니다. 폰은 서버가 준 원문을 그대로 확인 창에 보이고, 승인하면 같은 요청에 `confirmId` 와 `confirmToken` 을 붙여 다시 보냅니다. 서버는 해시를 다시 계산해 다르면 거부합니다. 그래서 확인 창에 보인 요청만 실행됩니다. 자세한 규칙은 [`docs/server-contract/CONTRACT.md`](docs/server-contract/CONTRACT.md).

### LLM 키와 홈 서버 토큰

- 앱 설정 화면에서 넣고, 앱 전용 저장소(`SharedPreferences` 의 `agent.xml`, `MODE_PRIVATE`)에 암호문으로만 둡니다. 소스·빌드 설정에는 넣지 않습니다.
- 암호화는 Android Keystore 의 AES-256 키로 AES/GCM 을 씁니다(`KeystoreBox.kt`). 키는 Keystore 밖으로 나오지 않고, 추가 라이브러리는 쓰지 않습니다. 저장 규칙은 `SecretStore.kt` 에 있습니다.
- 예전 버전이 평문으로 저장한 키·토큰은 앱을 처음 열 때(또는 처음 읽을 때) 암호문으로 옮기고 평문을 지웁니다. 암호화에 실패하면 평문을 지우지 않고 다음에 다시 옮깁니다. 새로 저장할 때 암호화에 실패하면 평문으로 대신 저장하지 않고 설정 화면에 실패를 알립니다.
- 로그·작업 기록·trace 에는 쓰지 않습니다. 디버그 로그에 남기는 것은 토큰 끝 4자뿐입니다.
- 이 파일은 Android 백업과 기기 이전에서 뺍니다(`res/xml/data_extraction_rules.xml`, `res/xml/backup_rules.xml`). Keystore 키는 기기 밖으로 옮겨지지 않으므로 새 폰에서는 키를 다시 넣어야 합니다.
- 암호화는 저장 파일을 그대로 꺼내 가는 경우를 막습니다. 루팅된 기기에서 앱 프로세스 안의 코드가 실행되면 복호화된 값을 읽을 수 있습니다.
- 홈 서버 주소는 `https://` 만 받습니다.

### 외부에서 들어오는 인텐트

`MainActivity`(런처)와 `QuickAskActivity`(런처·공유 시트)는 다른 앱이 열 수 있어야 하므로 exported 입니다. 그래서 다른 앱도 extra 를 실어 이 화면을 열 수 있습니다. 다음처럼 막습니다.

- **디버그 전용 진입점**: adb 시험용 extra(`cmd` 로 요청 보내기, `cancel`, `assistantToken`·`assistantBase` 로 홈 서버 설정 바꾸기, `screen`·`posture` 등)는 `BuildConfig.DEBUG` 빌드에서만 받습니다. 릴리스 빌드에서는 `MainActivity.handle()` 첫머리에서 `MainActivity.DEBUG_EXTRAS` 목록의 extra 를 모두 지우고, 각 분기에서도 `BuildConfig.DEBUG` 를 다시 확인합니다. 빠른 입력의 `text`(입력칸 채우기)도 디버그 빌드에서만 받습니다. `dev.sh say`·`dev.sh ask`·`tools/bench.sh` 는 디버그 APK 에서만 동작합니다.
- **앱이 만든 인텐트 확인**: 실행을 시작하는 「이어서 하기」 알림(`continueTask`), 원격 확인 창을 여는 알림(`askJob`), 답하기 창(`chooseReply`)은 앱이 인텐트를 만들 때 `IntentGuard.sign` 으로 설치마다 만든 32바이트 난수를 붙입니다. 받는 쪽은 `IntentGuard.verify` 로 확인하고, 없거나 다르면 실행하지 않습니다(방만 열거나 무시). 이 값은 앱 전용 저장소에만 있습니다.
- **공유 시트**: 공유받은 글과 파일은 입력칸과 첨부 칩에만 들어갑니다. 사용자가 보내기를 눌러야 실행됩니다.
- **화면 이동만 하는 extra**(`openRoom`, `showChat`)는 릴리스에서도 받습니다. 대화방을 여는 것 말고는 하는 일이 없습니다.
- 최근 앱 목록에서 되살아난 옛 인텐트는 명령으로 치지 않습니다.

`app/src/test/.../IntentSecurityTest.kt` 가 소스와 매니페스트를 읽어 이 규칙을 검사합니다. MainActivity 가 읽는 extra 가 시험용이나 릴리스용 목록에 없는 경우, `run(` 호출이 `BuildConfig.DEBUG` 나 `IntentGuard` 확인 없이 불리는 경우, 보호 대상 extra 를 표 없이 보내는 경우, 허용 목록 밖의 컴포넌트가 exported 인 경우, 키 파일이 백업 제외 목록에 없는 경우에 실패합니다.

보안 문제는 GitHub 저장소의 Security 탭 → Report a vulnerability(비공개 제보)로 알려 주세요.

## 알려진 한계

- **확인한 기기는 하나뿐입니다.** Galaxy Z Fold8 · One UI 9 에서만 돌려 봤습니다. 지식 베이스와 일부 도구(삼성 노트 쓰기, 커버 화면 판정, 설정 키)는 삼성 기기를 가정합니다.
- **접근성으로 못 읽는 앱이 있습니다.** 금융·보안 앱은 화면을 가리기도 하고, 트리가 빈약한 앱에서는 좌표 탭과 `look`(스크린샷 비전)에 기대서 느리고 덜 정확합니다.
- **LLM 을 매 단계 부릅니다.** 간단한 요청도 수 초~수십 초 걸리고, 종량제 API 를 쓰면 비용이 듭니다. 저는 구독 기반 프록시를 써서 따로 비용을 재지 않았습니다.
- **홈 서버 기능은 이 저장소만으로는 안 됩니다.** 계약서와 목 서버만 있고 실제 서버는 공개하지 않았습니다. 목 서버는 http 라서 폰에 붙이려면 앞에 TLS 프록시가 필요합니다.
- 런처 아이콘 누름이 사람 개입 기록에 클릭으로 잡히지 않습니다. 펼친 화면 가로 자세에서 패널 끌기는 시험하지 않았습니다.
- 26MB 이상 파일 업로드는 413 이 아니라 연결 오류로 끝납니다. 위임 경로의 유료 호출에는 아직 예상 비용 표시가 없습니다.
- 자동화된 테스트는 기기 없이 도는 골든 테스트 11개(확인 게이트 판정 등 순수 로직), 보안 규칙 검사 8개(`IntentSecurityTest`), 키 저장 규칙 검사 11개(`SecretStoreTest`, 암호화는 가짜로 바꿔 검사)뿐입니다. `tools/verify.sh` 로 돌립니다. 나머지 검증은 실기(adb 로 요청을 보내고 기록을 확인)로 했습니다.
- 공개본 빌드(`assembleDebug`)와 골든 테스트는 맥에서 확인했지만, 공개본 APK 를 폰에 올려 다시 돌려 보지는 않았습니다. 설정 주입 방식으로 바꾼 부분(`Prefs.kt`, `app/build.gradle.kts`)에서 문제가 나면 이슈로 알려 주세요.

## 만든 과정

Claude Code 와 함께 사흘(2026-09-26 ~ 28) 동안 만들었습니다. 규모가 커진 뒤로는 조사·설계를 여러 갈래로 병렬로 돌리고, 워크트리를 나눠 병렬 구현한 다음, 구현과 분리된 리뷰어가 보게 했습니다. 흐름은 [`docs/JOURNEY.md`](docs/JOURNEY.md) 에 정리했습니다. 기록해 둘 만한 삽질은 이렇습니다.

1. **「성공」 응답을 믿으면 안 된다.** 내비 앱에서 같은 버튼을 12번 연타하고 실패했는데, 앱이 접근성 클릭을 성공으로 돌려주고 실제로는 무시하고 있었습니다. 성공 판정을 「화면이 실제로 바뀌었나」로 바꾸고, 안 바뀌면 좌표 탭으로 다시 누르게 했습니다. 모델이 지어낸 좌표가 실제 위치와 약 1km 어긋난 것도 같은 부류라 지오코더 도구로 바꿨습니다.
2. **모델이 헤매는 이유는 대개 도구 공백이다.** 스크린샷 도구 하나가 없어서 14단계를 헤매던 일이 도구를 넣자 4단계가 됐습니다. 「왜 너처럼 추론 못 해?」라는 질문에서 헤맨 실행 25건을 원인별로 나눠 보니, 이미 본 화면을 또 보거나 막혀도 전략을 안 바꾸는 경우가 대부분이었고, 그래서 재계획과 본 화면 기억을 넣었습니다.
3. **기본 설정 그대로면 게이트가 뚫린다.** 홈 서버의 Claude Code 에 위임할 때, 전역 설정의 allow 규칙이 폰 확인보다 먼저 명령을 통과시킨다는 걸 실측으로 확인했습니다. 위임 실행에만 부작용 도구를 전부 `ask` 로 뒤집는 설정 덮개를 씌워 막았습니다.
4. **운영 폴더에서 빌드하지 말 것.** 홈 서버 웹 앱을 운영 폴더에서 빌드하다 실패해서 약 3분 동안 서비스가 멈췄습니다. 그 뒤로 별도 폴더에서 빌드하고 결과만 교체합니다.

## 홍보 영상

<!-- VIDEO:START -->
### 홍보 영상

[![홍보 영상 미리보기 — 누르면 전체 영상(가로 16:9, 70초)이 재생됩니다](docs/images/video-preview.webp)](https://pub-81d14e6ebfb841109968e9c0ee057d1b.r2.dev/android-mac-lab/videos/fold-agent/fold-agent_16x9.mp4)

▶ [가로 16:9 · 70초](https://pub-81d14e6ebfb841109968e9c0ee057d1b.r2.dev/android-mac-lab/videos/fold-agent/fold-agent_16x9.mp4) · ▶ [세로 9:16 · 66초](https://pub-81d14e6ebfb841109968e9c0ee057d1b.r2.dev/android-mac-lab/videos/fold-agent/fold-agent_9x16.mp4) — 영상 속 화면은 설명용 목업이고, 책상 사진은 AI로 만든 배경입니다.
<!-- VIDEO:END -->

## 관련 프로젝트

폴드8 ↔ 맥 연동 프로젝트 모음: https://github.com/joonlab/android-mac-lab

## 라이선스

MIT — [`LICENSE`](LICENSE). 번들한 글꼴(Pretendard, SIL OFL 1.1) 등은 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
