#!/usr/bin/env bash
# adbguard Gradle init-script tests. A throwaway project with fake tasks named like AGP's (no Android SDK needed).
# Needs a Gradle: $GRADLE_BIN, else `gradle` on PATH, else the newest ~/.gradle/wrapper/dists/*/*/bin/gradle.
# Take a shared lock for the WHOLE script, not per run:  flock /path/gradle.lock tests/gradle.sh
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INIT="$HERE/../gradle/adbguard.init.gradle"
G="${GRADLE_BIN:-$(command -v gradle || true)}"
[ -n "$G" ] || G="$(ls -d "$HOME"/.gradle/wrapper/dists/*/*/gradle-*/bin/gradle 2>/dev/null | sort -V | tail -1)"
[ -x "$G" ] || { echo "no gradle found (set GRADLE_BIN)"; exit 2; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/proj" "$T/home" "$T/state"
cat >"$T/proj/settings.gradle" <<'S'
rootProject.name = 'fake'
S
cat >"$T/proj/build.gradle" <<'B'
['installDebug', 'uninstallDebug', 'installDebugAndroidTest', 'connectedDebugAndroidTest', 'deviceAndroidTest', 'assembleDebug', 'lint'].each { n ->
  tasks.register(n) { doLast { println "RAN:${n}" } }
}
tasks.register('connectedCheck') { dependsOn 'connectedDebugAndroidTest' }
tasks.register('installDist', Sync) { from('settings.gradle'); into layout.buildDirectory.dir('d'); doLast { println 'RAN:installDist' } }
B
printf 'PROTECTED="PROT1 192.0.2.10:5555"\nNO_CUT="X"\n' >"$T/conf"
export ADBGUARD_CONF="$T/conf" XDG_STATE_HOME="$T/state"
unset ANDROID_SERIAL ADBGUARD_ALLOW_PROTECTED
n=0; fail=0; LOG="$T/state/adbguard/refusals.log"
run() { # run <tasks...>; extra env via the environment
  local cmd=("$G" -p "$T/proj" --no-daemon --console=plain -q --init-script "$INIT" --project-cache-dir "$T/pc" "$@")
  "${cmd[@]}" >"$T/out" 2>"$T/err"
  RC=$?
}
check() { n=$((n+1)); if eval "$2"; then :; else fail=$((fail+1)); echo "FAIL: $1 (rc=$RC) $(tr '\n' '|' <"$T/err" | cut -c1-300)"; fi; }
refused() { [ $RC -ne 0 ] && grep -q 'adbguard: REFUSED' "$T/err" && ! grep -q RAN: "$T/out"; }
passed()  { [ $RC -eq 0 ] && grep -q "RAN:$1" "$T/out"; }
logged()  { [ "$(wc -l <"$LOG" 2>/dev/null || echo 0)" -eq "$1" ]; }

run installDebug
check "no serial: installDebug refused" refused
check "refusal has Rule/Why/Do instead/Override" 'grep -q "Rule:" "$T/err" && grep -q "Why:" "$T/err" && grep -q "Do instead:" "$T/err" && grep -q "Override:" "$T/err"'
check "refusal logged (1 line)" 'logged 1'
for t in uninstallDebug installDebugAndroidTest connectedDebugAndroidTest deviceAndroidTest connectedCheck; do
  run "$t"; check "no serial: $t refused" refused
done
ANDROID_SERIAL="A1,B2" run installDebug; check "two serials: refused" refused
ANDROID_SERIAL="A1 B2" run installDebug; check "serials with space: refused" refused
ANDROID_SERIAL="PROT1" run installDebug; check "protected serial: refused" refused
check "protected: names override" 'grep -q ADBGUARD_ALLOW_PROTECTED=1 "$T/err"'
ANDROID_SERIAL="192.0.2.10:5555" run connectedDebugAndroidTest; check "protected ip:port serial: refused" refused
ANDROID_SERIAL="PROT1" ADBGUARD_ALLOW_PROTECTED=1 run installDebug; check "protected + override: passes" 'passed installDebug'
ANDROID_SERIAL="OKSERIAL" run installDebug; check "allowed serial: passes" 'passed installDebug'
ANDROID_SERIAL="OKSERIAL" run uninstallDebug connectedDebugAndroidTest; check "allowed serial: several tasks pass" 'passed connectedDebugAndroidTest'
run assembleDebug lint; check "non-install tasks untouched (no serial)" 'passed assembleDebug && passed lint'
run installDist; check "Sync task named install* untouched" 'passed installDist'
ADBGUARD_CONF="$T/nope" ANDROID_SERIAL="OKSERIAL" run installDebug; check "missing conf: refused" refused
# configuration cache: a hit must not let a refusable env through
ANDROID_SERIAL="OKSERIAL" run --configuration-cache installDebug; check "cc: allowed serial passes (store)" 'passed installDebug'
ANDROID_SERIAL="OKSERIAL" run --configuration-cache installDebug; check "cc: allowed serial passes (hit)" 'passed installDebug'
run --configuration-cache installDebug; check "cc: no serial refused after a cached pass" refused
ANDROID_SERIAL="PROT1" run --configuration-cache installDebug; check "cc: protected serial refused after a cached pass" refused
echo "$n tests, $fail failures"; [ "$fail" -eq 0 ]
