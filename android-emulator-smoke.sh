#!/usr/bin/env bash
# Executed as ONE shell process by android-emulator-runner (its script lines are separate shells).
set -euo pipefail
PACKAGE=hu.alya.yoda
APK=$(find android-one-icon/app/build/outputs/apk/debug -name '*.apk' -print -quit)
test -n "$APK"
adb install -r "$APK"
adb logcat -c
adb shell pm path "$PACKAGE" | grep -q '^package:'
adb shell monkey -p "$PACKAGE" -c android.intent.category.LAUNCHER 1
sleep 20
adb logcat -d > android-runtime.log
adb shell dumpsys activity activities > android-activities.log
adb shell dumpsys window > android-window.log
adb shell screencap -p /sdcard/alya-launch.png
adb pull /sdcard/alya-launch.png android-launch.png
PID=$(adb shell pidof "$PACKAGE" | tr -d '\r\n')
if [ -z "$PID" ]; then
  echo "::error::Android process is not alive 20s after launch"
  grep -E -A 18 'FATAL EXCEPTION|Process: hu.alya.yoda|ANR in hu.alya.yoda' android-runtime.log | tail -100 || true
  exit 1
fi
echo "Alive PID: $PID"
if grep -E -A 15 'FATAL EXCEPTION|ANR in hu.alya.yoda' android-runtime.log | grep -q 'hu.alya.yoda'; then
  echo "::error::Android crash/ANR found in runtime log"
  exit 1
fi
echo "Android process smoke test passed; voice capture NOT verified"
