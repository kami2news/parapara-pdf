#!/bin/bash
# 使い方: run.sh engine|ui
(cd "$GITHUB_WORKSPACE/www" && python3 -m http.server 8000 >/dev/null 2>&1 &)
adb shell grep MemTotal /proc/meminfo; adb shell getprop ro.build.version.release
adb logcat -c
(adb logcat -v brief | grep --line-buffered -E 'VERIFY SHOT' | head -1; sleep 1; adb exec-out screencap -p > "$GITHUB_WORKSPACE/shot-$1.png") &
timeout 900 flutter drive --profile --driver=test_driver/integration_test.dart --target=integration_test/$1_test.dart -d emulator-5554 2>&1 | tee drive.log | grep -vE '^\s*$' | tail -80
echo "=== 結果 $1"; adb logcat -d | grep -oE 'VERIFY .*'
adb logcat -d | grep -iE 'lowmemorykiller|am_kill|has died|OutOfMemory|Fatal signal|am_proc_died' | grep -iE 'parapara|OutOf|Fatal' | head
grep -q 'All tests passed' drive.log
