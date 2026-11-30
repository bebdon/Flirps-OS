#!/bin/bash
# Caffeine and locking, in the test VM (run by tools/vm-check.ps1, inside the desktop session).
# Prints PASS/FAIL/INFO/SKIP lines; SHOT=name asks the host for a screenshot.
# Uses short idle times. Dim and suspend only leave a marker file here: the VM has no
# backlight, and really suspending it can't be undone from a script. Locking is real.
CONF=~/.config/hypr/hypridle.conf
CTL=~/.config/quickshell/settings/scripts/ctl.sh
M=/tmp/flirps-check
LOCK=12       # seconds until the idle lock
WAIT=30       # how long "stays awake" has to hold

say()    { echo "$1  $2${3:+ ($3)}"; }
ok()     { if [ "$2" = "$3" ]; then say PASS "$1"; else say FAIL "$1" "wanted $3, got ${2:-nothing}"; fi; }
hx()     { hyprctl dispatch "hl.dsp.exec_cmd(\"$1\")" >>$M/dispatch.txt 2>&1; }    # as a keybind would
ipc()    { timeout 5 qs -c panels ipc call "$@" 2>/dev/null; }
caf()    { ipc caffeine get; }
yesno()  { if "$@" >/dev/null 2>&1; then echo yes; else echo no; fi; }
session() { hyprctl locked 2>&1 | tr -d '\n '; }     # the compositor's own answer, true or false
locker() { yesno pgrep -x hyprlock; }
# Locked only counts when the compositor says so: a running hyprlock isn't enough.
locked() { if [ "$(session)" = true ]; then echo yes; else echo no; fi; }
idle_up() { yesno pgrep -x hypridle; }
has_layer() { hyprctl layers | grep -q qs-caffeine; }
layer()  { yesno has_layer; }
ticks()  { awk '{ print $14 + $15 }' "/proc/$1/stat"; }
panels() { qs list --all 2>/dev/null | awk '/Process ID/ { print $3; exit }'; }
until_is() { # seconds wanted command...
    local n=$(( $1 * 5 )) want="$2"; shift 2
    while [ "$n" -gt 0 ]; do [ "$("$@")" = "$want" ] && return 0; sleep 0.2; n=$((n - 1)); done
    return 1
}
set_caf() { # true|false
    [ "$(caf)" = "$1" ] || ipc caffeine toggle
    until_is 5 "$1" caf || say FAIL "Caffeine can be set to $1"
    sleep 2
}
screen_on() { hyprctl dispatch 'hl.dsp.dpms({ action = "enable" })' >>$M/dispatch.txt 2>&1; sleep 1; }
screens() { echo "$(hyprctl monitors | grep -c 'dpmsStatus: 1')/$(hyprctl monitors | grep -c '^Monitor')"; }
# With the screen off hyprlock doesn't finish unlocking; and a signal right after it starts may kill it instead.
unlock() {
    screen_on; sleep 1
    pkill -USR1 -x hyprlock
    until_is 10 no locked && until_is 10 no locker || say FAIL "unlocking between tests" "session $(session), hyprlock running: $(locker)"
    sleep 1; say INFO "session after unlocking: $(session)"
}
fresh_idle() { # restart hypridle in the session, so its timers start from zero
    pkill -x hypridle; until_is 5 no idle_up
    screen_on
    rm -f $M/dim $M/suspend
    hx hypridle; until_is 5 yes idle_up || say FAIL "hypridle starts"
    sleep 1
}
arm() { set_caf false; fresh_idle; set_caf true; }   # as in real use: hypridle is already running when Caffeine goes on
locks_alone() { # name: control, Caffeine off in the same situation
    set_caf false; fresh_idle
    until_is $((LOCK + 12)) yes locked
    ok "control, $1, Caffeine off: locks by itself" "$(locked)" yes
    unlock
}
awake_for() { # name: nothing idle may happen for WAIT seconds
    local n=0 hit=no
    while [ $n -lt $WAIT ]; do sleep 1; n=$((n + 1)); [ "$(locked)$(locker)" = nono ] || { hit=yes; break; }; done
    ok "$1: no idle lock" "$hit" no
    ok "$1: no dim"     "$(yesno test -e $M/dim)" no
    ok "$1: no suspend" "$(yesno test -e $M/suspend)" no
    ok "$1: screen on"  "$(screens)" 1/1
    [ "$hit" = no ] || unlock
}
lock_now() { # never counts a lock screen that was already there
    [ "$(locked)$(locker)" = nono ] || { echo already-locked; return; }
    local t0; t0=$(date +%s%N)
    hx 'loginctl lock-session'; until_is 8 yes locked
    [ "$(locked)" = yes ] && say INFO "locked after $(( ($(date +%s%N) - t0) / 1000000 )) ms" >&3
    if [ "$(locked)" = yes ]; then echo yes; elif [ "$(locker)" = yes ]; then echo 'hyprlock without a lock'; else echo no; fi
}

exec 3>&1      # lock_now reports its timing here, from inside $( )

awk -v lock=$LOCK -v m=$M '
    /^# Dim/ {s="dim"} /^# Lock/ {s="lock"} /^# Screen off/ {s="dpms"} /^# Suspend/ {s="suspend"}
    /^ *timeout *=/ { sub(/[0-9]+/, s == "dim" ? 6 : s == "lock" ? lock : s == "dpms" ? 18 : 24) }
    /^ *on-timeout *=/ && s == "dim"     { $0 = "    on-timeout = touch " m "/dim" }
    /^ *on-resume *=/  && s == "dim"     { next }
    /^ *on-timeout *=/ && s == "suspend" { $0 = "    on-timeout = touch " m "/suspend" }
    { print }' "$CONF" > $M/hypridle.conf && cat $M/hypridle.conf > "$CONF"

echo "--- start"
ok "hypridle runs after login" "$(idle_up)" yes
ok "Caffeine starts off" "$(caf)" false
ok "no Caffeine window while off" "$(layer)" no
ok "lock command turns Caffeine off" "$(grep -c '^ *lock_cmd = .*caffeine off' "$CONF")" 1

echo "--- control: the idle actions really happen here"
fresh_idle
until_is $((LOCK + 12)) yes locked
ok "Caffeine off: locks by itself" "$(locked)" yes
ok "Caffeine off: dims" "$(yesno test -e $M/dim)" yes
sleep 2; echo SHOT=01-idle-lock
until_is 25 yes yesno test -e $M/suspend
ok "Caffeine off: would suspend" "$(yesno test -e $M/suspend)" yes
ok "Caffeine off: screen goes off" "$(screens)" 0/1
unlock

echo "--- the old bug: without hypridle, locking does nothing"
pkill -x hypridle; until_is 5 no idle_up
ok "lock does nothing with hypridle stopped" "$(lock_now)" no
hx "$CTL set idle dim 6"; until_is 5 yes idle_up
ok "an Idle setting brings hypridle back" "$(idle_up)" yes
sleep 1
ok "and locking works again" "$(lock_now)" yes
unlock

echo "--- Caffeine on"
arm
ok "its window is there" "$(layer)" yes
ipc quicksettings toggle; sleep 3; echo SHOT=02-caffeine-on; sleep 8; ipc quicksettings close
awake_for "Caffeine on"
ipc bar toggle; sleep 1
ok "the bar is hidden" "$(hyprctl layers | grep -c 'namespace: qs-bar')" 0
arm
awake_for "bar hidden"
locks_alone "bar hidden"
ipc bar toggle; sleep 1

echo "--- fullscreen"
arm
hx 'kitty --start-as=fullscreen'; sleep 5
ok "a window is fullscreen" "$(hyprctl activewindow | awk '$1 == "fullscreen:" { print $2 }')" 2
awake_for "on before fullscreen"
arm
awake_for "turned on during fullscreen"
ok "still fullscreen" "$(hyprctl activewindow | awk '$1 == "fullscreen:" { print $2 }')" 2
locks_alone "fullscreen"
pkill -x kitty; sleep 1

echo "--- locking with Caffeine on"
ok "hypridle still runs" "$(idle_up)" yes
set_caf true
ok "locks at once" "$(lock_now)" yes
until_is 6 false caf
ok "locking turns Caffeine off" "$(caf)" false
ok "its window is gone" "$(layer)" no
sleep 1; echo SHOT=03-manual-lock; sleep 8
unlock

echo "--- locking when the shell is in trouble"
fresh_idle
set_caf true
P=$(panels)
if [ -n "$P" ]; then
    kill -STOP "$P"
    ok "the shell is frozen" "$(awk '{ print $3 }' "/proc/$P/stat")" T
    ok "shell frozen: locks" "$(lock_now)" yes
    say INFO "shell frozen: calls waiting right after locking: $(pgrep -fc '^qs -c panels ipc call caffeine')"
    sleep 7
    ok "shell frozen: no leftover call" "$(pgrep -fc '^qs -c panels ipc call caffeine')" 0
    kill -CONT "$P"; unlock
    say INFO "Caffeine after a lock while frozen: $(caf)"
    set_caf true
    kill "$P"; sleep 2
    ok "the shell is gone" "$(yesno kill -0 "$P")" no
    ok "shell gone: locks" "$(lock_now)" yes
    unlock
    hx 'qs -c panels'; until_is 20 false caf
    ok "shell restarted: Caffeine off" "$(caf)" false
else
    say SKIP "shell frozen / shell gone" "couldn't find the shell's process"
fi

echo "--- quick toggling"
for _ in $(seq 20); do ipc caffeine toggle; done
ok "20 toggles end where they began" "$(caf)" false
sleep 2
ok "no window left behind" "$(layer)" no
fresh_idle
until_is $((LOCK + 12)) yes locked
ok "idle lock works afterwards" "$(locked)" yes
unlock
pkill -x hypridle

echo "--- cost (shell CPU ticks in 20 s, 100 per second)"
P=$(panels)
screen_on; sleep 2
say INFO "for the cost: screen $(screens), session $(session)"; echo SHOT=04-cost; sleep 6
if [ -n "$P" ]; then
    a=$(ticks "$P"); sleep 20; b=$(ticks "$P"); say INFO "Caffeine off: $((b - a))"
    set_caf true
    a=$(ticks "$P"); sleep 20; b=$(ticks "$P"); say INFO "Caffeine on: $((b - a))"
    set_caf false
fi
say INFO "QML warnings naming Caffeine: $(qs log -c panels 2>/dev/null | grep -i caffeine | grep -ciE 'warn|error')"
say SKIP "the Super+L key itself, real suspend and wake, unplugging a monitor" "can't be done from here"
