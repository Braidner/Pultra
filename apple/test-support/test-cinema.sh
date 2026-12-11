#!/bin/bash
# Run only on a disposable iPhone simulator. The fixture never contacts a real Pultra server.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
device=""
server_pid=""
cleanup() {
  result=$?
  if [[ $result -ne 0 && -f "$work/fixture.log" ]]; then tail -60 "$work/fixture.log"; fi
  if [[ -n "$server_pid" ]]; then kill "$server_pid" 2>/dev/null || true; fi
  if [[ -n "$device" ]]; then xcrun simctl delete "$device" || true; fi
  rm -rf "$work"
}
trap cleanup EXIT

# 90 seconds of synthetic H.264 video and silent AAC, split into 6-second VOD segments.
tar -xzf apple/test-support/cinema-vod.tar.gz -C "$work"
python3 apple/test-support/cinema_fixture.py "$work" >"$work/fixture.log" 2>&1 &
server_pid=$!
for ((i=0; i<120; i++)); do
  if [[ -s "$work/port" ]]; then break; fi
  kill -0 "$server_pid" || exit 1
  sleep 1
done
fixture_port=$(cat "$work/port")
[[ "$fixture_port" =~ ^[1-9][0-9]*$ ]]
export TEST_RUNNER_PULTRA_TEST_ORIGIN="http://127.0.0.1:$fixture_port"
curl --fail --silent --max-time 5 -H 'Authorization: Bearer fixture' "$TEST_RUNNER_PULTRA_TEST_ORIGIN/api/auth/me" >/dev/null

# Pick a supported, installed runtime and an iPhone model that it already supports.
read -r runtime model < <(xcrun simctl list devices available --json | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
for runtime in sorted(devices, key=lambda key: tuple(int(n) for n in key.split("iOS-")[-1].split("-")) if "iOS-" in key else (), reverse=True):
    for device in devices[runtime]:
        if "iOS-" in runtime and int(runtime.split("iOS-")[-1].split("-")[0]) >= 17 and device["name"].startswith("iPhone"):
            print(runtime, device["deviceTypeIdentifier"])
            sys.exit()
sys.exit("An installed iOS simulator with an iPhone device is required.")
')
device=$(xcrun simctl create "Pultra cinema test" "$model" "$runtime")
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b
result_path=${PULTRA_TEST_RESULTS:-"$work/cinema.xcresult"}
xcodebuild -resultBundlePath "$result_path" -project apple/Pultra.xcodeproj -scheme Pultra -destination "id=$device" \
  -parallel-testing-enabled NO -derivedDataPath "$work/build" test
# Switching Library / Discovery and returning from a pushed detail keeps the home response.
[[ $(grep -c 'GET /api/media/discover/rails ' "$work/fixture.log") -eq 1 ]]
# Fullscreen and rotation must reuse the original HLS grant.
[[ $(grep -c 'GET /api/media/play/11111111111111111111111111111111 ' "$work/fixture.log") -eq 1 ]]
[[ $(grep -c 'GET /api/media/play/22222222222222222222222222222222?native=1 ' "$work/fixture.log") -eq 1 ]]
grep -q 'part[0-9]*.ts HTTP/1.1" 200' "$work/fixture.log"
