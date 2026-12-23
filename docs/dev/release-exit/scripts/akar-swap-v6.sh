#!/system/bin/sh
# AkarZygisk log-switch test -- v6. Why does <APP> exit when the release loader is silent?
#
# What it changes on the phone:
#   prepare        copies the installed module to /data/adb/akar-swap-v6/backup and unpacks the
#                  zips next to it. The module itself is not touched.
#   set <L><D><P>  puts the release (R), debug (D) or test (T) loader L, and the R or D zygiskd and
#                  zygisk-ptrace, into the installed module. Takes effect after a reboot.
#   test TDD       for each value of debug.akz.var (see VARS below) checks the switch on the
#                  Settings app, launches <APP> three times and writes the raw result to
#                  /sdcard/Download/akar-swap-v6-TDD.txt. Sets the property back to 0 at the end.
#   wait TDD       the same, in the background once the owner has unlocked; progress in $W/status.
#   restore        puts the backup back. Takes effect after a reboot.
#   clean          deletes /data/adb/akar-swap-v6 (only after a restore).
# Undo by hand:  sh /sdcard/Download/akar-swap-v6.sh restore  and reboot.
# debug.akz.var: 0 silent, 1 all log lines, 2 only before fork, 3 only in the child,
#                4 silent with /dev/null held on a low fd, 5 silent with a 100 ms wait.
# v6: v5 went on while the phone was locked again (screen switched off right after the unlock).
#   v6 waits for the owner before every launch and repeats a launch during which the phone got
#   locked. The switch check no longer needs Settings to start: it reads the first process that
#   printed the proof line. It reuses the work folder of v5, renamed.
# Safe to run twice. It does not clear logcat. The package name is written as <APP>.

VER=6
VARS="0 1 2 3 4 5 0"
HARMLESS=com.android.settings
M=/data/adb/modules/akar-zygisk
W=/data/adb/akar-swap-v6
Z=/sdcard/Download/akarzygisk-zips
OUTDIR=/sdcard/Download
[ "$(id -u)" = 0 ] || { echo "Run this as root."; exit 1; }
[ -f "$M/module.prop" ] || { echo "The Akar module is not installed."; exit 1; }
die() { echo "STOP: $*"; exit 1; }
sum() { sha256sum "$1" 2>/dev/null | cut -d' ' -f1; }

# installed path | path inside the unpacked zip | part (L, D or P) | SELinux type | mode
FILES="lib64/libzygisk.so|lib/arm64-v8a/libzygisk.so|L|system_lib_file|0644
lib/libzygisk.so|lib/armeabi-v7a/libzygisk.so|L|system_lib_file|0644
bin/zygiskd64|bin/arm64-v8a/zygiskd|D|system_file|0755
bin/zygiskd32|bin/armeabi-v7a/zygiskd|D|system_file|0755
bin/zygisk-ptrace64|lib/arm64-v8a/libzygisk_ptrace.so|P|system_file|0755
bin/zygisk-ptrace32|lib/armeabi-v7a/libzygisk_ptrace.so|P|system_file|0755"

combo_ok() { case "$1" in [RDT][RD][RD]) ;; *) die "give three letters: loader R, D or T, then R or D twice, e.g. TDD" ;; esac; }
src_dir() { # <combo> <part>
  case "$2" in L) c=$(echo "$1" | cut -c1) ;; D) c=$(echo "$1" | cut -c2) ;; P) c=$(echo "$1" | cut -c3) ;; esac
  case "$c" in D) echo "$W/debug" ;; T) echo "$W/test" ;; *) echo "$W/release" ;; esac
}
put() { # <source> <target> <type> <mode>: copy beside the target, check, then rename over it
  cp "$1" "$2.new" && chown 0:0 "$2.new" && chmod "$4" "$2.new" && chcon "u:object_r:$3:s0" "$2.new" \
    && [ "$(sum "$1")" = "$(sum "$2.new")" ] && mv -f "$2.new" "$2" || { rm -f "$2.new"; die "could not write $2"; }
}

prepare() {
  mkdir -p "$W" && chmod 700 "$W"
  if [ ! -f "$W/backup/module.prop" ]; then cp -a "$M" "$W/backup" || die "backup failed"; fi
  for b in release debug test; do
    case "$b" in
      test) zip="$Z/AkarZygisk-v0.1.0-41-31757b1-release.zip" ;;
      *)    zip="$Z/AkarZygisk-v0.1.0-38-e297c6c-$b.zip" ;;
    esac
    [ -f "$zip" ] || die "$zip is missing"
    rm -rf "$W/$b"; mkdir "$W/$b"
    unzip -o -q "$zip" 'lib/*' 'bin/*' module.prop -d "$W/$b" || die "could not unpack $zip"
    echo "$FILES" | while IFS='|' read -r i s p t m; do
      [ "$(sum "$W/$b/$s")" = "$(cat "$W/$b/$s.sha256")" ] || { echo "checksum mismatch: $b $s"; exit 1; }
    done || die "zip $b did not pass its own checksums"
  done
  echo "$FILES" | while IFS='|' read -r i s p t m; do
    [ "$(sum "$M/$i")" = "$(sum "$W/backup/$i")" ] && a=ok || a=DIFFERENT
    [ "$(sum "$M/$i")" = "$(sum "$W/debug/$s")" ] && d=debug || d=other
    [ "$(sum "$M/$i")" = "$(sum "$W/release/$s")" ] && d=release
    echo "$i backup=$a installed=$d"
  done
}

set_combo() {
  combo_ok "$1"; [ -f "$W/backup/module.prop" ] && [ -d "$W/release/lib" ] && [ -d "$W/debug/lib" ] && [ -d "$W/test/lib" ] || die "run prepare first"
  echo "$FILES" | while IFS='|' read -r i s p t m; do put "$(src_dir "$1" "$p")/$s" "$M/$i" "$t" "$m"; done || exit 1
  sync; echo "set $1 -- active after a reboot"
}

restore() {
  [ -f "$W/backup/module.prop" ] || die "no backup in $W"
  echo "$FILES" | while IFS='|' read -r i s p t m; do put "$W/backup/$i" "$M/$i" "$t" "$m"; done || exit 1
  sync; echo "restored -- active after a reboot"
}

# ---- test ----
unlocked() { dumpsys user 2>/dev/null | grep -q '0=RUNNING_UNLOCKED' && dumpsys window 2>/dev/null | grep -q 'isKeyguardShowing=false'; }
hold() { # the launches only count while the phone is unlocked: wait for the owner, up to 15 min
  h=0
  until unlocked; do
    [ $h = 0 ] && echo "LOCKED at $(date +%T) -- waiting for the owner to unlock"
    h=$((h+1)); [ $h -gt 450 ] && die "the phone stayed locked"; sleep 2
  done
  if [ $h -gt 0 ]; then echo "unlocked again at $(date +%T)"; sleep 4; fi
  return 0
}
run_test() {
  combo_ok "$1"; C=$1; OUT=$OUTDIR/akar-swap-v$VER-$C.txt
  PKG=$(head -n1 "$OUTDIR/appname.txt" | tr -d ' \t\r\n'); [ -n "$PKG" ] || die "appname.txt is empty"
  esc() { printf '%s' "$1" | sed 's/[.[\]\\*^$\/]/\\&/g'; }
  PE=$(esc "$PKG"); P15=$(esc "$(printf '%s' "$PKG" | cut -c1-15)")
  T15=$(esc "$(printf '%s' "$PKG" | sed 's/^.*\(.\{15\}\)$/\1/')"); PFX=$(esc "$(echo "$PKG" | cut -d. -f1-3)"); PF2=$(esc "$(echo "$PKG" | cut -d. -f1-2)")
  red() {
    sed -e "s/$PE/<APP>/g" -e "s/$PFX/<APP>/g" -e "s/$P15/<APP>/g" -e "s/$T15/<APP>/g" -e "s/$PF2/<APP>/g" \
      -e 's#<APP>[./:][A-Za-z0-9_.$:/]\{1,\}#<APP>/<x>#g' \
      -e 's/[A-Za-z0-9._%+-]\{1,\}@[A-Za-z0-9.-]\{1,\}\.[A-Za-z]\{2,\}/<EMAIL>/g'
  }
  # are the running files the ones this test is about?
  D64=$(pidof zygiskd64 | tr ' ' '\n' | sort -n | head -1); T64=$(pidof zygisk-ptrace64 | tr ' ' '\n' | sort -n | head -1)
  [ -n "$D64" ] && [ -n "$T64" ] || die "Akar is not running"
  want_l=$(sum "$(src_dir "$C" L)/lib/arm64-v8a/libzygisk.so"); have_l=$(sum /data/adb/akar-zygisk-tmp/lib64/libzygisk.so)
  want_d=$(sum "$(src_dir "$C" D)/bin/arm64-v8a/zygiskd");      have_d=$(sum "/proc/$D64/exe")
  want_p=$(sum "$(src_dir "$C" P)/lib/arm64-v8a/libzygisk_ptrace.so"); have_p=$(sum "/proc/$T64/exe")
  [ "$want_l" = "$have_l" ] || die "running libzygisk.so is not the one for $C"
  [ "$want_d" = "$have_d" ] || die "running zygiskd64 is not the one for $C"
  [ "$want_p" = "$have_p" ] || die "running zygisk-ptrace64 is not the one for $C"
  hold

  LOGF=$W/test.$$.log; : > "$LOGF"; LC=""
  trap '[ -n "$LC" ] && kill "$LC" 2>/dev/null; rm -f "$W"/test.$$.*; am force-stop "$PKG" 2>/dev/null; setprop debug.akz.var 0; setprop debug.akz.proof 0' EXIT
  trap 'exit 130' INT TERM
  {
    echo "===== Akar log-switch test v$VER, combination $C (L=libzygisk.so D=zygiskd P=zygisk-ptrace; R=release D=debug T=test) ====="
    echo "date        : $(date)"
    echo "uptime      : $(cut -d' ' -f1 /proc/uptime) s   boot_id $(cat /proc/sys/kernel/random/boot_id)"
    echo "load        : $(cat /proc/loadavg)"
    echo "module      : $(grep ^version= $M/module.prop)"
    echo "running     : libzygisk.so $have_l"
    echo "              zygiskd64    $have_d (pid $D64)"
    echo "              ptrace64     $have_p (pid $T64)"
    echo "adb_enabled : $(settings get global adb_enabled)   dev options: $(settings get global development_settings_enabled)"
    echo "app         : $(dumpsys package "$PKG" 2>/dev/null | grep -m1 versionName | tr -d ' ')"
    echo "zygisk mods : $(for d in /data/adb/modules/*/zygisk; do x=${d%/zygisk}; [ -f "$x/disable" ] || printf '%s ' "${x##*/}"; done)"
    echo "teeka       : $(grep ^version= /data/adb/modules/teeka/module.prop 2>/dev/null)"
    echo "config      : $(tr '\n' ' ' < /data/adb/akar-zygisk/config)"
  } > "$OUT"
  SUMMARY=""
  for v in $VARS; do
    setprop debug.akz.var "$v"; [ "$(getprop debug.akz.var)" = "$v" ] || die "could not set debug.akz.var"
    hold; selfcheck "$v"
    DIED=0; LIVED=0
    r=0
    while [ $((DIED+LIVED)) -lt 3 ] && [ $r -lt 12 ]; do
      r=$((r+1)); hold; am force-stop "$PKG"; sleep 3
      : > "$LOGF"; logcat -b main,system,crash,events -v threadtime -T 1 > "$LOGF" 2>/dev/null & LC=$!
      sleep 1; k=0
      while [ -n "$(pidof "$PKG")" ] && [ $k -lt 10 ]; do am force-stop "$PKG"; k=$((k+1)); sleep 0.3; done
      mark=$(date '+%m-%d %H:%M:%S.%N' | cut -c1-18)
      monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
      sleep 8; now=$(pidof "$PKG" | tr ' ' '\n' | head -1)
      kill "$LC" 2>/dev/null; LC=""; sleep 1
      awk -v m="$mark" '($1 " " $2) >= m' "$LOGF" > "$LOGF.cut"
      first=$(grep ' am_proc_start' "$LOGF.cut" | grep -F ",$PKG," | head -1 | sed 's/.*am_proc_start: \[[0-9]*,\([0-9]*\),.*/\1/')
      crashes=$(grep ' am_crash' "$LOGF.cut" | grep -cF ",$PKG,")
      if ! unlocked; then res="NOT COUNTED (the phone got locked during the launch)"
      elif [ -z "$first" ]; then res="NOT STARTED (no process start seen)"
      elif [ "$crashes" -gt 0 ]; then res="DIED (am_crash x$crashes)"; DIED=$((DIED+1))
      elif [ "$now" = "$first" ]; then res="ALIVE after 8 s, same pid"; LIVED=$((LIVED+1))
      else res="UNCLEAR (first pid $first, now ${now:-none}, no am_crash)"; fi
      { echo; echo "===== var $v launch $r: $res ====="
        echo "--- start / death events"
        grep -E ' am_proc_start| am_proc_bound| am_proc_died| am_kill| am_crash| am_anr' "$LOGF.cut" | grep -F "$PKG" | red
        echo "--- everything logged under the first pid ($first), up to 120 lines"
        [ -n "$first" ] && awk -v p="$first" '$3 == p' "$LOGF.cut" | head -n 120 | red
        echo "--- Akar lines, up to 30"
        grep -E ' (zygiskd|zygisk-core|zygisk-ptrace|LSPlt)[0-9]* *:' "$LOGF.cut" | head -n 30 | red
      } >> "$OUT"
      echo "var $v launch $r: $res"
    done
    SUMMARY="$SUMMARY
var $v: died $DIED, alive $LIVED (of $r launches) | $CHECK"
  done
  setprop debug.akz.var 0
  { echo; echo "===== result $C =====$SUMMARY"; } >> "$OUT"
  echo "result $C:$SUMMARY"
  echo "raw -> $OUT"
}

# Is the switch doing what its number says? Start Settings once (it brings up a few processes)
# and count the loader's log lines in zygote and in the first new process.
selfcheck() { # <var>
  setprop debug.akz.proof 1; am force-stop "$HARMLESS"; sleep 1
  : > "$LOGF"; logcat -b main,events -v threadtime -T 1 > "$LOGF" 2>/dev/null & LC=$!
  sleep 1; mark=$(date '+%m-%d %H:%M:%S.%N' | cut -c1-18)
  monkey -p "$HARMLESS" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep 4; kill "$LC" 2>/dev/null; LC=""; sleep 1; setprop debug.akz.proof 0
  awk -v m="$mark" '($1 " " $2) >= m' "$LOGF" > "$LOGF.cut"
  sp=$(awk '$6 == "zygisk-akz:" { print $3; exit }' "$LOGF.cut")
  zp=" $(pidof zygote64) "
  nc=$(awk -v p="${sp:-none}" '$3 == p && ($6 ~ /^zygisk-core/ || $6 ~ /^LSPlt/)' "$LOGF.cut" | wc -l)
  nz=$(awk -v z="$zp" 'index(z, " " $3 " ") && ($6 ~ /^zygisk-core/ || $6 ~ /^LSPlt/)' "$LOGF.cut" | wc -l)
  pr=$(grep -o 'akz mode=[0-9]* held=-*[0-9]*' "$LOGF.cut" | head -1)
  CHECK="check: log lines before-fork=$((nz)) child=$((nc)) | ${pr:-no-proof-line}"
  am force-stop "$HARMLESS"
  { echo; echo "===== var $1 $CHECK"; awk -v p="${sp:-none}" -v z="$zp" '($3 == p || index(z, " " $3 " ")) && ($6 ~ /zygisk/ || $6 ~ /^LSPlt/)' "$LOGF.cut" | head -n 20 | red; } >> "$OUT"
  echo "var $1 $CHECK"
}

wait_test() {
  combo_ok "$1"; S=$W/status; echo "waiting for unlock ($1)" > "$S"; n=0
  until dumpsys user 2>/dev/null | grep -q '0=RUNNING_UNLOCKED' && dumpsys window 2>/dev/null | grep -q 'isKeyguardShowing=false' && [ -f /sdcard/Download/appname.txt ]; do
    n=$((n+1)); [ $n -gt 600 ] && { echo "TIMEOUT: still locked" >> "$S"; exit 3; }; sleep 2
  done
  echo "unlocked at uptime $(cut -d' ' -f1 /proc/uptime)" >> "$S"; sleep 10
  # through a pipe: am and settings refuse to write straight into a file under /data/adb
  sh "$W/run.sh" test "$1" 2>&1 </dev/null | cat >> "$S"
  echo FINISHED >> "$S"
}

case "$1" in
  prepare) prepare; cp "$0" "$W/run.sh" ;;
  wait) wait_test "$2" ;;
  set) set_combo "$2" ;;
  test) run_test "$2" ;;
  restore) restore ;;
  clean)
    [ -d "$W" ] || exit 0
    [ "$(sum "$M/lib64/libzygisk.so")$(sum "$M/bin/zygiskd64")$(sum "$M/bin/zygisk-ptrace64")" = "$(sum "$W/backup/lib64/libzygisk.so")$(sum "$W/backup/bin/zygiskd64")$(sum "$W/backup/bin/zygisk-ptrace64")" ] \
      || die "the module is not restored yet"
    rm -rf "$W"; echo "removed $W" ;;
  *) echo "usage: sh $0 prepare | set LDP | test LDP | wait LDP | restore | clean" ;;
esac
