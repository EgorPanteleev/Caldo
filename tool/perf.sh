#!/bin/sh
# tool/perf.sh APK OUT.json — frame times of every tab and popup on the
# device adb sees, from an APK built of the benchmark:
#
#   caldo-room 4 flutter build apk --profile --target-platform android-x64 \
#     -t integration_test/perf_test.dart        # arm64 for a phone
#   tool/perf.sh build/app/outputs/flutter-apk/app-profile.apk after.json
#   tool/perf_table.py before.json after.json
#
# Not `flutter drive`: it starts the launcher alias, which the app turns
# off once it has picked its icon, and then never finds the app. This
# starts the activity itself and points the driver at it. The app's data
# on the device is cleared first: the benchmark seeds its own.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
apk=$1
out=$2
adb install -r "$apk" >/dev/null
adb shell am force-stop com.igor.caldo
adb shell pm clear com.igor.caldo >/dev/null
adb logcat -c
adb shell am start -n com.igor.caldo/.MainActivity >/dev/null
url=
for _ in $(seq 1 30); do
  url=$(adb logcat -d | grep -o "http://127.0.0.1:[0-9]*/[^ ]*/" | tail -1 || true)
  [ -n "$url" ] && break
  sleep 1
done
[ -n "$url" ] || { echo "perf.sh: the app never said where its VM is" >&2; exit 1; }
port=$(echo "$url" | sed 's#http://127.0.0.1:\([0-9]*\)/.*#\1#')
adb forward "tcp:$port" "tcp:$port" >/dev/null
cd "$here"
VM_SERVICE_URL=$url timeout 900 dart run test_driver/perf_driver.dart >/dev/null
cp build/perf.json "$out"
echo "perf.sh: $out"
