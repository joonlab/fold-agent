#!/bin/bash
# foldagent 로직 회귀 검사 — 손으로 돌리거나 커밋 전 훅에서 부른다.
# JVM 골든 테스트(app/src/test)만 돈다: 기기·adb·네트워크 불필요(--offline). 데몬이 떠 있으면 6초 안팎.
# 종료코드: 0 통과 · 1 테스트/컴파일 실패(원문 출력) · 124 시간초과(판정 불가 — 통과로 치지 말 것) · 3 환경 없음
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"   # tools/ 의 한 단계 위 = 저장소 루트
export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home}"
[ -x "$JAVA_HOME/bin/java" ] || { echo "verify.sh: JDK 없음($JAVA_HOME) — dev.sh 와 같은 openjdk@21 필요" >&2; exit 3; }
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"   # local.properties 의 sdk.dir 이 있으면 그쪽이 먼저
LIMIT="${VERIFY_TIMEOUT:-30}"
# macOS 엔 timeout 이 없다 → perl alarm. gradle 클라이언트만 끊기고 데몬은 남는다(다음 실행이 빨라진다).
# gradle 데몬은 10분 유휴 시 스스로 종료, Kotlin 컴파일은 별도 데몬 없이 in-process(메모리를 오래 잡지 않게).
OUT="$(perl -e 'alarm shift; exec @ARGV' "$LIMIT" "$ROOT/gradlew" -p "$ROOT" :app:testDebugUnitTest --offline --console=plain -q \
  -Dorg.gradle.daemon.idletimeout=600000 -Pkotlin.compiler.execution.strategy=in-process 2>&1)"
RC=$?
if [ $RC -eq 142 ]; then
  echo "verify.sh: TIMEOUT ${LIMIT}s — 판정 불가(보통 gradle 데몬 콜드 스타트). 한 번 더 돌리면 데몬이 떠 있어 빠르다: $0"
  exit 124
fi
if [ $RC -ne 0 ]; then
  echo "$OUT" | tail -60
  # -q 출력엔 어떤 단언이 깨졌는지가 없다 → 결과 XML 에서 실패 메시지 원문을 꺼낸다
  python3 - "$ROOT/app/build/test-results/testDebugUnitTest" <<'PY'
import glob, sys, xml.etree.ElementTree as ET
for f in sorted(glob.glob(sys.argv[1] + "/*.xml")):
    for tc in ET.parse(f).getroot().iter("testcase"):
        for fl in tc.findall("failure") + tc.findall("error"):
            print(f"FAILED {tc.get('classname')}.{tc.get('name')}")
            print("\n".join((fl.text or fl.get("message") or "").splitlines()[:12]))
PY
  echo "verify.sh: FAIL (gradle rc=$RC) — $ROOT"
  exit 1
fi
python3 - "$ROOT/app/build/test-results/testDebugUnitTest" <<'PY'
import glob, sys, xml.etree.ElementTree as ET
t = s = 0
for f in glob.glob(sys.argv[1] + "/*.xml"):
    r = ET.parse(f).getroot(); t += int(r.get("tests", 0)); s += int(r.get("skipped", 0))
print(f"verify.sh: OK — {t - s} passed, {s} ignored (JVM 골든 테스트)")
PY
