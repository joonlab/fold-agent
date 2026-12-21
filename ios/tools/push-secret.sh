#!/bin/zsh
# 폴드 에이전트(iPad)에 비밀값을 넣는다 — 값은 화면·로그에 출력하지 않는다.
#   tools/push-secret.sh pair            iosctl 조작 서버 토큰(serve 마다 바뀜) → foldagent://pair
#   tools/push-secret.sh assistant       홈 서버 폰 연결 토큰 → foldagent://secret?name=assistantToken
#     토큰은 표준 입력으로 받는다(명령줄·환경변수 인자에 싣지 않는다). 예: pbpaste | tools/push-secret.sh assistant
# 앞에 `iosctl ipad serve` 가 떠 있어야 한다(조작 서버의 url 명령으로 앱 URL 을 연다).
set -e
DEV=${DEV:-ipad}
case "$1" in
  pair) exec iosctl "$DEV" pair foldagent ;;
  assistant)
    T=$(head -1 | tr -d '"\r\n')
    [[ -z "$T" ]] && { echo "토큰을 못 읽었다"; exit 1; }
    FA_V="$T" DEV="$DEV" python3 - <<'EOF'
import json, os, urllib.request, urllib.parse
# iosctl 이 serve 때 남기는 상태 파일(주소·포트·토큰). 위치가 다르면 IOSCTL_STATE 로 준다
st = json.load(open(os.environ.get("IOSCTL_STATE") or os.path.expanduser(f"~/.cache/iosctl/{os.environ['DEV']}.json")))
url = "foldagent://secret?name=assistantToken&v=" + urllib.parse.quote(os.environ["FA_V"], safe="")
body = json.dumps({"op": "url", "url": url}).encode()
host = st["addr"] if ":" not in st["addr"] else f"[{st['addr']}]"
r = urllib.request.Request(f"http://{host}:{st['port']}/cmd", data=body,
                           headers={"X-Iosctl-Token": st["token"], "Content-Type": "application/json"})
print("ok" if json.loads(urllib.request.urlopen(r, timeout=30).read()).get("ok") else "실패", "· 끝 4자", os.environ["FA_V"][-4:])
EOF
    ;;
  *) echo "쓰는 법: $0 pair|assistant"; exit 2 ;;
esac
