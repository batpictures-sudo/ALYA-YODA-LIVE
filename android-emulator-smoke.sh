#!/usr/bin/env bash
# Executed as ONE shell process by android-emulator-runner (its script lines are separate shells).
set -euo pipefail
PACKAGE=hu.alya.yoda
APK=$(find android-one-icon/app/build/outputs/apk/debug -name '*.apk' -print -quit)
test -n "$APK"
# Install and launch must both be covered by the failure-report EXIT trap.
# Preserve runtime evidence even when launch or foreground verification fails.
collect_diagnostics() {
  adb logcat -d > android-runtime.log || true
  adb shell dumpsys activity activities > android-activities.log || true
  adb shell dumpsys window > android-window.log || true
  adb shell dumpsys activity top > android-activity-top.log || true
  # Audio routing/capture state is diagnostic only; it cannot prove ChatGPT voice interception.
  adb shell dumpsys audio > android-audio.log || true
  # Wired headset/speaker routing evidence (emulators may expose no physical jack).
  # This is an observation only, never a successful wired-output verdict.
  {
    echo "Wired audio output routing audit"
    echo "Emulator cannot establish physical 3.5 mm speaker behavior."
    echo "Audio device inventory and connected-device records:"
    grep -Ei "wired_headset|wired_headphone|headphone|usb_headset|usb_device|device.*(out|connected)|AUDIO_DEVICE_OUT" android-audio.log | head -100 || true
    echo "Physical wired output: NOT TESTED"
  } > android-wired-audio-audit.log
  adb shell dumpsys media.audio_policy > android-audio-policy.log || true
  adb shell dumpsys media_projection > android-media-projection.log || true
  adb shell dumpsys package "$PACKAGE" > android-package.log || true
  # Official ChatGPT presence is an independent prerequisite, not proof of audio capture.
  adb shell pm path com.openai.chatgpt > android-chatgpt-package.log 2>&1 || true
  # The target app's manifest playback-capture policy is a prerequisite for
  # Android AudioPlaybackCapture. A missing package cannot establish eligibility.
  # Record what is actually observable; never infer opt-in from package presence.
  {
    echo "Official ChatGPT playback capture eligibility audit"
    if grep -q '^package:' android-chatgpt-package.log; then
      echo "Package installed: YES"
      adb shell dumpsys package com.openai.chatgpt | grep -Ei 'targetSdk|allowAudioPlaybackCapture|audioPlaybackCapture|versionName' | head -60 || true
      echo "Playback capture eligibility: UNVERIFIED (manifest and runtime policy require explicit validation)"
    else
      echo "Package installed: NO"
      echo "Playback capture eligibility: BLOCKED (official target application absent)"
    fi
    echo "AudioPlaybackCapture requires target-app capture permission and user-approved MediaProjection."
    echo "It does not itself guarantee suppression of the target application's original speaker output."
  } > android-chatgpt-capture-eligibility.log
  adb shell dumpsys media.audio_flinger > android-audio-flinger.log || true
  # Include eligibility audit in the existing uploaded diagnostics artifact.
  cat android-chatgpt-capture-eligibility.log >> android-chatgpt-package.log
  # Manifest-level capability audit: declared permissions are not proof of capture.
  {
    echo "APK permissions (Android SDK build-tools 35.0.0):"
    SDK_ROOT="${ANDROID_HOME:-/usr/local/lib/android/sdk}"
    AAPT="$SDK_ROOT/build-tools/35.0.0/aapt"
    if [ -x "$AAPT" ]; then
      "$AAPT" dump permissions "$APK" 2>&1 || echo "APK permission inspection failed"
    else
      echo "APK permission inspection unavailable: $AAPT missing"
    fi
    echo
    echo "ChatGPT package:"
    cat android-chatgpt-package.log 2>/dev/null || true
    echo
    echo "MediaProjection state:"
    grep -Ei "projection|package|uid" android-media-projection.log | head -80 || true
  } > android-capture-capability-audit.log
  # Capture the accessibility/UI hierarchy to detect an empty or system-only launch.
  # This is UI evidence only; it cannot establish the voice bridge works.
  # Delete both previous copies before every dump. Otherwise a failed UIAutomator
  # command can leave a stale XML from the first launch or overlay retry, and
  # incorrectly pass the foreground UI check.
  rm -f android-ui-hierarchy.xml
  adb shell rm -f /sdcard/alya-ui.xml || true
  if adb shell uiautomator dump /sdcard/alya-ui.xml > android-ui-dump-command.log 2>&1; then
    adb pull /sdcard/alya-ui.xml android-ui-hierarchy.xml >> android-ui-dump-command.log 2>&1 || true
  else
    echo "UIAutomator dump failed; no prior hierarchy may be reused" >> android-ui-dump-command.log
  fi
  # Never accept an old screenshot after a failed screencap or adb pull.
  # The PNG signature assertion below must inspect this launch only.
  rm -f android-launch.png
  adb shell rm -f /sdcard/alya-launch.png || true
  if adb shell screencap -p /sdcard/alya-launch.png; then
    adb pull /sdcard/alya-launch.png android-launch.png || true
  else
    echo "::warning::Emulator screenshot capture failed; stale image cannot be reused"
  fi
}
# Preserve a machine-readable verdict even when installation, launch or focus fails.
# The EXIT trap must not replace the original failing exit code.
finalize_smoke_test() {
  local status=$?
  trap - EXIT
  # Diagnostics were already captured after launch on the normal path. Do not
  # overwrite that evidence on EXIT; only capture if an earlier command failed.
  # In particular, keep the focus/window snapshot used for the verdict.
  if [ "$status" -ne 0 ] && [ ! -s android-runtime.log ]; then
    collect_diagnostics
  fi
  if [ "$status" -ne 0 ]; then
    {
      echo "Android smoke test: FAIL (exit code $status)"
      echo "Official ChatGPT installed: $(grep -q '^package:' android-chatgpt-package.log && echo YES || echo NO)"
      echo "ChatGPT playback captured: NOT TESTED"
      echo "Original ChatGPT audio muted: NOT TESTED"
      echo "SZUK YODA 300 live RVC output: NOT TESTED"
      echo "Yoda wake word and koszonom send word: NOT TESTED"
      echo "Product acceptance: BLOCKED"
    } > android-voice-acceptance.txt
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
      printf '\n### Android voice acceptance\nSmoke launch and focus: **FAIL** (exit code %s).\nProduct acceptance: **BLOCKED**.\n' "$status" >> "$GITHUB_STEP_SUMMARY"
    fi
  fi
  exit "$status"
}
trap finalize_smoke_test EXIT
adb logcat -c
adb install -r "$APK"
adb shell pm path "$PACKAGE" | grep -q '^package:'
# Monkey can leave launcher AddItemActivity on top (observed in run 48983857381).
# Start the resolved launcher component directly instead.
COMPONENT=$(adb shell cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER "$PACKAGE" | tr -d '\r' | grep -E "^${PACKAGE}/" | tail -1)
if [ -z "$COMPONENT" ]; then
  echo "::error::Could not resolve Android launcher Activity for $PACKAGE"
  exit 1
fi
echo "Starting component: $COMPONENT"
# Reset launcher overlay observed in run 48989790418 before launching the app.
adb shell input keyevent KEYCODE_HOME
sleep 2
adb shell am start -W -n "$COMPONENT"
sleep 20
collect_diagnostics
# Android emulator launcher may surface AddItemActivity after the app starts.
# Retry only when this specific, observed system overlay has stolen focus.
# Never count a live background process as a passing foreground check.
if grep -q 'topResumedActivity=.*com.google.android.apps.nexuslauncher/com.android.launcher3.dragndrop.AddItemActivity' android-activities.log; then
  echo "Launcher AddItemActivity stole focus; dismissing overlay and retrying explicit app launch"
  adb shell am force-stop com.google.android.apps.nexuslauncher
  adb shell am start -W -n "$COMPONENT"
  sleep 20
  collect_diagnostics
fi
PID=$(adb shell pidof "$PACKAGE" | tr -d '\r
')
if [ -z "$PID" ]; then
  echo "::error::Android process is not alive 20s after launch"
  grep -E -A 18 'FATAL EXCEPTION|Process: hu.alya.yoda|ANR in hu.alya.yoda' android-runtime.log | tail -100 || true
  exit 1
fi
echo "Alive PID: $PID"
# A surviving background process alone does not establish a visible, usable app.
# Match the current resumed Activity only. Broad matches can include stale task history
# or a background app and falsely mark a non-visible application as passing.
if ! grep -E '^[[:space:]]*(topResumedActivity|mResumedActivity)=' android-activities.log | grep -Fq "$PACKAGE"; then
  echo "::group::Foreground diagnosis"
  grep -Ei "resum|focus|top.*activ|mCurrentFocus|mFocusedApp" android-activities.log android-window.log android-activity-top.log | tail -70 || true
  echo "::endgroup::"
  echo "::error::Android process is alive but app is not the resumed foreground activity"
  exit 1
fi
# Cross-check the window actually receiving input; resumed activity alone can be stale.
# Android 14 reports mCurrentFocus or mFocusedApp in dumpsys window.
# mFocusedApp may still name Yoda while mCurrentFocus belongs to an overlay.
# Evaluate the actual input-focused window separately to prevent a false pass.
CURRENT_FOCUS=$(grep 'mCurrentFocus=' android-window.log | tail -1 || true)
FOCUSED_APP=$(grep 'mFocusedApp=' android-window.log | tail -1 || true)
echo "Current window focus: $CURRENT_FOCUS"
echo "Focused app record: $FOCUSED_APP"
if [ -n "$CURRENT_FOCUS" ]; then
  if ! printf '%s\n' "$CURRENT_FOCUS" | grep -Fq "$PACKAGE"; then
    echo "::error::Yoda is resumed, but another window currently receives input"
    exit 1
  fi
else
  echo "::error::mCurrentFocus is unavailable; mFocusedApp alone cannot prove input focus"
  exit 1
fi
echo "Android resumed foreground activity and window focus verified"
# Require a non-empty screen capture as diagnostic evidence, not proof of voice I/O.
if [ ! -s android-launch.png ] || [ "$(od -An -tx1 -N8 android-launch.png | tr -d ' \n')" != "89504e470d0a1a0a" ]; then
  echo "::error::Emulator screenshot was not captured"
  exit 1
fi
# Validate the PNG structure and positive image dimensions, not merely its 8-byte
# signature. A truncated capture can have a valid signature but no usable image.
python3 - <<'PY'
import struct
import sys
import zlib
from pathlib import Path

path = Path("android-launch.png")
try:
    data = path.read_bytes()
    if len(data) < 33 or data[:8] != bytes((137, 80, 78, 71, 13, 10, 26, 10)):
        raise ValueError("missing PNG header or IHDR")
    length = struct.unpack(">I", data[8:12])[0]
    if length != 13 or data[12:16] != b"IHDR":
        raise ValueError("invalid PNG IHDR")
    width, height = struct.unpack(">II", data[16:24])
    if width == 0 or height == 0 or width > 16384 or height > 16384:
        raise ValueError(f"invalid dimensions {width}x{height}")
    expected_crc = struct.unpack(">I", data[29:33])[0]
    actual_crc = zlib.crc32(data[12:29]) & 0xffffffff
    if actual_crc != expected_crc:
        raise ValueError("IHDR CRC mismatch")
    # Walk every PNG chunk. A stray IEND byte sequence inside compressed data
    # must not count as a valid terminal chunk; reject truncation and bad CRCs.
    offset = 8
    seen_idat = False
    seen_iend = False
    idat_finished = False
    compressed_idat = bytearray()
    while offset < len(data):
        if len(data) - offset < 12:
            raise ValueError("truncated PNG chunk header")
        chunk_length = struct.unpack(">I", data[offset:offset + 4])[0]
        chunk_type = data[offset + 4:offset + 8]
        end = offset + 12 + chunk_length
        if end > len(data):
            raise ValueError("truncated PNG chunk payload")
        chunk_crc = struct.unpack(">I", data[end - 4:end])[0]
        computed_crc = zlib.crc32(data[offset + 4:end - 4]) & 0xffffffff
        if chunk_crc != computed_crc:
            raise ValueError(f"PNG chunk CRC mismatch: {chunk_type!r}")
        if offset == 8 and (chunk_type != b"IHDR" or chunk_length != 13):
            raise ValueError("IHDR must be the first PNG chunk")
        # PNG requires consecutive IDAT chunks. A later IDAT after an
        # ancillary chunk is malformed even when its CRC and zlib data pass.
        if seen_idat and chunk_type != b"IDAT":
            idat_finished = True
        if chunk_type == b"IDAT":
            if idat_finished:
                raise ValueError("non-consecutive PNG IDAT chunks")
            seen_idat = True
            compressed_idat.extend(data[offset + 8:end - 4])
        # Unknown critical chunks cannot safely be ignored by a PNG decoder.
        if chunk_type not in (b"IHDR", b"PLTE", b"IDAT", b"IEND") and (chunk_type[0] & 0x20) == 0:
            raise ValueError(f"unknown critical PNG chunk: {chunk_type!r}")
        if chunk_type == b"IEND":
            if chunk_length != 0 or end != len(data):
                raise ValueError("invalid or nonterminal IEND")
            seen_iend = True
            break
        offset = end
    if not seen_idat or not seen_iend:
        raise ValueError("PNG missing IDAT data or terminal IEND")
    # Chunk CRCs alone do not prove that the image payload is decompressible.
    # Validate the zlib stream, including its checksum and end-of-stream marker.
    # Bound decompression: a valid-CRC IDAT can still contain a zip bomb.
    # Android screenshots are 8-bit RGB/RGBA; cap the inflated stream to
    # 4 bytes per pixel plus one filter byte per scanline.
    max_inflated = height * (width * 4 + 1)
    decoder = zlib.decompressobj()
    inflated = decoder.decompress(compressed_idat, max_inflated + 1)
    if len(inflated) > max_inflated or decoder.unconsumed_tail:
        raise ValueError("PNG IDAT expands beyond expected screenshot size")
    if not decoder.eof or decoder.unused_data:
        raise ValueError("PNG IDAT zlib stream is incomplete or has trailing data")
    # A complete zlib stream may still encode too few rows or invalid filter bytes.
    # Android screencap produces 8-bit RGB (type 2) or RGBA (type 6),
    # non-interlaced; require exactly one filter byte and all pixels per row.
    bit_depth = data[24]
    color_type = data[25]
    compression, filtering, interlace = data[26:29]
    if bit_depth != 8 or color_type not in (2, 6) or (compression, filtering, interlace) != (0, 0, 0):
        raise ValueError("unsupported Android screenshot PNG format")
    channels = 3 if color_type == 2 else 4
    row_size = 1 + width * channels
    if len(inflated) != height * row_size:
        raise ValueError("PNG IDAT does not contain exactly the expected scanlines")
    if any(inflated[row * row_size] > 4 for row in range(height)):
        raise ValueError("PNG scanline has an invalid filter method")
except (OSError, ValueError, struct.error, zlib.error) as exc:
    print(f"::error::Invalid emulator screenshot: {exc}")
    sys.exit(1)
print(f"Fresh emulator screenshot validated: {width}x{height}")
PY
# Surface the actual exception chain in Actions logs, not just a generic failure.
# The 49356901804 run crashed in GeckoRuntime LifecycleListener.onResume:
# a null Handler was dereferenced during MainActivity resume.
if grep -E -A 15 'FATAL EXCEPTION|ANR in hu.alya.yoda' android-runtime.log | grep -q 'hu.alya.yoda'; then
  echo "::group::Yoda Android crash / ANR stack trace"
  grep -E -A 65 'FATAL EXCEPTION|ANR in hu.alya.yoda' android-runtime.log | tail -160 || true
  echo "::endgroup::"
  echo "::error::Yoda crashed during startup; inspect the exception chain above (GeckoRuntime lifecycle initialization in run 49356901804)"
  exit 1
fi
# A focused window and screenshot do not necessarily imply that the application
# exposes a usable view. Preserve the hierarchy as evidence, and fail if it
# contains no nodes owned by our package (e.g. a system-only permission screen).
if [ ! -s android-ui-hierarchy.xml ]; then
  echo "::error::Android UI hierarchy dump is missing or empty"
  exit 1
fi
if ! grep -Fq 'package="hu.alya.yoda"' android-ui-hierarchy.xml; then
  echo "::error::Android UI hierarchy has no Yoda-owned accessibility nodes"
  exit 1
fi
# Parse XML attributes instead of depending on their order or regex backslash escaping.
# Require a positive-area, enabled Yoda-owned accessibility node.
# This is a UI smoke assertion, NOT evidence of working voice features.
python3 - <<'PY'
import re
import sys
import xml.etree.ElementTree as ET

try:
    root = ET.parse("android-ui-hierarchy.xml").getroot()
except (ET.ParseError, OSError) as exc:
    print(f"::error::Invalid Android UI hierarchy XML: {exc}")
    sys.exit(1)
owned = [n for n in root.iter("node") if n.get("package") == "hu.alya.yoda"]
bounded = []
for node in owned:
    if node.get("enabled") != "true":
        continue
    match = re.fullmatch(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", node.get("bounds", ""))
    if match:
        x1, y1, x2, y2 = map(int, match.groups())
        if x2 > x1 and y2 > y1:
            bounded.append(node)
with open("android-ui-audit.log", "w", encoding="utf-8") as report:
    report.write("Android Yoda UI accessibility smoke audit\n")
    report.write(f"Yoda-owned nodes: {len(owned)}\n")
    report.write(f"Enabled positive-area Yoda nodes: {len(bounded)}\n")
    report.write("UI visibility: SMOKE CHECK ONLY; voice controls and speech are NOT VERIFIED\n")
if not bounded:
    print("::error::Yoda UI hierarchy has no enabled node with positive-area screen bounds")
    sys.exit(1)
print(f"Android UI hierarchy includes {len(bounded)} enabled, bounded Yoda-owned nodes")
PY
# Distinguish an emulator smoke pass from the end-to-end voice acceptance criteria.
# The current CI has no installed official ChatGPT app, no verified cross-app
# capture/mute and no measured live RVC output. Do not silently promote a
# successful launch to a product-ready APK.
{
  echo "Android smoke test: PASS (process, foreground focus, screenshot)"
  echo "Official ChatGPT installed: $(grep -q '^package:' android-chatgpt-package.log && echo YES || echo NO)"
  echo "ChatGPT playback captured: NOT TESTED"
  echo "Original ChatGPT audio muted: NOT TESTED"
  echo "SZUK YODA 300 live RVC output: NOT TESTED"
  echo "Yoda wake word and koszonom send word: NOT TESTED"
  echo "Product acceptance: BLOCKED"
} | tee android-voice-acceptance.txt
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo '### Android voice acceptance (not an APK release)'
    echo 'Smoke launch and focus: **PASS**.'
    if grep -q '^package:' android-chatgpt-package.log; then
      echo 'Official ChatGPT app: **installed** (capture still unverified).'
    else
      echo 'Official ChatGPT app: **not installed on this emulator**.'
    fi
    echo 'Cross-app capture, original-audio mute, wake/send words and live SZUK YODA 300 RVC: **NOT VERIFIED**.'
    echo 'Product acceptance: **BLOCKED**. This workflow success must not be interpreted as a working voice bridge.'
  } >> "$GITHUB_STEP_SUMMARY"
fi
echo "Android process smoke test passed; voice capture NOT verified"
if ! grep -q "^package:" android-chatgpt-package.log; then
  echo "::notice::Official ChatGPT Android package absent in emulator; cross-app audio capture, original-audio mute, and RVC are unverified"
fi
