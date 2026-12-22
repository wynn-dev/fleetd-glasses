#!/bin/bash
# run.sh <side> <folder> <shots|measure|big>
set -u
SIDE=$1; DIR=$2; WHAT=$3; HERE=$(cd "$(dirname "$0")" && pwd); OUT=$HERE/out; mkdir -p "$OUT"; [ "$SIDE" = after ] && FLAGS="SWIFT_ACTIVE_COMPILATION_CONDITIONS=LAB_AFTER"
cd "$DIR"
if [ ! -d "/tmp/dd-$SIDE" ]; then
  cp "$HERE/Lab.swift.txt" App/Sources/Lab.swift
  MOD='.modifier(Lab(model: model))'
  if [ "$SIDE" = after ]; then cp "$HERE/LabSheets.swift.txt" App/Sources/LabSheets.swift; MOD="$MOD.modifier(LabSheets(model: model))"; fi
  sed -i '' "s/                .environment(model)\$/                .environment(model)$MOD/" App/Sources/FleetdGlassesApp.swift
  xcodegen generate -q
  xcodebuild build -project FleetdGlasses.xcodeproj -scheme FleetdGlasses -configuration Release -destination 'generic/platform=iOS Simulator' -derivedDataPath "/tmp/dd-$SIDE" ARCHS=arm64 ${FLAGS:-} CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= -quiet 2>&1 | grep -E 'error:'
fi
APP=/tmp/dd-$SIDE/Build/Products/Release-iphonesimulator/FleetdGlasses.app
[ -d "$APP" ] || { echo "no app"; exit 1; }
if ! xcrun simctl list devices booted | grep -q Booted; then
  U=$(xcrun simctl list devices available --json | python3 -c 'import json,sys; d=json.load(sys.stdin)["devices"]; print(next(x["udid"] for k in sorted(d, reverse=True) if "iOS" in k for x in d[k] if x["name"].startswith("iPhone")))')
  xcrun simctl boot "$U"; xcrun simctl bootstatus "$U" -b >/dev/null
  xcrun simctl status_bar booted override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
  (cd "$HERE" && PORT=47913 LATENCY=20 nohup bun hub.ts >/tmp/hub.log 2>&1 &)
  (cd "$HERE" && ALL=1 PORT=47914 LATENCY=20 nohup bun hub.ts >/tmp/hub2.log 2>&1 &)
fi
xcrun simctl uninstall booted sh.fleetd.glasses 2>/dev/null
xcrun simctl install booted "$APP"
for s in microphone photos-add; do xcrun simctl privacy booted grant $s sh.fleetd.glasses 2>/dev/null; done
DATA=$(xcrun simctl get_app_container booted sh.fleetd.glasses data); LOG=$DATA/Documents/lab.log
go() { # env...
  rm -f "$LOG"; env "$@" xcrun simctl launch --terminate-running-process booted sh.fleetd.glasses >/dev/null
}
await() { for ((w = 0; w < $2 * 2; w++)); do grep -q "$1" "$LOG" 2>/dev/null && return 0; sleep 0.5; done; echo "timed out: $1"; return 1; }
shot() { # name, seconds after the chat shows, env...
  local name=$1 more=$2; shift 2
  go "$@"; await "LAB shown" 60 || { go "$@"; await "LAB shown" 60; }
  sleep "$more"; xcrun simctl io booted screenshot "/tmp/$name.png" >/dev/null 2>&1; sips -Z 1400 "/tmp/$name.png" --out "$OUT/$name.png" >/dev/null
}
H=SIMCTL_CHILD_LAB_HUB=http://127.0.0.1:47913
case $WHAT in
shots)
  shot warm 2 $H SIMCTL_CHILD_LAB_BOT=atlas
  for mode in light dark; do
    xcrun simctl ui booted appearance $mode
    for page in atlas:3 ledger:4 greenhouse:4 encore:3 pixel:3; do
      b=${page%:*}; n=${page#*:}; [ $SIDE = before ] && n=2
      for ((i = 0; i < n; i++)); do shot "$SIDE-$mode-$b-$i" 1.5 $H SIMCTL_CHILD_LAB_BOT=$b SIMCTL_CHILD_LAB_UP=$((i * 600)); done
    done
    [ $SIDE = after ] && for s in report reportweb reportgone diff viewer; do shot "$SIDE-$mode-sheet-$s" 4 $H SIMCTL_CHILD_LAB_BOT=pixel SIMCTL_CHILD_LAB_SHOW=$s; done
  done ;;
big)
  xcrun simctl ui booted appearance light; xcrun simctl ui booted content_size accessibility-large
  for page in atlas:4 ledger:4 greenhouse:4 pixel:2; do b=${page%:*}; for ((i = 0; i < ${page#*:}; i++)); do shot "$SIDE-big-$b-$i" 1.5 $H SIMCTL_CHILD_LAB_BOT=$b SIMCTL_CHILD_LAB_UP=$((i * 620)); done; done
  xcrun simctl ui booted content_size large ;;
stream)
  xcrun simctl ui booted appearance light
  shot warm 2 $H SIMCTL_CHILD_LAB_BOT=atlas
  xcrun simctl io booted recordVideo --codec h264 --force "$OUT/stream.mp4" & V=$!; sleep 2
  curl -s "http://127.0.0.1:47913/ctl/stream?b=atlas&rate=60" --get --data-urlencode "text@$HERE/stream.md" >/dev/null; sleep 22
  kill -INT $V; wait $V ;;
measure)
  if [ $SIDE = after ]; then
    go SIMCTL_CHILD_LAB_HUB=http://127.0.0.1:47914 SIMCTL_CHILD_LAB_BOT=roastery SIMCTL_CHILD_LAB_BENCH=1 SIMCTL_CHILD_LAB_WAIT=6
    await "LAB finished" 200; grep bench "$LOG" | tee "$OUT/bench.txt"
  fi
  for run in 1 2 3; do
    go SIMCTL_CHILD_LAB_HUB=http://127.0.0.1:47914 SIMCTL_CHILD_LAB_BOT=roastery SIMCTL_CHILD_LAB_MEASURE=1 SIMCTL_CHILD_LAB_WAIT=6
    if [ $SIDE = after ] && [ $run = 3 ]; then await "LAB shown" 60; sleep 7; P=$(pgrep -f FleetdGlasses.app/FleetdGlasses | head -1); sample "$P" 25 2 -mayDie -file "$OUT/sample.txt" >/dev/null 2>&1; fi
    await "LAB finished" 150
    grep 'LAB' "$LOG" | sed "s/^/$SIDE run $run: /" | tee -a "$OUT/measure.txt"
  done ;;
esac
tail -3 /tmp/hub.log
