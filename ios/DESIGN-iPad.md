# 폴드 에이전트 iPad 판 설계 (2026-11-08)

폴드8 폴드 에이전트(`../app`, Kotlin 약 1.66만 줄)를 iPad Air 13(M2, iPadOS 26.6.1)에 옮긴다.
화면·흐름은 거의 그대로, 다른 앱 조작은 같은 iPad 안의 iosctl 조작 서버가 맡는다.

## 1. 결정 (2026-11-08)

| # | 항목 | 결정 |
|---|---|---|
| 1 | 루프 위치 | **iPad 앱 안**. 실행 중에만 무음 오디오(백그라운드 오디오 모드)로 깨어 있는다 |
| 2 | 다른 앱 조작 | 같은 기기의 iosctl 조작 서버 `http://127.0.0.1:8200` (`POST /cmd`, 헤더 `X-Iosctl-Token`) |
| 3 | 오버레이 대체 | **창 나란히 + 앱 불러오기**: iPadOS 26 창 모드에서 폴드 에이전트를 옆 창으로 두면 진행 줄·정지·확인 카드가 그 창에 보인다. 확인이 필요한데 우리 창이 안 보이면 조작 서버로 우리 앱을 앞으로 불러 묻고, 답을 받으면 대상 앱으로 돌아간다 |
| 4 | 빠른 호출 | **제어 센터 버튼**(iPadOS 18+ ControlWidget) → 앱이 열리며 빠른 입력 카드 + 바로 듣기 |
| 5 | 위치·번들 | `ios/`, 번들 `kr.joonlab.foldagent`(안드로이드와 같음), 확장 `kr.joonlab.foldagent.controls` |
| 6 | 1차 범위 | **전부**: 조작 루프·재계획·본 화면 기억·확인 게이트·사람 개입·기록/학습 + 홈 비서 12개 + 웹/그림 + 스킬/run/code_run/MCP/job/claude_task |
| 7 | 음성 | iOS Speech 온디바이스(`requiresOnDeviceRecognition`), 누르면 시작·한 번 더 누르면 끝 |
| 8 | 서버를 띄우는 맥 | 페어링한 맥 아무거나. 앱은 어느 맥이든 같다 |

근거 실측: `Probe/RESULTS.md` (127.0.0.1 연결 ✅ · 뒤로 가면 17~30초에 정지, 무음 오디오면 3분 내내 살아 있음 · URL 스킴 토큰 전달 ✅)

## 2. 구조

```
[iPad]  폴드 에이전트 앱 (SwiftUI)
          ├ 화면: 홈(상태 카드+기록 목록) | 대화방 | 설정 · 빠른 입력 카드 · 확인/선택 카드
          ├ 루프: LLM(OpenAI 호환 주소) ⇄ 도구 → 화면 도구는 ──HTTP──▶ 127.0.0.1:8200 iosctl 조작 서버(XCUITest 러너)
          ├ 원격 도구: 홈 서버 /api/phone(비서·스킬·run·job·claude_task) · 직접 도구 주소(web/read_url/image)
          └ 실행 중 무음 오디오 · 기록 runs/<날짜>/<runId>.jsonl · sessions · recipes · learned · knowledge.md
[맥]    iosctl ipad serve  (xcodebuild test-without-building 이 살아 있어야 러너가 뜬다)
        iosctl ipad pair   (serve 마다 새 토큰 → foldagent://pair?t=… 로 앱 키체인에)
```

## 3. 화면 대응표 (폴드 → iPad)

| 폴드 | iPad | 메모 |
|---|---|---|
| 홈(대시보드) `ui/Home.kt` | 왼쪽 칸 또는 1단 첫 화면 | 상태 카드·필터 칩·sticky 날짜 머리·입력줄 그대로 |
| 대화방 `ui/Room.kt` | 오른쪽 칸(넓을 때) / 밀어 들어가기(좁을 때) | 턴 카드·단계 묶음·확인 기록 칩·첨부·평가 |
| 설정 `ui/Settings.kt` | 시트(넓을 때 오른쪽 칸) | 모델·비서 토큰·조작 서버 상태(«연결됨 v0.2.0 / 토큰 없음 — 맥에서 `iosctl ipad pair`»)·말하기·표시·기록 |
| 펼침 2칸(목록 360dp ⎮ 대화방) `Posture.kt` | **창 폭 기준**: ≥700pt 2단(목록 360pt), 미만 1단. DEBUG `-qaWidth` 1366·1024·507 | 회전·창 크기 변화 때 선택 방·스크롤 유지 |
| 빠른 입력 팝업 `QuickAskView` | 앱 안 아래쪽 카드(시트) — 제어 센터 버튼·`foldagent://ask` 로 열림, 열자마자 듣기 | 제안 칩·📎·🎙·보내기 |
| 상태 패널 `Overlay.kt` | 앱 안 상단 진행 줄(숨쉬는 점·상태 문장·단계 수·경과·■ 정지·✋) | 옆 창으로 두면 다른 앱 조작 중에도 보임 |
| 테두리 빛 `EdgeGlow.kt` | 앱 창 안 테두리 빛(같은 Ember 색·3.6초·확인 대기 호박색 고정) | 다른 앱 위엔 못 띄움 |
| 확인 카드(오버레이) | 앱 안 확인 카드(90초, [취소] 넓게·[실행] 테두리만) | 앱이 안 보이면 Agent 가 `open kr.joonlab.foldagent` → 답 뒤 대상 앱 `open` |
| 방법 고르기 카드 | 앱 안 선택 카드(★추천·10초 뒤 추천안·그만·직접 답하기) | |
| 알림(맡긴 일 끝·이어서 하기·원격 확인) | 로컬 알림(UNUserNotificationCenter) + 앱 열면 방 | 원격 확인은 알림 누르면 앱 안 확인 카드 |
| 런처 두 번째 항목·핀치 인 | 제어 센터 버튼 | |

토큰·테마: `ui/Tokens.kt` 값 그대로(Ember 다크 + 라이트 짝), Pretendard Regular·SemiBold.

## 4. 도구 대응표 (폴드 도구 → iPad)

| 폴드 도구 | iPad | 방법 |
|---|---|---|
| `open_app` · `list_apps` | ✅ | iosctl `open {bundle}`(앱 목록은 맥이 넣어 준 `apps.json` 또는 이름→번들 별칭 표). 조작 대상 = 마지막으로 연 번들(`RunState.targetApp`), 화면 읽기·입력 모두 `bundle` 을 붙인다(우리 창이 옆에 있어도 대상 앱을 다룬다) |
| `tap` · `long_press` | ✅ | `tree` 의 요소 가운데 좌표 → iosctl `tap {x,y}` / `{x,y,duration:1}`. 위험 버튼 판정 `isRiskyAction` 은 앱 코드가 먼저 |
| `type_text` | ✅ | iosctl `type {value, bundle}`(index 가 있으면 먼저 그 요소 탭). «keyboard focus» 거부면 `keys` 경로(화면 키보드 키) · submit = `key return` |
| `scroll` | ✅ | 요소 영역 안에서 `swipe` 좌표(손가락 방향 반대) |
| `swipe` | ✅ | `swipe {dir}` 또는 좌표 |
| `look` | ✅ | iosctl `shot {format:jpeg, max:1024}` → 비전 모델(`/v1/responses` SSE) |
| `tap_point` | ✅ | look 사진 좌표 → 화면 포인트(사진 긴 변 1024 ↔ 화면 1366) · 늘 확인 |
| `global(screenshot)` · `capture` | ✅ 대체 | `shot` 원본 → (부분이면 자르기) → 우리 앱이 사진 앱에 저장(PHPhotoLibrary 추가 권한). 이름 `FoldAgent_…` |
| `open_link` | ✅ | iosctl `url {url}` (다른 앱 딥링크·웹) |
| `open_settings` | △ | iosctl `url`(`App-prefs:`/`prefs:root=` 는 실기에서 되는 것만) — 안 되면 설정 앱 화면 조작 |
| `geocode` | ✅ | MapKit `MKLocalSearch`(앱 안) |
| `note` · `wait` · `finish` · `choose_way` | ✅ | 그대로 |
| `clipboard` | △ | set 만(UIPasteboard). get 은 **뺀다** — 맥 유니버설 클립보드가 붙는다(만든 사람이 정한 규칙) |
| `save_to_downloads` | ✅ 대체 | Documents/다운로드 (파일 앱 › 나의 iPad › 폴드 에이전트) |
| `share_images` | △ | 우리 앱을 앞으로 불러 공유 시트(UIActivityViewController)를 띄움 → 받을 앱 고르기부터는 화면 조작. 전송은 확인 게이트 |
| `volume` | △ | iosctl `button volup/voldown`(칸 단위, 결과에 «가장 가까운 칸») |
| `brightness` | ✅ | `UIScreen.main.brightness`(앱 안) |
| `flashlight` | ✗ | iPad Air 13 M2 에는 플래시가 없다 |
| `media` | △ | 제어 센터 화면 조작으로(전용 도구 없음) |
| `sound_mode` · `system_setting` · `quick_toggle` | ✗ → 화면 | 제어 센터(`cc`)·설정 앱 화면 조작. 와이파이·비행기 모드 끄기는 계속 금지 |
| `open_screen` · `set_alarm` · `set_timer` · `stopwatch` · `alarms` | △ | 시계 앱 화면 조작(iPadOS 26 AlarmKit 은 2차 검토). 알람 끄기 등 실데이터 변경 시험 금지 |
| `write_note` | ✗ → 화면 | 삼성 노트 전용 절차. Apple 메모는 iosctl 시험에서 `type` 이 잘 들어갔다 → 화면 조작 + 앱 요령 |
| `notifications` · `sms_read` | ✗ | iPadOS 가 막는다(알림 센터 화면 `notif` 로 읽기는 가능 — 앱 요령에 적는다) |
| `trash_captures` | ✗ | 사진 삭제는 2차(사진 앱 삭제 확인 창이 따로 뜬다) |
| `lock_screen` | ✗ | 잠금 해제는 사람만 — 잠그면 이어서 못 한다 |
| 비서 11개 · `web_search`·`read_url`·`image_gen` · `skill_search`·`skill_view`·`run`·`code_run`·`mcp_tools`·`mcp_call`·`job_status`·`job_cancel`·`claude_task` | ✅ | 홈맥 API 그대로(Remote 갈래). 게이트·차단 규칙 완화 금지 |

화면 목록 형식: 안드로이드 `ScreenReader` 와 같은 `[번호] 종류 "글" #id =값 [입력,선택,끔…]` 줄. 번호는 이번 화면의 보이는 요소(크기 0·화면 밖은 [안보임]) 기준.
머리말에 `앱 이름(번들) · 가로/세로 1366x1024 · 창 위치`. 요소가 너무 많거나(>1500) `tree` 가 8초를 넘기면 «화면이 무거워 목록 대신 look 을 쓰라»로 돌려준다(카톡 대화방 실측).

## 5. 안전

- 확인 게이트 두 겹(모델 `irreversible` + 코드 `isRiskyAction`) · 쓰기 원격 도구는 도구 종류로 무조건 · 90초 무응답 = 거부 · 거부한 대상은 그 실행에서 다시 묻지 않음.
- iosctl CLI 의 RISKY 차단은 맥 CLI 에만 있다 → 앱이 서버를 직접 부르므로 **앱 코드의 게이트가 유일한 차단**이다. tap 전 그 좌표의 요소 이름을 반드시 검사한다.
- 비밀번호·Face ID·결제 인증은 사람에게 넘긴다. 보안 칸 값은 서버가 `•••` 로 준다.
- 토큰(LLM 키·비서 토큰·iosctl 토큰)은 키체인. 로그·기록·화면에 끝 4자만.
- 알림창: 서버가 자동으로 안 누른다. 응답의 `alertsOpen` 은 모델에게 그대로 보여 주고, 권한 허용·설정 변경류는 확인 게이트.

## 6. 빠지는 것·다른 점 (README 에 옮긴다)

- 다른 앱 위 오버레이·테두리 빛 없음(옆 창으로 대신). 전체 화면 앱을 조작하는 동안 진행은 안 보이고, 확인 때만 앱이 앞으로 온다.
- 알림·문자 읽기, 시스템 설정 직접 쓰기, 손전등, 화면 잠금 없음.
- 조작 서버가 맥에 매여 있다 — 맥이 잠들거나 `serve` 가 끝나면(30분 무명령 시 서버가 스스로 끝남) 화면 도구가 «조작 서버 연결 안 됨»으로 실패한다. 화면 없는 도구(비서·웹·스킬)는 그대로 된다.
- 무음 오디오는 통화·일부 동영상 앱이 오디오를 독점하면 끊길 수 있다 → 끊김 알림에서 다시 켜고 기록에 남긴다.
