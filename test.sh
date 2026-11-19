#!/bin/bash
# Install the app on fresh simulators and fail if it does not stay running.
# usage: test.sh <app_tarball_url> <bundle_id> newest <how many newest iPhones>
set -uo pipefail
URL=$1; BID=$2; N=${4:-3}; SETTLE=45
mkdir -p app out
curl -fsSL "$URL" -o app.tgz && tar xzf app.tgz -C app || { echo "::error::could not download the app"; exit 1; }
APP=$(find app -maxdepth 3 -name '*.app' -type d | head -1)
[ -n "$APP" ] || { echo "::error::no .app in the tarball"; exit 1; }
EXE=$(plutil -extract CFBundleExecutable raw "$APP/Info.plist")
echo "app: $APP  exe: $EXE  built with Xcode $(plutil -extract DTXcode raw "$APP/Info.plist") / $(plutil -extract DTSDKName raw "$APP/Info.plist")"

# Newest iOS runtime on this image, and the newest iPhones it supports

read RT RTNAME < <(xcrun simctl list runtimes -j | python3 -c '
import json,sys
rs=[r for r in json.load(sys.stdin)["runtimes"] if r["platform"]=="iOS" and r["isAvailable"]]
r=max(rs,key=lambda r:[int(x) for x in r["version"].split(".")]); print(r["identifier"], r["name"].replace(" ","_"))')
# Newest iPhones = highest minRuntimeVersion among iPhone types this runtime supports.
DEVS=()
while IFS= read -r line; do DEVS+=("$line"); done < <(python3 - "$RT" "$N" <<'PY'
import json,subprocess,sys
rt,n=sys.argv[1],int(sys.argv[2])
J=lambda *a: json.loads(subprocess.check_output(["xcrun","simctl","list",*a,"-j"]))
sup={d["identifier"] for r in J("runtimes")["runtimes"] if r["identifier"]==rt for d in r["supportedDeviceTypes"]}
ph=[d for d in J("devicetypes")["devicetypes"] if d.get("productFamily")=="iPhone" and d["identifier"] in sup]
ph.sort(key=lambda d:(d.get("minRuntimeVersion",0),d["name"]),reverse=True)
for d in ph[:n]: print(d["identifier"]+"|"+d["name"])
PY
)
echo "runtime: $RTNAME   devices: ${DEVS[*]#*|}"

fail=0; summary=""
for d in "${DEVS[@]}"; do
  TYPE=${d%%|*}; NAME=${d#*|}; TAG="${NAME// /_}_$RTNAME"
  U=$(xcrun simctl create "t-$TAG" "$TYPE" "$RT")
  xcrun simctl boot "$U"; xcrun simctl bootstatus "$U" -b >/dev/null
  xcrun simctl install "$U" "$APP" || { echo "::error::$NAME: install failed"; fail=1; summary+="FAIL $NAME $RTNAME (install)\n"; continue; }
  # Older "simulator" EAS builds crash ON PURPOSE once, 5 s after first launch,
  # to prove Sentry works (EXPO_PUBLIC_SENTRY_TEST_CRASH). Mark that as already
  # done so only a real crash fails the test. The gate itself uses the clean
  # "launchtest" profile, which has no test crash.
  DATA=$(xcrun simctl get_app_container "$U" "$BID" data)
  mkdir -p "$DATA/Library/Application Support/$BID/RCTAsyncLocalStorage_V1"
  echo '{"sentryTestCrashDone":"1"}' > "$DATA/Library/Application Support/$BID/RCTAsyncLocalStorage_V1/manifest.json"
  ok=1
  for round in 1 2; do   # cold launch, then a second cold relaunch
    touch /tmp/mark
    xcrun simctl launch "$U" "$BID" >/dev/null || { ok=0; echo "$NAME: launch command failed"; break; }
    sleep $SETTLE
    alive=$(xcrun simctl spawn "$U" launchctl list | awk -v b="UIKitApplication:$BID" 'index($3,b)==1 && $1 ~ /^[0-9]+$/' | wc -l)
    crash=$(find ~/Library/Logs/DiagnosticReports -newer /tmp/mark -name "${EXE}*" 2>/dev/null)
    xcrun simctl io "$U" screenshot "out/${TAG}_launch$round.png" >/dev/null 2>&1
    if [ -n "$crash" ] || [ "$alive" -eq 0 ]; then
      ok=0; echo "::error::$NAME on $RTNAME: app is not running ${SETTLE}s after launch $round"
      for c in $crash; do cp "$c" out/; grep -m5 -E 'NoSceneLifecycle|"exception"|EXC_|abort' "$c" | head -5; done
      break
    fi
    xcrun simctl terminate "$U" "$BID" >/dev/null 2>&1; sleep 2
  done
  [ $ok -eq 1 ] && summary+="PASS $NAME $RTNAME\n" || { summary+="FAIL $NAME $RTNAME\n"; fail=1; }
  xcrun simctl shutdown "$U"; xcrun simctl delete "$U"
done
[ ${#DEVS[@]} -gt 0 ] || { echo "::error::no iPhone simulators found"; fail=1; }
printf "$summary" | tee out/summary.txt; printf "$summary" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
exit $fail
