#!/bin/bash
# Regression tests for bin/sim-lease. Self-contained: a sandboxed HOME and stub xcrun /
# xcode-select / adb / emulator that serve canned device lists and only log what they're
# asked to do. Never touches a real simulator or emulator. Usage: tests/run.sh
cd "$(dirname "$0")/.." || exit 1
SCRIPT=${SIM_LEASE:-$PWD/bin/sim-lease}   # SIM_LEASE=path: test another copy
T=$(mktemp -d); trap 'pkill -P $$ 2>/dev/null; rm -rf "$T"' EXIT
S=$T/state H=$T/home ME=me-session X=""
D=$H/.claude/sim-leases LOCK=$H/.claude/sim-leases/.lock
mkdir -p "$T/bin" "$T/sdk/platform-tools" "$T/sdk/emulator" "$S/Xcode/Contents/Developer/Platforms/iPhoneSimulator.platform"
U1=11111111-1111-1111-1111-111111111111 U2=22222222-2222-2222-2222-222222222222

cat > "$T/bin/sysctl" <<'EOF'
#!/bin/bash
[ "$2" = hw.memsize ] && [ ! -f "$SL_STATE/nomem" ] && echo $(( $(cat "$SL_STATE/memgb" 2>/dev/null || echo 64) * 1073741824 ))
EOF
cat > "$T/bin/xcode-select" <<'EOF'
#!/bin/bash
[ -f "$SL_STATE/noxcode" ] && exit 2; echo "$SL_STATE/Xcode/Contents/Developer"
EOF
cat > "$T/bin/xcrun" <<'EOF'
#!/bin/bash
S=$SL_STATE; echo "xcrun $*" >> "$S/calls"
[ "$1" = -f ] && { echo /stub/simctl; exit 0; }
if [ "$1" = devicectl ]; then   # only `list devices` is served; anything else is logged, then fails
  [ "$2 $3" = "list devices" ] || exit 1
  while [ -f "$S/hangdc" ]; do sleep 0.2; done
  while [ $# -gt 0 ]; do [ "$1" = --json-output ] && cp "$S/iosdev" "$2"; shift; done; exit 0
fi
[ "$1" = simctl ] && shift
set_state() { awk -F'\t' -v OFS='\t' -v u="$1" -v st="$2" '$1==u{$3=st}1' "$S/ios" > "$S/ios.t"; mv "$S/ios.t" "$S/ios"; }
case "$1 $2" in
  "list devices") while [ -f "$S/hanglist" ]; do sleep 0.2; done; /usr/bin/jq -Rn --arg b "$3" '[inputs | split("\t") | {udid:.[0], name:.[1], state:.[2], isAvailable:true, deviceTypeIdentifier:"com.example.type"}]
      | (if $b == "booted" then map(select(.state == "Booted")) else . end) | {devices: {"com.apple.CoreSimulator.SimRuntime.iOS-26-0": .}}' < "$S/ios" ;;
  "boot "*) set_state "$2" Booted ;;
  "bootstatus "*) while [ -f "$S/hang" ]; do sleep 0.2; done ;;
  "shutdown "*) set_state "$2" Shutdown ;;
  "create "*) [ -f "$S/nocreate" ] && { echo "no such runtime" >&2; exit 1; }; u=$(uuidgen); printf '%s\t%s\tShutdown\n' "$u" "$2" >> "$S/ios"; echo "$u" ;;
esac
EOF
cat > "$T/sdk/platform-tools/adb" <<'EOF'
#!/bin/bash
S=$SL_STATE; echo "adb $*" >> "$S/calls"
if [ "$1" = devices ]; then   # emulators from $S/android, phones and network devices from $S/usb ("serial<TAB>state fields...")
  [ "$2" = -l ] && while [ -f "$S/hangadb" ]; do sleep 0.2; done
  echo "List of devices attached"
  if [ "$2" = -l ]; then awk -F'\t' 'NF {print $1 "\tdevice product:sdk_gphone64 model:sdk_gphone64 transport_id:1"}' "$S/android"; cat "$S/usb"
  else awk -F'\t' 'NF {print $1 "\tdevice"}' "$S/android"; awk -F'\t' 'NF {split($2, f, " "); print $1 "\t" f[1]}' "$S/usb"; fi
  exit 0
fi
s=$2; shift 2
case "$*" in
  "emu avd name") awk -F'\t' -v s="$s" '$1==s {print $2; print "OK"}' "$S/android" ;;
  "emu kill") grep -v "^$s	" "$S/android" > "$S/a.t"; mv "$S/a.t" "$S/android" ;;
  "shell getprop sys.boot_completed") echo 1 ;;
esac
EOF
cat > "$T/sdk/emulator/emulator" <<'EOF'
#!/bin/bash
S=$SL_STATE; echo "emulator $*" >> "$S/calls"
[ "$1" = -list-avds ] && cat "$S/avds"
[ "$1" = -avd ] && [ -f "$S/race" ] && printf 'emulator-5600\tPixel_B\n' >> "$S/android"
[ "$1" = -avd ] && printf 'emulator-%s\t%s\n' $((5554 + 2 * $(grep -c . "$S/android"))) "$2" >> "$S/android"
EOF
chmod +x "$T/bin/"* "$T/sdk/platform-tools/adb" "$T/sdk/emulator/emulator"

sl() { env -i HOME="$H" PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" ANDROID_HOME="$T/sdk" SL_STATE="$S" \
  CLAUDE_CODE_SESSION_ID="$ME" SIM_LEASE_ADOPT_UNMANAGED=0 $X /bin/bash "$SCRIPT" "$@"; }
run_to() { # secs cmd... -> runs sl in the background, 124 if still running after secs (then killed)
  local s=$1 p i; shift; sl "$@" > "$T/out" 2> "$T/err" & p=$!
  for ((i = 0; i < s * 10; i++)); do kill -0 $p 2>/dev/null || break; sleep 0.1; done
  if kill -0 $p 2>/dev/null; then pkill -P $p; kill $p; wait $p 2>/dev/null; return 124; fi
  wait $p
}
reset() { # ios lines "udid name state", android lines "serial avd"
  rm -rf "$D" "$H/.claude/projects" "$S/hang" "$S/hanglist" "$S/hangadb" "$S/hangdc" "$S/noxcode" "$S/race" "$S/nocreate" "$S/memgb" "$S/nomem"; mkdir -p "$D" "$H/.claude/projects/p"; X=""; : > "$S/calls"
  printf '%s\n' "$U1	iPhone 17 Pro	Booted" "$U2	iPhone 17	Shutdown" > "$S/ios"; : > "$S/android"; printf 'Pixel_A\nPixel_B\n' > "$S/avds"
  : > "$S/usb"; iosdev < /dev/null
}
iosdev() { # lines "udid name reality platform transport pairing tunnel boot", tab-separated: devicectl's JSON (Xcode 27)
  /usr/bin/jq -Rn '{result: {devices: [inputs | select(length > 0) | split("\t") | {identifier: "x", properties: {
    hardware: {udid: .[0], marketingName: .[1], reality: .[2], platform: .[3]},
    connection: {transportType: .[4], pairingState: .[5], state: .[6]}, state: {name: .[1], bootState: .[7]}}}]}}' > "$S/iosdev"
}
ago() { local m=$1; shift; touch -t "$(date -r $(( $(date +%s) - m * 60 )) +%Y%m%d%H%M.%S)" "$@"; }   # minutes file...
lease() { # id platform name session [minutes ago] [released_at]
  printf 'platform=%s\nname=%s\nsession=%s\nsince=%s\nreleased_at=%s\nhost=\n' "$2" "$3" "$4" $(( $(date +%s) - ${5:-0} * 60 )) "${6:-}" > "$D/$1"
  ago "${5:-0}" "$D/$1"
}
transcript() { mkdir -p "$(dirname "$H/.claude/projects/p/$1")"; touch "$H/.claude/projects/p/$1"; ago "${2:-0}" "$H/.claude/projects/p/$1"; }   # path [minutes ago]
jf() { sl json --physical | /usr/bin/jq -r "$1"; }   # json field query
pass=0 fail=0
check() { if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; fi; }

echo "== syntax"; check "bash -n" "bash -n '$SCRIPT'"

check "the script's version matches VERSION" '[ "$(sl version)" = "$(tr -d "[:space:]" < VERSION)" ]'

echo "== 1. activity: transcript, subagents, lease since/mtime, acquire refresh"
reset; lease $U1 ios "iPhone 17 Pro" other 0
check "lease without transcript is live right after acquire" '[ "$(jf ".[0].live")" = true ] && [ "$(jf ".[0].shutdownInMin")" = -1 ]'
X=SIM_LEASE_MAX_IOS=1; run_to 5 acquire ios; rc=$?
check "another session can't take it (cap reached -> exit 3)" '[ $rc = 3 ] && grep -q "session=other" "$D/$U1"'
X=""; sl reap; check "reap keeps it" '! grep -q "shutdown $U1" "$S/calls"'
reset; lease $U1 ios "iPhone 17 Pro" other 25; sl reap
check "25 min idle, no transcript: not live, not shut down yet" '[ "$(jf ".[0].live")" = false ] && ! grep -q "shutdown $U1" "$S/calls"'
reset; lease $U1 ios "iPhone 17 Pro" other 31; sl reap
check "31 min idle (stale 20 + grace 10): shut down" 'grep -q "shutdown $U1" "$S/calls"'
reset; lease $U1 ios "iPhone 17 Pro" other 40; transcript other.jsonl 40; transcript other/subagents/agent-a1.jsonl 1
check "fresh subagent transcript keeps the lease live" '[ "$(jf ".[0].live")" = true ]'
reset; lease $U1 ios "iPhone 17 Pro" other 40; transcript other/subagents/agent-a1.jsonl 1
check "subagent transcript found without a main transcript" '[ "$(jf ".[0].live")" = true ]'
reset; lease $U1 ios "iPhone 17 Pro" $ME 15; transcript $ME.jsonl 15
out=$(sl acquire ios 2>/dev/null)
check "re-acquire returns the held device and touches the lease" '[ "$out" = $U1 ] && [ $(( $(date +%s) - $(stat -f %m "$D/$U1") )) -lt 5 ]'
reset; sl acquire ios > /dev/null 2> "$T/err1"; sl acquire ios > /dev/null 2> "$T/err2"
check "missing transcript: one warning, once" 'grep -q "transcript wasn.t found" "$T/err1" && ! grep -q warning "$T/err2"'
reset; transcript $ME.jsonl 0; sl acquire ios > /dev/null 2> "$T/err1"
check "no warning when the transcript exists" '! grep -q warning "$T/err1"'

echo "== 2. stale leases: serial/UDID now runs another device, device gone"
reset; printf 'emulator-5554\tPixel_B\n' > "$S/android"; lease emulator-5554 android Pixel_A other 0; transcript other.jsonl 0
check "json: lease of another AVD on the same serial is ignored" '[ "$(jf ".[] | select(.id==\"emulator-5554\") | .session")" = "" ]'
check "json dropped that lease" '[ ! -f "$D/emulator-5554" ]'
lease emulator-5554 android Pixel_A none 60 1; sl reap
check "reap (adopt off) doesn't kill a hand-started emulator" '! grep -q "emu kill" "$S/calls" && [ ! -f "$D/emulator-5554" ]'
lease emulator-5554 android Pixel_A other 0; out=$(sl acquire android 2>/dev/null)
check "acquire takes the hand-started emulator, leased under its real AVD" '[ "$out" = emulator-5554 ] && grep -q "name=Pixel_B" "$D/emulator-5554"'
reset; lease $U1 ios "iPhone 15" other 0; lease $U2 ios "iPhone 17" other 0; sl json > /dev/null
check "json drops iOS lease with another name and leases of shut down devices" '[ ! -f "$D/$U1" ] && [ ! -f "$D/$U2" ]'
reset; lease $U1 ios "iPhone 15" other 0; lease $U2 ios "iPhone 17" other 0; sleep 300 & L=$!; mkdir "$LOCK"; echo $L > "$LOCK/pid"
run_to 5 json; rc=$?
check "json doesn't wait for a busy lock, nor clean up, nor touch the lock" '[ $rc = 0 ] && [ -f "$D/$U1" ] && [ "$(cat "$LOCK/pid")" = $L ]'
check "json still ignores the mismatched lease" '[ "$(/usr/bin/jq -r ".[0].session" "$T/out")" = "" ]'
kill $L; wait $L 2>/dev/null; rm -rf "$LOCK"
reset; lease $U1 ios "iPhone 17 Pro" other 0; transcript other.jsonl 0
check "json keys unchanged" '[ "$(jf ".[0] | keys | join(\",\")")" = "host,id,lastActive,live,name,pinLeftMin,pinned,platform,session,shutdownInMin" ]'

echo "== 3. acquire --name of a device held by another live session"
reset; lease $U1 ios "iPhone 17 Pro" other 0; transcript other.jsonl 0
run_to 5 acquire ios --name "iPhone 17 Pro"; rc=$?
check "iOS: a free slot makes another simulator with that name, and says it is empty" 'grep -q "EMPTY" "$T/err" && [ $rc = 0 ] && [ "$(cat "$T/out")" != $U1 ] && grep -q "simctl create iPhone 17 Pro com.example.type com.apple.CoreSimulator.SimRuntime.iOS-26-0" "$S/calls" && grep -q "simctl boot $(cat "$T/out")" "$S/calls" && grep -q "session=$ME" "$D/$(cat "$T/out")"'
reset; lease $U1 ios "iPhone 17 Pro" other 0; transcript other.jsonl 0; X=SIM_LEASE_MAX_IOS=1
run_to 5 acquire ios --name "iPhone 17 Pro"; rc=$?
check "iOS: no slot: exit 3, nothing created" '[ $rc = 3 ] && grep -q "is in use" "$T/err" && ! grep -q "simctl create" "$S/calls"'
reset; lease $U1 ios "iPhone 17 Pro" other 0; transcript other.jsonl 0; U3=33333333-3333-3333-3333-333333333333; printf '%s\tiPhone 16\tBooted\n' $U3 >> "$S/ios"; lease $U3 ios "iPhone 16" none 5 $(( $(date +%s) - 300 )); X=SIM_LEASE_MAX_IOS=2
run_to 5 acquire ios --name "iPhone 17 Pro"; rc=$?
check "iOS: a device kept warm makes room for the copy" '[ $rc = 0 ] && grep -q "simctl shutdown $U3" "$S/calls" && grep -q "simctl create" "$S/calls"'
reset; lease $U1 ios "iPhone 17 Pro" other 0; transcript other.jsonl 0; touch "$S/nocreate"
run_to 5 acquire ios --name "iPhone 17 Pro"; rc=$?
check "iOS: a failed create is exit 3, says why, the name stays busy" '[ $rc = 3 ] && grep -q "could not create" "$T/err" && grep -q "is in use" "$T/err" && ! ls "$D"/.create.err >/dev/null 2>&1'
reset; lease $U1 ios "iPhone 17 Pro" other 0; transcript other.jsonl 0
run_to 5 acquire ios --name $U1; rc=$?
check "iOS: a busy UDID isn't copied" '[ $rc = 3 ] && ! grep -q "simctl create" "$S/calls"'
reset; lease $U1 ios "iPhone 17 Pro" other 0; transcript other.jsonl 0
printf '%s\n' "$U2	iPhone 17 Pro	Shutdown" >> "$S/ios"; sed -i '' "/^$U2	iPhone 17	/d" "$S/ios"
out=$(sl acquire ios --name "iPhone 17 Pro" 2>/dev/null)
check "iOS: boots another shutdown simulator with that name" '[ "$out" = $U2 ] && grep -q "simctl boot $U2" "$S/calls"'
reset; printf 'emulator-5554\tPixel_A\n' > "$S/android"; lease emulator-5554 android Pixel_A other 0; transcript other.jsonl 0
run_to 5 acquire android --name Pixel_A; rc=$?
check "Android: exit 3, no boot" '[ $rc = 3 ] && ! grep -q "emulator -avd" "$S/calls"'
run_to 15 acquire android --name Pixel_A --wait 5; rc=$?
check "--wait is honoured, then exit 3" '[ $rc = 3 ]'

echo "== 4. lock ownership, boot timeout"
reset; bash -c 'exit 0' & d=$!; wait $d; mkdir "$LOCK"; echo $d > "$LOCK/pid"
run_to 5 reap; rc=$?; check "lock of a dead PID is broken" '[ $rc = 0 ] && [ ! -d "$LOCK" ]'
reset; sleep 300 & L=$!; mkdir "$LOCK"; ago 30 "$LOCK"; echo $L > "$LOCK/pid"; ago 30 "$LOCK"
run_to 3 reap; rc=$?; check "old lock of a live PID is not broken" '[ $rc = 124 ] && [ "$(cat "$LOCK/pid")" = $L ]'
kill $L; wait $L 2>/dev/null; rm -rf "$LOCK"
reset; mkdir "$LOCK"; ago 11 "$LOCK"; run_to 5 reap; rc=$?; check "PID-less lock older than 10 min is broken" '[ $rc = 0 ] && [ ! -d "$LOCK" ]'
reset; mkdir "$LOCK"; run_to 2 reap; rc=$?; check "fresh PID-less lock is kept" '[ $rc = 124 ] && [ -d "$LOCK" ]'
reset; touch "$S/hanglist"; sl reap & A=$!
for i in $(seq 50); do [ -f "$LOCK/pid" ] && break; sleep 0.1; done
sleep 300 & L=$!; echo $L > "$LOCK/pid"; rm "$S/hanglist"; wait $A
check "EXIT trap leaves a lock that isn't ours" '[ "$(cat "$LOCK/pid" 2>/dev/null)" = $L ]'
kill $L; wait $L 2>/dev/null; rm -rf "$LOCK"
reset; sed -i '' "s/	Booted$/	Shutdown/" "$S/ios"; transcript $ME.jsonl 0; touch "$S/hang"; X=SIM_LEASE_BOOT_TIMEOUT_SEC=2
run_to 10 acquire ios; rc=$?
check "iOS boot wait times out with a clear message, lock released" '[ $rc = 1 ] && grep -q "did not finish booting" "$T/err" && [ ! -d "$LOCK" ]'

echo "== 5. lowercase UDID, no Xcode, SDK paths"
reset; U3=ABCDEF01-2345-6789-ABCD-EF0123456789; printf '%s\tiPad\tBooted\n' $U3 >> "$S/ios"; sl kill $(echo $U3 | tr A-F a-f) > /dev/null
check "kill with a lowercase UDID goes to simctl" 'grep -q "simctl shutdown $U3" "$S/calls" && ! grep -q "^adb -s" "$S/calls"'
reset; sl pin "aaaaaaaa-1111-1111-1111-111111111111" > /dev/null
check "pin with a lowercase UDID is an iOS pin (uppercased)" 'grep -q "^AAAAAAAA-1111-1111-1111-111111111111	[0-9]*$" "$D/.pinned"'
reset; touch "$S/noxcode"; printf 'emulator-5554\tPixel_A\n' > "$S/android"; sl json > "$T/out"; sl status > /dev/null; sl reap
check "no Xcode: json/status/reap never run xcrun" '! grep -q xcrun "$S/calls" && [ "$(/usr/bin/jq -r "map(.platform) | join(\",\")" "$T/out")" = android ]'
check "Intel Homebrew Android SDK is searched" 'grep -q /usr/local/share/android-commandlinetools "$SCRIPT"'

echo "== 6. a full cap only blocks when nothing can be freed"
reset; lease $U1 ios "iPhone 17 Pro" none 5 $(( $(date +%s) - 300 )); transcript $ME.jsonl 0; X=SIM_LEASE_MAX_IOS=1
out=$(sl acquire ios --name "iPhone 17" 2>/dev/null); rc=$?
check "a device kept warm makes room for the named one" '[ $rc = 0 ] && [ "$out" = $U2 ] && grep -q "simctl shutdown $U1" "$S/calls" && grep -q "simctl boot $U2" "$S/calls"'
reset; lease $U1 ios "iPhone 17 Pro" none 5 $(( $(date +%s) - 300 )); printf '%s\n' $U1 > "$D/.pinned"; transcript $ME.jsonl 0; X=SIM_LEASE_MAX_IOS=1
run_to 5 acquire ios --name "iPhone 17"; rc=$?
check "a pinned device isn't freed: exit 3" '[ $rc = 3 ] && ! grep -q "simctl shutdown" "$S/calls" && grep -q "cap of 1" "$T/err"'
reset; transcript $ME.jsonl 0; X=SIM_LEASE_MAX_IOS=1
run_to 5 acquire ios --name "iPhone 17"; rc=$?
check "a hand-started device isn't freed, and the error doesn't call it in use" '[ $rc = 3 ] && ! grep -q "simctl shutdown" "$S/calls" && ! grep -q "in use" "$T/err" && grep -q "test is blocked" "$T/err"'
reset; lease $U1 ios "iPhone 17 Pro" other 0; transcript other.jsonl 0; transcript $ME.jsonl 0; X=SIM_LEASE_MAX_IOS=1
run_to 5 acquire ios --name "iPhone 17"; rc=$?
check "a device in use isn't freed" '[ $rc = 3 ] && ! grep -q "simctl shutdown" "$S/calls"'
reset; lease $U1 ios "iPhone 17 Pro" unmanaged 5 $(date +%s); transcript $ME.jsonl 0; X="SIM_LEASE_MAX_IOS=1 SIM_LEASE_ADOPT_UNMANAGED=1"
run_to 5 acquire ios --name "iPhone 17"; rc=$?
check "an adopted hand-started device isn't freed" '[ $rc = 3 ] && ! grep -q "simctl shutdown" "$S/calls"'
reset; lease $U1 ios "iPhone 17 Pro" other 25; transcript other.jsonl 25; transcript $ME.jsonl 0; X=SIM_LEASE_MAX_IOS=1
run_to 5 acquire ios --name "iPhone 17"; rc=$?
check "a session gone idle keeps its grace period" '[ $rc = 3 ] && ! grep -q "simctl shutdown" "$S/calls"'
reset; printf 'Pixel_A\n' > "$S/avds"; printf 'emulator-5554\tPixel_A\n' > "$S/android"; lease emulator-5554 android Pixel_A other 0; transcript other.jsonl 0; transcript $ME.jsonl 0
run_to 15 acquire android --wait 3; rc=$?
check "every device busy under the cap: --wait is honoured, then exit 3, not an error" '[ $rc = 3 ] && grep -q "every android device is in use" "$T/err"'
reset; printf 'Pixel_A\n' > "$S/avds"; transcript $ME.jsonl 0
run_to 5 acquire ios --name "iPhone 99"; rc=$?
check "an unknown device name is an error, not exit 3" '[ $rc = 1 ] && grep -q "no free ios device" "$T/err"'

echo "== 7. a boot doesn't hold the lock"
reset; lease $U1 ios "iPhone 17 Pro" holder 0; transcript holder.jsonl 0; transcript booter.jsonl 0; transcript third.jsonl 0; touch "$S/hang"
ME=booter; sl acquire ios > "$T/booted" 2> /dev/null & A=$!
for i in $(seq 50); do grep -q bootstatus "$S/calls" && break; sleep 0.1; done
ME=holder; run_to 4 acquire ios; rc=$?
check "the holder refreshes its lease during another session's boot" '[ $rc = 0 ] && [ "$(cat "$T/out")" = $U1 ]'
ME=third; X=SIM_LEASE_MAX_IOS=2; run_to 4 acquire ios; rc=$?
check "the device being booted fills its slot and can't be taken" '[ $rc = 3 ] && grep -q booting "$T/err"'
X=""; run_to 4 shutdown-idle; check "shutdown-idle spares a device being booted" '! grep -q "simctl shutdown $U2" "$S/calls"'
rm "$S/hang"; wait $A
check "the boot ends with a lease and no reservation" '[ "$(cat "$T/booted")" = $U2 ] && grep -q "session=booter" "$D/$U2" && ! ls "$D"/.boot.* >/dev/null 2>&1'
ME=me-session
reset; U3=33333333-3333-3333-3333-333333333333; printf '%s\tiPhone 17\tShutdown\n' $U3 >> "$S/ios"; sed -i '' "/^$U1/d" "$S/ios"; touch "$S/hang"; transcript a.jsonl 0; transcript b.jsonl 0
ME=a; sl acquire ios > "$T/a" 2> /dev/null & A=$!
for i in $(seq 50); do grep -q bootstatus "$S/calls" && break; sleep 0.1; done
ME=b; sl acquire ios > "$T/b" 2> /dev/null & B=$!
for i in $(seq 50); do [ "$(grep -c bootstatus "$S/calls")" = 2 ] && break; sleep 0.1; done
rm "$S/hang"; wait $A $B; ME=me-session
check "two boots at once take two different devices" '[ -s "$T/a" ] && [ -s "$T/b" ] && [ "$(cat "$T/a")" != "$(cat "$T/b")" ]'
reset; sed -i '' "s/	Booted$/	Shutdown/" "$S/ios"; bash -c 'exit 0' & d=$!; wait $d; printf 'ios\t%s\tiPhone 17 Pro\n' $U1 > "$D/.boot.$d"; transcript $ME.jsonl 0
out=$(sl acquire ios 2>/dev/null)
check "the reservation of a dead process is ignored and removed" '[ "$out" = $U1 ] && [ ! -f "$D/.boot.$d" ]'
reset; sed -i '' "s/	Booted$/	Shutdown/" "$S/ios"; sleep 300 & L=$!; printf 'ios\t%s\tiPhone 17 Pro\n' $U1 > "$D/.boot.$L"; ago 40 "$D/.boot.$L"; transcript $ME.jsonl 0
out=$(sl acquire ios 2>/dev/null)
check "a reservation too old for a boot is ignored, even if its PID is alive" '[ "$out" = $U1 ] && [ ! -f "$D/.boot.$L" ]'
kill $L; wait $L 2>/dev/null
reset; sed -i '' "s/	Booted$/	Shutdown/" "$S/ios"; transcript $ME.jsonl 0; touch "$S/hang"
sl acquire ios > "$T/out" 2> "$T/err" & A=$!
for i in $(seq 50); do grep -q bootstatus "$S/calls" && break; sleep 0.1; done
sl kill $U1 > /dev/null; rm "$S/hang"; wait $A; rc=$?
check "a device shut down during its boot isn't handed out" '[ $rc = 1 ] && [ ! -s "$T/out" ] && grep -q "shut down while" "$T/err" && [ ! -f "$D/$U1" ]'
reset; touch "$S/race"; transcript $ME.jsonl 0; sed -i '' "/^$U1/d;/^$U2/d" "$S/ios"
out=$(sl acquire android 2>/dev/null)
check "Android: the serial returned is the AVD's, not another session's new emulator" '[ "$out" = emulator-5556 ] && grep -q "name=Pixel_A" "$D/$out"'
reset; printf 'emulator-5554\tPixel_A\n' > "$S/android"; lease emulator-5554 android Pixel_A none 5 $(( $(date +%s) - 300 )); transcript $ME.jsonl 0; X=SIM_LEASE_MAX_ANDROID=1
: > "$S/calls"; run_to 15 acquire android --name Pixel_B; rc=$?
check "Android: a warm emulator makes room, and the new one may take its serial" '[ $rc = 0 ] && [ "$(cat "$T/out")" = emulator-5554 ] && grep -q "name=Pixel_B" "$D/emulator-5554"'

echo "== 8. without --name, iOS only reuses an iPhone"
reset; sed -i '' "/^$U1/d" "$S/ios"; printf '%s\tiPad Pro 13-inch\tBooted\n' $U1 >> "$S/ios"; transcript $ME.jsonl 0
out=$(sl acquire ios 2>/dev/null)
check "an idle iPad is skipped, an iPhone is booted" '[ "$out" = $U2 ]'
out=$(sl acquire ios --name "iPad Pro 13-inch" 2>/dev/null)
check "--name still gets the iPad" '[ "$out" = $U1 ]'

echo "== 9. default caps follow the Mac's memory"
caps() { sl config json | /usr/bin/jq -r '"\(.SIM_LEASE_MAX_IOS) \(.SIM_LEASE_MAX_ANDROID)"'; }
reset; echo 8 > "$S/memgb"; check "8 GB: 2 iOS, 1 Android" '[ "$(caps)" = "2 1" ]'
echo 16 > "$S/memgb"; check "16 GB: 2 iOS, 1 Android" '[ "$(caps)" = "2 1" ]'
echo 36 > "$S/memgb"; check "36 GB: 2 iOS, 1 Android" '[ "$(caps)" = "2 1" ]'
echo 48 > "$S/memgb"; check "48 GB: 3 iOS, 1 Android" '[ "$(caps)" = "3 1" ]'
echo 64 > "$S/memgb"; check "64 GB: 5 iOS, 2 Android" '[ "$(caps)" = "5 2" ]'
echo 128 > "$S/memgb"; check "128 GB: 10 iOS (the maximum), 4 Android" '[ "$(caps)" = "10 4" ]'
touch "$S/nomem"; check "unknown memory: the minimum" '[ "$(caps)" = "2 1" ]'; rm "$S/nomem"
echo 64 > "$S/memgb"; check "suggested values are reported" '[ "$(sl config json | /usr/bin/jq -c .suggested)" = "{\"ios\":5,\"android\":2}" ]'
sl config set SIM_LEASE_MAX_IOS 3 > /dev/null
check "a value the user set wins, the suggestion stays" '[ "$(caps)" = "3 2" ] && [ "$(sl config json | /usr/bin/jq .suggested.ios)" = 5 ]'
sl config reset SIM_LEASE_MAX_IOS; check "reset goes back to the suggestion" '[ "$(caps)" = "5 2" ]'
rm -f "$H/.claude/sim-lease.conf"

echo "== 10. pins lapse after SIM_LEASE_PIN_HOURS"
reset; lease $U1 ios "iPhone 17 Pro" none 60 $(( $(date +%s) - 3600 )); sl pin $U1 > /dev/null; sl reap
check "a fresh pin keeps a released device on" '! grep -q "simctl shutdown" "$S/calls" && [ "$(jf ".[0].pinned")" = true ] && [ "$(jf ".[0].pinLeftMin")" -ge 718 ]'
printf '%s\t%s\n' $U1 $(( $(date +%s) - 13 * 3600 )) > "$D/.pinned"; sl reap
check "after 12 h the pin lapses and the idle device is shut down" 'grep -q "simctl shutdown $U1" "$S/calls" && ! grep -q $U1 "$D/.pinned" && grep -q "pin lapsed $U1" "$D/sim-lease.log"'
reset; lease $U1 ios "iPhone 17 Pro" none 60 $(( $(date +%s) - 3600 )); printf '%s\n' $U1 > "$D/.pinned"; ago $(( 13 * 60 )) "$D/.pinned"; sl reap
check "a pin from an older version counts from the file's date" 'grep -q "simctl shutdown $U1" "$S/calls"'
reset; lease $U1 ios "iPhone 17 Pro" none 60 $(( $(date +%s) - 3600 )); printf '%s\n' $U1 > "$D/.pinned"; sl reap
check "a recent pin from an older version is kept, with a time" '! grep -q "simctl shutdown" "$S/calls" && grep -q "^$U1	[0-9]*$" "$D/.pinned"'
reset; lease $U1 ios "iPhone 17 Pro" none 60 $(( $(date +%s) - 3600 )); printf '%s\t%s\n' $U1 $(( $(date +%s) - 999 * 3600 )) > "$D/.pinned"; X=SIM_LEASE_PIN_HOURS=0; sl reap
check "SIM_LEASE_PIN_HOURS=0: pins never lapse" '! grep -q "simctl shutdown" "$S/calls" && [ "$(jf ".[0].pinLeftMin")" = -1 ] && [ "$(jf ".[0].pinned")" = true ]'
reset; sl pin $U1 > /dev/null; sl unpin $U1 > /dev/null
check "unpin removes the pin" '! grep -q $U1 "$D/.pinned"'
reset; lease $U1 ios "iPhone 17 Pro" none 60 $(( $(date +%s) - 3600 )); printf '%s\n' $U1 > "$D/.pinned"; ago $(( 13 * 60 )) "$D/.pinned"; sl pin $U2 > /dev/null
check "pinning another device doesn't renew an old untimed pin" '! grep -q $U1 "$D/.pinned" && grep -q $U2 "$D/.pinned"'
reset; lease $U1 ios "iPhone 17 Pro" none 60 $(( $(date +%s) - 3600 )); printf '%s\t%s\n' $U1 $(( $(date +%s) - 12 * 3600 - 30 )) > "$D/.pinned"
check "a pin that lapsed seconds ago no longer counts" '[ "$(jf ".[0].pinned")" = false ]'

echo "== 11. the app the session runs in"
reset; sed -i '' "s/	Booted$/	Shutdown/" "$S/ios"; transcript $ME.jsonl 0; X="CLAUDE_CODE_ENTRYPOINT=t3-code T3CODE_THREAD_ID=thread-42"; sl acquire ios > /dev/null 2>&1
check "a T3 Code session records its thread" '[ "$(jf ".[0].host")" = "t3:thread-42" ]'
reset; sed -i '' "s/	Booted$/	Shutdown/" "$S/ios"; transcript $ME.jsonl 0; X="CLAUDE_CODE_HOST_SESSION_ID=local_7 CLAUDE_CODE_ENTRYPOINT=t3-code T3CODE_THREAD_ID=thread-42"; sl acquire ios > /dev/null 2>&1
check "the desktop app's session id wins" '[ "$(jf ".[0].host")" = "local_7" ]'
reset; sed -i '' "s/	Booted$/	Shutdown/" "$S/ios"; transcript $ME.jsonl 0; X="CLAUDE_CODE_ENTRYPOINT=cli T3CODE_THREAD_ID=thread-42"; sl acquire ios > /dev/null 2>&1
check "a session that only inherited the thread id doesn't record it" '[ "$(jf ".[0].host")" = "" ]'

echo "== 12. physical devices: listed and leased, never acted on"
R=R3CRA0413MM P1=00008101-001A2B3C4D5E001E P2=00008120-0011223344556677
phones() { # the S21 by USB, plus devices that must never be offered: network, mDNS, unauthorized
  printf '%s\n' "$R	device usb:1-1 product:p3sxeea model:SM_G998B device:p3s transport_id:3" \
    "192.168.1.20:5555	device product:x model:Net_Phone transport_id:4" \
    "adb-ABC123-xyz._adb-tls-connect._tcp	device product:x model:Mdns_Phone transport_id:5" \
    "UNAUTH42	unauthorized usb:1-2 transport_id:6" > "$S/usb"
  printf '%s\n' "$P1	Test iPhone	physical	iOS	wired	paired	connected	booted" \
    "$P2	Wifi iPhone	physical	iOS	localNetwork	paired	connected	booted" \
    "$U1	iPhone 17 Pro	simulated	iOS	sameMachine	paired	connected	booted" | iosdev
}
other() { local o=$ME; ME=$1; shift; "$@"; local rc=$?; ME=$o; return $rc; }   # session cmd...
nohw() { ! grep -qE "adb -s ($R|UNAUTH42|192\.168|adb-ABC)|xcrun devicectl [^l]|xcrun devicectl list [^d]|$P1.*(shutdown|boot|erase|install)" "$S/calls"; }

reset; phones; transcript $ME.jsonl 0
check "json lists the USB phone and the wired iPhone, with their state" '[ "$(jf "[.[] | select(.physical) | \"\(.platform) \(.id) \(.state) \(.connection)\"] | join(\",\")")" = "android $R available usb,android UNAUTH42 unauthorized usb,ios $P1 available usb" ]'
check "json: network, mDNS, Wi-Fi and simulators are not physical devices" '! sl json --physical | grep -qE "192\.168|adb-ABC|Wifi iPhone" && [ "$(jf "[.[] | select(.physical) | .id] | index(\"$U1\")")" = null ]'
check "json: physical entries can't be pinned nor shut down; virtual keys unchanged" '[ "$(jf "[.[] | select(.physical) | \"\(.pinned) \(.shutdownInMin) \(.pinLeftMin)\"] | unique | join(\",\")")" = "false -1 -1" ] && [ "$(jf ".[] | select(.physical | not) | keys | join(\",\")")" = "host,id,lastActive,live,name,pinLeftMin,pinned,platform,session,shutdownInMin" ]'
check "plain json (SimBar 1.2.0 and older) leaves phones out" '[ "$(sl json | /usr/bin/jq "[.[] | select(.physical)] | length")" = 0 ] && ! sl json | grep -q "$R"'
check "status shows them as physical" 'sl status | grep "$R" | grep -q "physical, USB, free" && sl status | grep "UNAUTH42" | grep -q unauthorized'
out=$(sl acquire android 2>/dev/null)
check "plain acquire android never picks the phone: it boots an emulator" '[ "$out" = emulator-5554 ] && [ ! -d "$D/.physical" ]'
out=$(sl acquire ios 2>/dev/null)
check "plain acquire ios never picks the iPhone" '[ "$out" = $U1 ]'
check "no command was sent to a phone" 'nohw'

reset; phones; transcript $ME.jsonl 0
out=$(sl acquire android --physical 2>/dev/null); rc=$?
check "acquire android --physical leases the USB phone" '[ $rc = 0 ] && [ "$out" = $R ] && grep -q "session=$ME" "$D/.physical/android-$R" && grep -q physical=1 "$D/.physical/android-$R"'
out=$(sl acquire android --serial $R 2>/dev/null); rc=$?
check "acquire again: the same phone (idempotent)" '[ $rc = 0 ] && [ "$out" = $R ] && [ "$(ls "$D/.physical" | wc -l | tr -d " ")" = 1 ]'
check "json: leased by this session, live" '[ "$(jf ".[] | select(.id==\"$R\") | \"\(.session) \(.live)\"")" = "$ME true" ]'
other s2 run_to 10 acquire android --physical; rc=$?
check "another session: busy (exit 3), the lease keeps its owner" '[ $rc = 3 ] && grep -q "in use by another session" "$T/err" && grep -q "session=$ME" "$D/.physical/android-$R"'
other s2 run_to 10 acquire android --serial UNAUTH42; rc=$?
check "an unauthorized phone is refused with what to do" '[ $rc = 1 ] && grep -q "accept the USB debugging prompt" "$T/err"'
X=SIM_LEASE_MAX_ANDROID=1; out=$(sl acquire android 2>/dev/null)
check "the phone doesn't count in the cap: an emulator still boots" '[ "$out" = emulator-5554 ]'; X=""
out=$(sl acquire ios --serial $(echo $P1 | tr A-F a-f) 2>/dev/null)
check "iOS --serial: a lowercase UDID gets the wired iPhone" '[ "$out" = $P1 ] && [ -f "$D/.physical/ios-$P1" ]'
check "still no command sent to a phone" 'nohw'

echo "== 13. physical: refused actions and IDs"
reset; phones; transcript $ME.jsonl 0; sl acquire android --physical > /dev/null 2>&1; : > "$S/calls"
for c in "kill $R" "pin $R" "unpin $R" "kill $P1" "pin $P1" "kill UNAUTH42" "kill R3CRA0413MX" "kill 192.168.1.20:5555"; do
  sl $c > /dev/null 2> "$T/err"; rc=$?
  check "$c: refused (exit 2)" '[ $rc = 2 ]'
done
sl pin R3CRA0413MX > /dev/null 2>&1; rc=$?; check "pin of an unplugged, unleased phone serial: refused (exit 2)" '[ $rc = 2 ]'
sl pin Pixel_A > /dev/null 2>&1; rc=$?; check "pin of an AVD name still works" '[ $rc = 0 ] && grep -q "^Pixel_A	" "$D/.pinned"'; sl unpin Pixel_A > /dev/null
check "pin/unpin left .pinned alone" '[ ! -s "$D/.pinned" ]'
for a in "--serial bad;id" "--serial emulator-5554" "--serial ../x" "--serial $U1" "--physical --name Pixel_A"; do
  p=android; [ "$a" = "--serial $U1" ] && p=ios
  sl acquire $p $a > /dev/null 2>&1; rc=$?
  check "acquire $p $a: refused (exit 2)" '[ $rc = 2 ]'
done
sl acquire ios --serial 0000 > /dev/null 2>&1; check "acquire ios --serial with a non-UDID: exit 2" '[ $? = 2 ]'
sed -i "" "s/^since=.*/since=1/" "$D/.physical/android-$R"; ago 120 "$D/.physical/android-$R"; rm -f "$H/.claude/projects/p/$ME.jsonl"
printf 'platform=android\nname=SM_G998B\nsession=none\nsince=1\nreleased_at=1\nhost=\n' > "$D/$R"   # a forged virtual lease on the phone
X=SIM_LEASE_ADOPT_UNMANAGED=1 sl reap; X=SIM_LEASE_ADOPT_UNMANAGED=1 sl shutdown-idle > /dev/null 2>&1
check "reap, shutdown-idle and adoption leave the phone alone" 'nohw && ! grep -q "emu kill" "$S/calls" && [ ! -f "$D/$R" ]'
check "the idle session's phone lease expired (file only)" '[ ! -f "$D/.physical/android-$R" ] && grep -q "physical lease expired: android $R" "$D/sim-lease.log"'
reset; printf '%s\n' "SAME1	device usb:1-1 model:A transport_id:1" "SAME1	device usb:1-2 model:B transport_id:2" > "$S/usb"
check "two devices with the same serial: id-conflict" '[ "$(jf "[.[] | select(.id==\"SAME1\") | .state] | unique | join(\",\")")" = id-conflict ]'
sl acquire android --serial SAME1 > /dev/null 2>&1; check "id-conflict can't be leased" '[ $? = 1 ] && [ ! -d "$D/.physical" ]'
reset; printf '%s\n' "$P1	device usb:1-1 model:A transport_id:1" > "$S/usb"; printf '%s\n' "$P1	Test iPhone	physical	iOS	wired	paired	connected	booted" | iosdev
check "an Android serial equal to an iPhone UDID: both id-conflict" '[ "$(jf "[.[] | select(.physical) | .state] | join(\",\")")" = "id-conflict,id-conflict" ]'
reset; printf '%s\n' "$P1	Old iPhone	physical	iOS	wired	unpaired	disconnected	booted" | iosdev
sl acquire ios --physical > /dev/null 2> "$T/err"; check "unpaired iPhone: refused, says Trust" '[ $? = 1 ] && grep -q "tap Trust" "$T/err"'
reset; /usr/bin/jq -n --arg u $P1 '{result: {devices: [{hardwareProperties: {udid: $u, reality: "physical", platform: "iOS", marketingName: "iPhone"},
  connectionProperties: {transportType: "wired", pairingState: "paired", tunnelState: "connected"}, deviceProperties: {name: "Old Xcode", bootState: "booted"}}]}}' > "$S/iosdev"
check "devicectl JSON from Xcode 26 and older is read too" '[ "$(jf ".[] | select(.physical) | \"\(.id) \(.name) \(.state)\"")" = "$P1 Old Xcode available" ]'

echo "== 14. physical: release, unplug, expiry, wait, timeouts, concurrency"
reset; phones; transcript $ME.jsonl 0; transcript s2.jsonl 0; sl acquire android --physical > /dev/null 2>&1
other s2 sl release $R > /dev/null 2>&1; rc=$?
check "another session can't release it" '[ $rc = 1 ] && [ -f "$D/.physical/android-$R" ]'
other s2 sl release > /dev/null 2>&1; check "nor a release of everything it holds" '[ -f "$D/.physical/android-$R" ]'
sed -i '' "/^$R/d" "$S/usb"
check "unplugged: listed as disconnected, still leased" '[ "$(jf ".[] | select(.id==\"$R\") | \"\(.state) \(.session) \(.available)\"")" = "disconnected $ME false" ]'
run_to 10 acquire android --serial $R; rc=$?
check "acquire while unplugged: fails, says the lease is kept" '[ $rc = 1 ] && grep -q "lease is kept" "$T/err" && [ -f "$D/.physical/android-$R" ]'
phones; other s2 run_to 10 acquire android --physical; rc=$?
check "plugged back in: another session still cannot take it" '[ $rc = 3 ]'
out=$(sl acquire android --physical 2>/dev/null); check "plugged back in: the owner gets it again" '[ "$out" = $R ]'
sl release $R > /dev/null; check "the owner releases it: lease removed" '[ ! -f "$D/.physical/android-$R" ]'
sl acquire android --physical > /dev/null 2>&1; echo '{"session_id":"'$ME'"}' | sl release-session
check "release-session releases it" '[ ! -f "$D/.physical/android-$R" ]'
reset; phones; transcript s2.jsonl 0; other s2 sl acquire android --physical > /dev/null 2>&1
sed -i "" "s/^since=.*/since=1/" "$D/.physical/android-$R"; ago 40 "$D/.physical/android-$R"; transcript s2.jsonl 40
sl release $R > /dev/null 2>&1; rc=$?
check "release ID of another session's expired lease: pruned, not an error" '[ $rc = 0 ] && [ ! -f "$D/.physical/android-$R" ]'
transcript s2.jsonl 0; other s2 sl acquire android --physical > /dev/null 2>&1
start=$(date +%s); run_to 15 acquire android --physical --wait 3; rc=$?; took=$(( $(date +%s) - start ))
check "--wait 3 on a busy phone: exit 3 after about 3 s" '[ $rc = 3 ] && [ $took -ge 3 ] && [ $took -le 8 ]'
( sleep 2; ME=s2 sl release $R > /dev/null ) & sl acquire android --physical --wait 20 > "$T/out" 2>/dev/null; rc=$?; wait
check "--wait: gets the phone once its owner releases it" '[ $rc = 0 ] && [ "$(cat "$T/out")" = $R ] && grep -q "session=$ME" "$D/.physical/android-$R"'
reset; phones; transcript s2.jsonl 40; other s2 sl acquire android --physical > /dev/null 2>&1; sed -i "" "s/^since=.*/since=1/" "$D/.physical/android-$R"; ago 40 "$D/.physical/android-$R"
out=$(sl acquire android --physical 2>/dev/null); check "an idle session's lease expires: another session gets the phone" '[ "$out" = $R ] && grep -q "session=$ME" "$D/.physical/android-$R"'
reset; phones; touch "$S/hangadb" "$S/hangdc"; X=SIM_LEASE_DISCOVERY_TIMEOUT_SEC=1
start=$(date +%s); run_to 10 json --physical; rc=$?; took=$(( $(date +%s) - start ))
check "a hung adb or devicectl: json still answers within the discovery timeout, without phones" '[ $rc = 0 ] && [ $took -le 5 ] && [ "$(/usr/bin/jq "[.[] | select(.physical)] | length" "$T/out")" = 0 ]'
run_to 10 acquire android --physical; rc=$?; check "acquire --physical: no device (exit 1), not a hang" '[ $rc = 1 ]'
rm -f "$S/hangadb" "$S/hangdc"; X=""
reset; phones; printf '%s\n' "SECOND9	device usb:1-3 model:Pixel_8 transport_id:7" >> "$S/usb"; transcript $ME.jsonl 0
sl acquire android --serial $R > /dev/null 2>&1; sed -i "" "s/^$R	device/$R	offline/" "$S/usb"
sl acquire android --physical > /dev/null 2> "$T/err"; rc=$?
check "the session's phone briefly offline: acquire fails, no second phone taken" '[ $rc = 1 ] && grep -q offline "$T/err" && [ ! -f "$D/.physical/android-SECOND9" ]'
sed -i '' "/^$R/d" "$S/usb"; sl acquire android --physical > /dev/null 2> "$T/err"; rc=$?
check "the session's phone unplugged: acquire fails, no second phone taken" '[ $rc = 1 ] && grep -q "not plugged in" "$T/err" && [ ! -f "$D/.physical/android-SECOND9" ]'
out=$(sl acquire android --serial SECOND9 2>/dev/null); check "...but --serial still leases the one asked for" '[ "$out" = SECOND9 ] && [ -f "$D/.physical/android-$R" ]'
check "no devicectl temp file left behind" '! ls -A "$D" | grep -q "^\.devicectl"'
reset; phones; for i in 1 2 3 4 5; do transcript c$i.jsonl 0; done
for i in 1 2 3 4 5; do ( ME=c$i sl acquire android --physical > "$T/c$i.out" 2>/dev/null; echo $? > "$T/c$i.rc" ) & done; wait
won=$(grep -l '^0$' "$T"/c*.rc | wc -l | tr -d ' '); busy=$(grep -l '^3$' "$T"/c*.rc | wc -l | tr -d ' ')
check "5 sessions at once: exactly one gets the phone, 4 are told it is busy" '[ "$won" = 1 ] && [ "$busy" = 4 ] && [ "$(ls "$D/.physical" | wc -l | tr -d " ")" = 1 ]'
w=$(basename "$(grep -l '^0$' "$T"/c*.rc)" .rc); check "the winner is the lease owner" 'grep -q "session=$w" "$D/.physical/android-$R"'
check "after all of it, no command was ever sent to a phone" 'nohw'

echo; echo "$pass passed, $fail failed"; [ "$fail" = 0 ]
