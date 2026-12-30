#!/bin/bash
# 使い方: run.sh engine|ui
python3 -m http.server 8000 -d "$GITHUB_WORKSPACE/www" >/dev/null 2>&1 & web=$!
adb shell grep MemTotal /proc/meminfo; adb shell getprop ro.build.version.release
adb logcat -c
# 出力をつないだまま裏に残すと、終わりの合図が出ず検証が止まって見える。必ず出力を切り、最後に消す
(until adb logcat -d | grep -q 'VERIFY SHOT'; do sleep 1; done; sleep 2; adb exec-out screencap -p > "$GITHUB_WORKSPACE/shot-$1.png") >/dev/null 2>&1 & shot=$!
timeout 900 flutter drive --profile --driver=test_driver/integration_test.dart --target=integration_test/$1_test.dart -d emulator-5554 2>&1 | tee drive.log | grep -vE '^\s*$' | tail -80
echo "=== 結果 $1"; adb logcat -d | grep -oE 'VERIFY .*'
adb logcat -d | grep -iE 'lowmemorykiller|am_kill|has died|OutOfMemory|Fatal signal|am_proc_died' | grep -iE 'parapara|OutOf|Fatal' | head
grep -q 'All tests passed' drive.log; ok=$?
kill $web $shot 2>/dev/null; adb kill-server 2>/dev/null
exit $ok
