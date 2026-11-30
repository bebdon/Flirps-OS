#!/bin/bash
# Every settings page opens without QML errors, in the test VM (run by tools/vm-check.ps1).
# Prints PASS/FAIL/INFO lines; SHOT=name asks the host for a screenshot.
M=/tmp/flirps-check
say() { echo "$1  $2${3:+ ($3)}"; }
hx()  { hyprctl dispatch "hl.dsp.exec_cmd(\"$1\")" >>$M/dispatch.txt 2>&1; }
open_windows() { hyprctl clients | grep -c 'title: Settings'; }

for page in home wallpaper windows display input bar dock notifications idle widgets about; do
    hx "~/.local/bin/settings $page"
    n=0; while [ "$(open_windows)" = 0 ] && [ $n -lt 50 ]; do sleep 0.2; n=$((n + 1)); done
    sleep 3
    if [ "$(open_windows)" = 0 ]; then say FAIL "$page opens" "no window"; else say PASS "$page opens"; fi
    echo "SHOT=$page"; sleep 6
    qs log -c settings >$M/log-$page.txt 2>&1
    bad=$(grep -iE 'error|is not a type|cannot assign|unavailable' $M/log-$page.txt | head -3 | tr '\n' ';')
    if [ -z "$bad" ]; then say PASS "$page has no QML errors"; else say FAIL "$page has no QML errors" "$bad"; fi
    qs kill -c settings >/dev/null 2>&1; sleep 1.5
done

qs log -c panels >$M/log-panels.txt 2>&1
say INFO "shell warnings: $(grep -ciE 'warn' $M/log-panels.txt)"
