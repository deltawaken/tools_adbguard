#!/usr/bin/env bash
# adbguard tests. Fake adb that records argv: no real device, no real adb.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="$HERE/../bin/adb"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/state/adbguard"; : >"$T/state/adbguard/refusals.log"
cat >"$T/fakeadb" <<'F'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_LOG"
if [ "${1:-}" = devices ] && [ "${2:-}" = -l ]; then
  echo "List of devices attached"; echo "EXAMPLESERIAL0001 device usb:1 transport_id:7"; echo "SERIALOK device usb:2 transport_id:3"; exit 0; fi
echo "FAKE-OUT"; exit "${FAKE_RC:-0}"
F
cat >"$T/fakeaapt" <<'F'
#!/usr/bin/env bash
# aapt2 dump packagename <apk>: name follows the file (FAKE_PKG, else .debug if the file name contains "dbg")
[ -n "${FAKE_PKG:-}" ] && { echo "$FAKE_PKG"; exit 0; }
case "$3" in *dbg*) echo com.x.debug;; *) echo com.x;; esac
F
chmod +x "$T/fakeadb" "$T/fakeaapt"
cat >"$T/conf" <<C
REAL_ADB="$T/fakeadb"
PROTECTED="192.0.2.10:5555"
NO_CUT="EXAMPLESERIAL0001"
C
touch "$T/app-dbg.apk" "$T/app-rel.apk"
export ADBGUARD_CONF="$T/conf" FAKE_LOG="$T/log" XDG_STATE_HOME="$T/state" HOME="$T/home" ADBGUARD_AAPT="$T/fakeaapt"
unset ANDROID_SERIAL ADBGUARD_ALLOW_GLOBAL ADBGUARD_ALLOW_PROTECTED ADBGUARD_ALLOW_CUT
J=192.0.2.10:5555; N=EXAMPLESERIAL0001; O=SERIALOK
n=0; fail=0
run() { : >"$FAKE_LOG"; "$GUARD" "$@" >"$T/out" 2>"$T/err"; RC=$?; }
ok_()  { n=$((n+1)); }
bad()  { n=$((n+1)); fail=$((fail+1)); echo "FAIL: $1 (rc=$RC, log=$(tr '\n' '|' <"$FAKE_LOG"))"; }
pass() { local d="$1"; shift; run "$@"; if [ $RC -eq 0 ] && [ "$(head -n1 "$FAKE_LOG")" = "$*" ] && [ "$(cat "$T/out")" = FAKE-OUT ]; then ok_; else bad "$d: must pass"; fi; }
refuse() { local d="$1"; shift; local before; before=$(wc -l <"$T/state/adbguard/refusals.log" 2>/dev/null || echo 0)
  run "$@"; local after; after=$(wc -l <"$T/state/adbguard/refusals.log" 2>/dev/null || echo 0)
  if [ $RC -eq 64 ] && ! grep -qxF -- "$*" "$FAKE_LOG" && [ "$after" -eq $((before+1)) ] && grep -q REFUSED "$T/err" && [ ! -s "$T/out" ]; then ok_; else bad "$d: must refuse"; fi; }

# rule 2
pass "devices" devices
pass "version" version
pass "start-server" start-server
pass "connect" connect 10.0.0.2:5555
pass "disconnect adresse" disconnect 10.0.0.2:5555
pass "pair" pair 10.0.0.2:4000 123456
pass "mdns" mdns check
refuse "kill-server" kill-server
refuse "reconnect" reconnect
refuse "reconnect offline" reconnect offline
refuse "reconnect with -s" -s $O reconnect
refuse "bare disconnect" disconnect
ADBGUARD_ALLOW_GLOBAL=1 pass "kill-server allowed" kill-server
ADBGUARD_ALLOW_GLOBAL=1 pass "bare disconnect allowed" disconnect
# rule 3
refuse "bare command" shell getprop ro.x
refuse "-d" -d shell getprop ro.x
refuse "-d with -s" -d -s $O shell ls
refuse "--one-device" --one-device usb shell ls
refuse "install without target" install -r a.apk
pass "-s" -s $O shell ls
pass "-e" -e shell ls
pass "-s after global options" -H host -P 5037 -s $O shell ls
pass "-a -s" -a -s $O get-state
ANDROID_SERIAL=$O pass "ANDROID_SERIAL" shell ls
run -t 3 shell ls; [ $RC -eq 0 ] && grep -qxF -- "devices -l" "$FAKE_LOG" && grep -qxF -- "-t 3 shell ls" "$FAKE_LOG" && ok_ || bad "-t resolved"
pass "interactive shell" -s $O shell
FAKE_RC=3 run -s $O shell false; [ $RC -eq 3 ] && ok_ || bad "exit code propagated"
# -t vers NO_CUT
refuse "-t resolved to NO_CUT reboot" -t 7 reboot
# rule 4 protected device
pass "protected install -r debug" -s $J install -r "$T/app-dbg.apk"
pass "protected install -r -d debug" -s $J install -r -d "$T/app-dbg.apk"
pass "protected install-multiple -r" -s $J install-multiple -r "$T/app-dbg.apk" "$T/app-dbg.apk"
refuse "protected install release package" -s $J install -r "$T/app-rel.apk"
refuse "protected install without -r" -s $J install "$T/app-dbg.apk"
refuse "protected install -g" -s $J install -r -g "$T/app-dbg.apk"
refuse "protected install-multiple mixed" -s $J install-multiple -r "$T/app-dbg.apk" "$T/app-rel.apk"
rm -f "$T/fakeaapt.off"
ADBGUARD_AAPT=/nonexistent run -s $J install -r app-release.apk; [ $RC -eq 64 ] && ok_ || bad "protected fallback release name"
ADBGUARD_AAPT=/nonexistent pass "protected fallback debug name" -s $J install -r app-debug.apk
pass "protected dumpsys" -s $J shell dumpsys battery
pass "protected dumpsys pipe grep" -s $J shell "dumpsys alarm | grep sometag"
pass "protected getprop" -s $J shell getprop ro.build.version.sdk
pass "protected pm list" -s $J shell pm list packages
pass "protected pm path" -s $J shell pm path com.x
pass "protected resolve-activity" -s $J shell cmd package resolve-activity --brief com.x
pass "protected logcat -d" -s $J logcat -d
pass "protected get-state" -s $J get-state
pass "protected get-serialno" -s $J get-serialno
refuse "protected dumpsys battery set" -s $J shell dumpsys battery set level 5
refuse "protected dumpsys battery unplug" -s $J shell dumpsys battery unplug
refuse "protected dumpsys ; input" -s $J shell "dumpsys battery; input tap 1 1"
refuse "protected dumpsys redirect" -s $J shell "dumpsys battery > /sdcard/x"
refuse "protected dumpsys | sh" -s $J shell "dumpsys battery | sh"
refuse "protected logcat without -d" -s $J logcat
refuse "protected logcat -c" -s $J logcat -c -d
refuse "protected input" -s $J shell input tap 1 1
refuse "protected screencap" -s $J exec-out screencap -p
refuse "protected settings put" -s $J shell settings put global x 1
refuse "protected am" -s $J shell am start -n x/.A
refuse "protected uninstall" -s $J uninstall com.x.debug
refuse "protected pm clear" -s $J shell pm clear com.x
refuse "protected cmd locale" -s $J shell cmd locale set-app-locales com.x --locales fr
refuse "protected reboot" -s $J reboot
refuse "protected interactive shell" -s $J shell
refuse "protected push" -s $J push a /sdcard/a
ADBGUARD_ALLOW_PROTECTED=1 pass "protected override" -s $J shell input tap 1 1
ANDROID_SERIAL=$J refuse "protected via ANDROID_SERIAL" shell input tap 1 1
# rule 5 NO_CUT
for c in reboot "reboot bootloader" tcpip usb root unroot remount disable-verity; do
  # shellcheck disable=SC2086
  refuse "nocut $c" -s $N $c
done
refuse "nocut shell reboot" -s $N shell reboot
refuse "nocut shell su -c reboot" -s $N shell "su -c reboot"
refuse "nocut shell svc usb" -s $N shell svc usb setFunctions mtp
refuse "nocut setprop sys.usb" -s $N shell setprop sys.usb.config adb
refuse "nocut setprop persist.sys.usb" -s $N shell setprop persist.sys.usb.config none
refuse "nocut chain" -s $N shell "ls; reboot"
pass "nocut shell am broadcast USB" -s $N shell am broadcast -a android.hardware.usb.action.USB_STATE
pass "nocut install" -s $N install -r a.apk
pass "nocut getprop" -s $N shell getprop ro.x
pass "nocut interactive" -s $N shell
pass "other device reboot" -s $O reboot
ADBGUARD_ALLOW_CUT=1 pass "nocut override" -s $N reboot
# log
cut -f4- "$T/state/adbguard/refusals.log" | head -1 | grep -q . && ok_ || bad "log filled"
[ "$(awk -F'\t' 'NF==5' "$T/state/adbguard/refusals.log" | wc -l)" = "$(wc -l <"$T/state/adbguard/refusals.log")" ] && ok_ || bad "log has 5 fields"
# aucune ligne de journal pour un passage
c0=$(wc -l <"$T/state/adbguard/refusals.log"); run -s $O shell ls; [ "$c0" = "$(wc -l <"$T/state/adbguard/refusals.log")" ] && ok_ || bad "pass is not logged"
# explanation messages: rule, why, do instead, override
msg() { local d="$1" pat="$2"; shift 2; run "$@"; if grep -q "Rule:" "$T/err" && grep -q "Why:" "$T/err" && grep -q "Do instead:" "$T/err" && grep -qE -- "$pat" "$T/err"; then ok_; else bad "message $d"; fi; }
msg "target: rule 3 and -s" "rule 3.*|-s <serial>" shell ls
msg "target: adb devices -l" "adb devices -l" shell ls
msg "-d" "-s <serial>" -d shell ls
msg "global: override" "ADBGUARD_ALLOW_GLOBAL=1" kill-server
msg "global: rule 2" "rule 2" reconnect
msg "protected: override" "ADBGUARD_ALLOW_PROTECTED=1" -s $J shell input tap 1 1
msg "protected: rule 4 and way out" "rule 4.*|non-protected device" -s $J shell input tap 1 1
msg "nocut: override" "ADBGUARD_ALLOW_CUT=1" -s $N reboot
msg "nocut: rule 5" "rule 5" -s $N reboot
run -s $O shell ls; [ ! -s "$T/err" ] && ok_ || bad "pass is silent on stderr"
# missing conf
ADBGUARD_CONF="$T/nope" run devices; [ $RC -eq 64 ] && ok_ || bad "missing conf refuses"
echo "$n tests, $fail failures"; [ "$fail" -eq 0 ]
