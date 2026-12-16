#!/bin/zsh
# 실기 iPad 시험: 요청을 넣고 끝날 때까지 기다려 단계·결과를 보인다(안드로이드 dev.sh ask 자리).
#   tools/ask.sh "설정에서 배터리 상태 알려 줘" [최대초=300]
#   UDID=<iPad UDID> tools/ask.sh "…"   (UDID 는 `xcrun devicectl list devices` 로 확인)
# 기록은 ios/_data/runs/ 로 꺼낸다(git 제외 · 화면 전문이 들어 있으니 밖으로 내보내지 말 것).
# 조작 서버(iosctl)가 떠 있어야 한다. 다른 맥에서 띄웠으면 IOSCTL_SSH=<ssh 별칭>.
set -e
TEXT="$1"; MAX=${2:-300}
U=${UDID:?UDID 환경변수에 iPad UDID 를 넣는다}
OUT="${0:A:h}/../_data/runs"; mkdir -p $OUT
Q=$(python3 -c 'import sys,urllib.parse;print(urllib.parse.quote(sys.argv[1]))' "$TEXT")
listing() { xcrun devicectl device info files --device $U --domain-type appDataContainer --domain-identifier kr.joonlab.foldagent 2>/dev/null | grep -o 'Library/Application Support/files/runs/[0-9]*/[0-9-]*\.jsonl' | sort -u; }
BEFORE=$(listing)
if [[ -z "${IOSCTL_SSH:-}" ]]; then iosctl ipad url "foldagent://ask?text=$Q&test=1" >/dev/null
else ssh "$IOSCTL_SSH" "zsh -lc 'iosctl ipad url \"foldagent://ask?text=$Q&test=1\"'" >/dev/null; fi
T0=$(date +%s); RUN=""
while (( $(date +%s) - T0 < MAX )); do
  sleep 5
  if [[ -z "$RUN" ]]; then RUN=$(comm -13 <(echo "$BEFORE") <(listing) | tail -1); fi
  [[ -z "$RUN" ]] && continue
  F=$OUT/${RUN:t}
  xcrun devicectl device copy from --device $U --domain-type appDataContainer --domain-identifier kr.joonlab.foldagent --source "$RUN" --destination $F >/dev/null 2>&1 || continue
  grep -q '"type":"run_end"' $F && break
done
[[ -z "$RUN" ]] && { echo "실행 기록이 안 생겼다"; exit 1; }
python3 - $F <<'EOF'
import json,sys
rows=[json.loads(l) for l in open(sys.argv[1]) if l.strip()]
t0=rows[0]["t"]
for r in rows:
    d=r.get("data",{}); ty=r["type"]
    if ty=="tool": print(f'{(r["t"]-t0)/1000:6.1f}s  {d.get("name")}  {json.dumps(d.get("args",{}),ensure_ascii=False)[:90]}  → {str(d.get("outcome",""))[:90]!r}')
    elif ty in ("confirm","confirm_answer","confirm_bring_app","replan","error","server","upload","guard","cancel","audio_interrupt","way_nudge","pack","assistant"):
        print(f'{(r["t"]-t0)/1000:6.1f}s  [{ty}] {json.dumps(d,ensure_ascii=False)[:160]}')
    elif ty=="run_end": print(f'== {d.get("status")} · {d.get("steps")}단계 · {d.get("ms",0)/1000:.1f}초 · {str(d.get("message",""))[:200]}')
print("기록:", sys.argv[1])
EOF
