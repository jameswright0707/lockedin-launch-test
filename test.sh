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
# (Apple lists device types oldest -> newest).
read RT RTNAME < <(xcrun simctl list runtimes -j | python3 -c '
import json,sys
rs=[r for r in json.load(sys.stdin)["runtimes"] if r["platform"]=="iOS" and r["isAvailable"]]
r=max(rs,key=lambda r:[int(x) for x in r["version"].split(".")]); print(r["identifier"], r["name"].replace(" ","_"))')
mapfile -t DEVS < <(xcrun simctl list runtimes -j | python3 -c '
import json,sys
r=[r for r in json.load(sys.stdin)["runtimes"] if r["identifier"]=="'"$RT"'"][0]
ph=[d for d in r["supportedDeviceTypes"] if d["productFamily"]=="iPhone"]
for d in ph[-'"$N"':]: print(d["identifier"]+"|"+d["name"])')
echo "runtime: $RTNAME   devices: ${DEVS[*]#*|}"

fail=0; summary=""
for d in "${DEVS[@]}"; do
  TYPE=${d%%|*}; NAME=${d#*|}; TAG="${NAME// /_}_$RTNAME"
  U=$(xcrun simctl create "t-$TAG" "$TYPE" "$RT")
  xcrun simctl boot "$U"; xcrun simctl bootstatus "$U" -b >/dev/null
  xcrun simctl install "$U" "$APP" || { echo "::error::$NAME: install failed"; fail=1; summary+="FAIL $NAME $RTNAME (install)\n"; continue; }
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
printf "$summary" | tee out/summary.txt; printf "$summary" >> "$GITHUB_STEP_SUMMARY"
exit $fail
