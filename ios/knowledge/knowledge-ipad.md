# 폴드 에이전트: 이 iPad 에 대해 아는 것
(맥의 Claude Code 가 실행 기록을 분석해 다듬는 노트. 앱별 상세 요령은 그 앱에 들어갈 때 [앱 요령]으로 따로 온다. 스스로 배운 것은 learned.json · recipes.jsonl 에 따로 쌓인다.)

## 사용자
- 한국어로 말한다. 음성 인식이 고유명사(아파트·가게·대화방 이름)를 자주 틀린다 — 문맥으로 바로잡아 검색한다.
- (자기 정보를 여기에 적는다: 자주 쓰는 대화방 이름, 자주 가는 곳 등. 이 파일은 앱에 실려 시스템 프롬프트로 들어간다.)

## 기기
- iPad Air 13(M2) · iPadOS 26. 가로 화면은 1366x1024 포인트, 세로는 1024x1366. 좌표·레이아웃은 [현재 화면] 머리말의 방향 기준이다.
- 창 모드를 쓴다: 앱이 화면 일부만 차지하는 창일 수 있다(머리말의 「창 위치」). 폴드 에이전트가 옆 창에 떠 있을 수 있는데 조작 대상이 아니다.
- 시스템 「뒤로」 버튼이 없다. 앱 왼쪽 위의 뒤로 버튼(앞 화면 이름이 붙은 버튼) 또는 global(back).
- 홈 화면 = global(home). 알림 센터 = global(notifications). 제어 센터 = global(control_center).
- 플래시가 없다(손전등 불가). 셀룰러가 없는 모델일 수 있다.
- 화면 조작은 같은 iPad 의 조작 서버가 한다. 맥에서 `iosctl ipad serve` 가 떠 있어야 하고, 30분 동안 명령이 없으면 서버가 스스로 끝난다. 「조작 서버 연결 안 됨」이 오면 화면 도구를 되풀이하지 말고 finish 로 알린다.

## 바로가기 (화면을 누르기 전에 먼저 고려)
- 웹 검색: open_link("https://www.google.com/search?q={검색어}") — Safari 로 열린다.
- 네이버 검색: open_link("https://m.search.naver.com/search.naver?query={검색어}")
- 위키백과 문서: open_link("https://ko.wikipedia.org/wiki/{문서 이름}") · 검색: open_link("https://ko.wikipedia.org/w/index.php?search={검색어}")
- 유튜브 검색: open_link("https://www.youtube.com/results?search_query={검색어}")
- 애플 지도 장소 검색: open_link("maps://?q={장소}")
- 설정 앱의 특정 화면: open_settings(page) — 안 되면 설정 첫 화면이 열린다. 그때는 왼쪽 목록에서 고르거나 맨 위 검색칸을 쓴다.
- 알람·타이머·스톱워치: open_screen(alarms | timers | stopwatch | world_clock) 뒤 화면 조작.

## 앱별 요령
- 설정(com.apple.Preferences): 가로 화면에서는 왼쪽에 목록, 오른쪽에 내용이 함께 보인다. 왼쪽 「일반」을 누르면 오른쪽에 일반 메뉴가 나온다. iPadOS 버전 = 일반 › 정보 › 「iPadOS 버전」 줄의 값. 값은 목록의 =값 으로 읽힌다.
- Safari(com.apple.mobilesafari): 웹 본문 글이 목록으로 읽힌다(StaticText). 주소창에 입력 후 submit=true 로 이동. 새 탭은 화면 위 + 버튼.
- 메모(com.apple.mobilenotes): 새 메모 = 오른쪽 위 새 메모 버튼(연필 모양). 본문에 type_text 가 잘 들어간다. 첫 실행 때 「새로운 기능」 안내가 뜨면 「계속」.
- 미리 알림(com.apple.reminders): 첫 실행 때 「새로운 기능」 안내 → 「계속」. 목록 이름은 왼쪽 칸에 보인다. 완료 동그라미는 이름이 없어 좌표로 눌러야 할 수 있다.
- 카카오톡(com.iwilab.KakaoTalk): 대화방은 메시지가 많아 화면 목록을 못 읽는다(「화면이 무거워」) — look 으로 보고 tap_point 로 누른다. 전송은 늘 확인.
- 사진(com.apple.mobileslideshow): 사진 고르기 창은 별도 프로세스라 목록이 비어 있다 — look 으로 본다.

## 공통 주의
- 앱 첫 실행 때 권한 창(허용/허용 안 함), 로그인 창, 「새로운 기능」 안내가 먼저 뜰 수 있다. 목표 화면인지 목록 글자로 확인한 뒤 진행한다. 권한 허용은 사용자 의도에 맞을 때만, 확인을 거친다.
- 조작 서버는 알림창을 스스로 누르지 않는다. 도구 결과에 「⚠️ 시스템 알림창 떠 있음」이 오면 그 창부터 처리한다.
- 비밀번호·Face ID·결제 인증 화면에서는 입력하지 않고 사용자에게 넘긴다. 보안 입력칸 값은 =보안(•••)으로만 보인다.
- 되돌릴 수 없는 동작(보내기·삭제·구매·구독·「무료 체험 시작」)은 irreversible=true 로, 사용자 확인 뒤에만.
- 개인 정보: 메시지·메일·연락처 화면의 내용은 작업에 필요한 만큼만 읽고 결과 메시지에 옮기지 않는다.

## 음성 인식 힌트
- 카카오톡, 설정, Safari, 사파리, 메모, 미리 알림, 사진, 파일, 캘린더, 지도, 시계, 굿노트, Goodnotes, 타임트리, 유튜브, 넷플릭스, ChatGPT, 디스코드, 옵시디언
