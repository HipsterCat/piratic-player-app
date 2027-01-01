#!/bin/bash
# TEMP, never merged: drives the built app with real events and shoots the screen after each step.
set -u
O=/tmp/probe-out; P=/tmp/post
/tmp/P.app/Contents/MacOS/Piratic -ui-testing YES -AppleLanguages "(ru)" -AppleLocale ru_RU -ApplePersistenceIgnoreState YES > $O/app.log 2>&1 &
PID=$!
sleep 40
osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $PID) to true" || true
sleep 5
read X Y W H < <(/tmp/win $PID); echo "window $X $Y $W $H" | tee $O/walk.txt
FX=$((X+117)); FY=$((Y+75)); DX=$((X+W*2/3)); DY=$((Y+H*3/4))
shot() { screencapture -x -t jpg $O/walk-$1.jpg; echo "shot $1 $(date +%T)" >> $O/walk.txt; }
shot 0-start
$P click $FX $FY; sleep 2; shot 1-focused
$P click $DX $DY; sleep 2; shot 2-blurred
$P click $FX $FY; sleep 1; $P type lost; sleep 3; shot 3-typed
$P click $((X+84)) $((Y+178)); sleep 3; shot 4-left-to-place
$P click $FX $FY; sleep 1; $P type lost; sleep 2; $P key 36; sleep 5; shot 5-results
$P click $((X+84)) $((Y+210)); sleep 3; shot 6-left-results
$P back; sleep 3; shot 7-back
$P click $((X+84)) $((Y+178)); sleep 3; shot 8-left-again
$P click $FX $FY; sleep 1; $P type lost; sleep 2; $P key 53; sleep 1; $P key 53; sleep 2; shot 9-escaped
$P click $DX $DY; sleep 2; shot 10-after-escape-blur
$P click $((X+84)) $((Y+178)); sleep 3; shot 11-end
kill $PID
