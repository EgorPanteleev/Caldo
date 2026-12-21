#!/bin/sh
# tool/perf.sh APK OUT.json — frame times of every tab and popup on the
# device adb sees, from an APK built of the benchmark as an app of its own
# (com.igor.caldo.benchmark), which stands beside an installed Caldo:
#
#   caldo-room 4 flutter build apk --profile -P caldoBenchmark=true \
#     --target-platform android-arm64 -t integration_test/perf_test.dart
#   tool/perf.sh build/app/outputs/flutter-apk/app-profile.apk after.json
#   tool/perf_table.py before.json after.json
#
# (android-x64 for the emulator.) Its data is cleared before each run, as
# the benchmark seeds its own: an APK of any other id is refused before
# anything is installed or cleared, so Caldo's own never is.
#
# Not `flutter drive`: it starts the launcher alias, which the app turns
# off once it has picked its icon, and then never finds the app. This
# starts the activity itself and points the driver at it.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
apk=$1
out=$2
app=com.igor.caldo.benchmark
sdk=${ANDROID_HOME:-$HOME/Android/Sdk}
aapt2=$(ls "$sdk"/build-tools/*/aapt2 | sort -V | tail -1)
id=$("$aapt2" dump packagename "$apk")
if [ "$id" != "$app" ]; then
  echo "perf.sh: $apk is $id, not $app; build it with -P caldoBenchmark=true" >&2
  exit 1
fi
adb install -r "$apk" >/dev/null
adb shell am force-stop "$app"
adb shell pm clear "$app" >/dev/null
# Keep the fresh benchmark's notification prompt off the measured frames.
if [ "$(adb shell getprop ro.build.version.sdk | tr -d '\r')" -ge 33 ]; then
  adb shell pm revoke "$app" android.permission.POST_NOTIFICATIONS
  adb shell pm set-permission-flags "$app" android.permission.POST_NOTIFICATIONS user-set user-fixed
fi
# Keep permission prompts outside the measured Gallery frames.
adb shell pm grant "$app" android.permission.READ_MEDIA_IMAGES 2>/dev/null || true
adb shell pm grant "$app" android.permission.CAMERA 2>/dev/null || true
adb logcat -c
adb shell am start -n "$app/com.igor.caldo.MainActivity" >/dev/null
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
