#!/system/bin/sh
# AkarZygisk swap test -- v11. Does <APP> run with the files of a test zip in the installed module?
#
# What it changes on the phone:
#   prepare <zip>    copies the installed module (it must be the original debug 38) to
#                    /data/adb/akar-swap-v11/backup and unpacks the test zip <zip>, a file name in
#                    /sdcard/Download/akarzygisk-zips, next to it. The module itself is not touched.
#   set <L><D><P>    puts the debug 38 (D) or test zip (T) loader L, zygiskd D and zygisk-ptrace P
#                    into the installed module, e.g. TDD or TTT. Takes effect after a reboot.
#   boot <0..255>    sets the boot switches of the test loader, empty files in
#                    /data/adb/akar-zygisk: 1 akz-e1, 2 akz-e2, 4 akz-z, 8 akz-s, 16 akz-k, 32 akz-r,
#                    64 akz-zj, 128 akz-zf (add them up). Takes effect after a reboot.
#   test TDD "0 1"   for each value of debug.akz.var in the list: checks the switch on the
#                    Calculator app, launches <APP> three times and writes the raw result to
#                    /sdcard/Download/akar-swap-v11-TDD-<build>-b<boot>.txt. Sets the properties
#                    back at the end. A loader without the test code (a plain build) has no
#                    switches: the check is skipped and each value in the list is one round of
#                    three launches.
#   wait TDD "0 1"   the same, in the background once the owner has unlocked; progress in $W/status.
#   restore          puts the backup back and removes the boot switches. Active after a reboot.
#   clean            deletes /data/adb/akar-swap-v11 (only after a restore).
# Undo by hand:  sh /sdcard/Download/akar-swap-v11.sh restore  and reboot.
# Boot switches (zygote side, fixed per boot): e1 first log line of the loader, e2 rest of the
#   injection, z zygote afterwards, s the system_server child. From build 45 on: r no log lines,
#   the loader zeroes the argument and scratch registers once its JNI hooks are installed; zj only
#   the zygote lines of the JNI hook step; zf only the other zygote lines.
# debug.akz.var (per launch, read by zygote before the fork): 0 child silent, 1 child writes all
#   lines, 2 zygote writes one line right before the fork, 3 is 2 and 1, 4 zygote writes one line
#   earlier, where liblog closes its socket again before the fork, 5 zygote clears the SIMD
#   registers right before the fork, 6 the child clears them right before it unmaps the loader.
#   A value only counts while the uptime is below debug.akz.until, which this script keeps ahead.
# v11: the daemon and the ptracer can come from the test zip too (TTT), and a loader without the
#   test code can be tested, to try a whole release build.
# v10: boot switches 32, 64 and 128. The debug 38 files come from the backup, so only the test
#   zip is needed, and it is named on the command line. The check also shows the registers of
#   zygote that held text right after the JNI hooks were installed. The build of the test loader
#   is part of the name of the result file.
# v9: boot switch 16 (akz-k) writes no log lines. The loader zeroes the unused part of
#   the stack of zygote once its JNI hooks are installed.
# v8: the check also shows which SIMD registers of zygote held text when it forked. Pieces of
#   the package name in that text are replaced before anything is written.
# Waits while the phone is locked and repeats a launch during which it got locked.
# Safe to run twice. It does not clear logcat. The package name is written as <APP>.

VER=11
HARMLESS=com.miui.calculator
CFG=/data/adb/akar-zygisk
M=/data/adb/modules/akar-zygisk
W=/data/adb/akar-swap-v11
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

# sha256 of the arm64 files of the original debug 38 module (38-e297c6c-debug)
D38_L=aeb93394f5ca08936213bba2322859850e8f77c1b0e2bab7bb18fd9212a91313
D38_D=4488259a8b6e5dcfe7a4d4db928f3704148dbad1d2b58b5c1491d2755d433133
D38_P=53713daef15b1abe5341dd79260b6415ab13a1011ffda79303c0dc71c442335b
combo_ok() { case "$1" in [DT][DT][DT]) ;; *) die "give three letters, each D or T: loader, daemon, ptracer, e.g. TDD or TTT" ;; esac; }
# does the unpacked test loader carry the test code (boot switches, proof line)?
plain() { ! grep -q akz-e1 "$W/test/lib/arm64-v8a/libzygisk.so" 2>/dev/null; }
src() { # <combo> <part> <installed path> <path in the zip>: the file that part is taken from
  case "$2" in L) c=$(echo "$1" | cut -c1) ;; D) c=$(echo "$1" | cut -c2) ;; P) c=$(echo "$1" | cut -c3) ;; esac
  case "$c" in T) echo "$W/test/$4" ;; *) echo "$W/backup/$3" ;; esac
}
build() { cat "$W/build" 2>/dev/null || echo unknown; }
put() { # <source> <target> <type> <mode>: copy beside the target, check, then rename over it
  cp "$1" "$2.new" && chown 0:0 "$2.new" && chmod "$4" "$2.new" && chcon "u:object_r:$3:s0" "$2.new" \
    && [ "$(sum "$1")" = "$(sum "$2.new")" ] && mv -f "$2.new" "$2" || { rm -f "$2.new"; die "could not write $2"; }
}

prepare() { # <file name of the test zip>
  [ -n "$1" ] || die "name the test zip, a file in $Z"
  zip="$Z/$1"; [ -f "$zip" ] || die "$zip is missing"
  mkdir -p "$W" && chmod 700 "$W"
  if [ ! -f "$W/backup/module.prop" ]; then
    # the backup is what D stands for and what restore puts back, so it has to be the original
    [ "$(sum "$M/lib64/libzygisk.so")" = $D38_L ] && [ "$(sum "$M/bin/zygiskd64")" = $D38_D ] && [ "$(sum "$M/bin/zygisk-ptrace64")" = $D38_P ] \
      || die "the installed module is not the original debug 38; put that back first"
    cp -a "$M" "$W/backup" || die "backup failed"
  fi
  rm -rf /data/adb/akar-swap-v11/test; mkdir "$W/test"
  unzip -o -q "$zip" 'lib/*' 'bin/*' module.prop -d "$W/test" || die "could not unpack $zip"
  echo "$FILES" | while IFS='|' read -r i s p t m; do
    [ "$(sum "$W/test/$s")" = "$(cat "$W/test/$s.sha256")" ] || { echo "checksum mismatch: $s"; exit 1; }
  done || die "the test zip did not pass its own checksums"
  # build number and commit of the test loader, for the name of the result file
  sed -n 's/^version=.*(\([0-9]*-[0-9a-f]*\)-.*/\1/p' "$W/test/module.prop" > "$W/build"
  echo "test loader: build $(build), libzygisk.so $(sum "$W/test/lib/arm64-v8a/libzygisk.so"), $(plain && echo "no test code" || echo "with test code")"
  echo "$FILES" | while IFS='|' read -r i s p t m; do
    [ "$(sum "$M/$i")" = "$(sum "$W/backup/$i")" ] && a=same || a=DIFFERENT
    echo "$i installed against backup: $a"
  done
}

set_combo() {
  combo_ok "$1"; [ -f "$W/backup/module.prop" ] && [ -d "$W/test/lib" ] || die "run prepare first"
  echo "$FILES" | while IFS='|' read -r i s p t m; do put "$(src "$1" "$p" "$i" "$s")" "$M/$i" "$t" "$m"; done || exit 1
  sync; echo "set $1 -- active after a reboot"
}

SW="akz-e1 akz-e2 akz-z akz-s akz-k akz-r akz-zj akz-zf"   # worth 1, 2, 4, ... in this order
boot_now() { b=0; v=1; for f in $SW; do [ -e $CFG/$f ] && b=$((b+v)); v=$((v*2)); done; echo $b; }
set_boot() {
  case "$1" in [0-9]|[1-9][0-9]|1[0-9][0-9]|2[0-4][0-9]|25[0-5]) ;; *) die "give a number from 0 to 255" ;; esac
  v=1; for f in $SW; do rm -f $CFG/$f; [ $(($1 & v)) != 0 ] && : > $CFG/$f; v=$((v*2)); done
  sync; echo "boot switches set to $(boot_now) -- active after a reboot"
}

restore() {
  [ -f "$W/backup/module.prop" ] || die "no backup in $W"
  for f in $SW; do rm -f $CFG/$f; done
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
# replace every piece of 4 or more characters that also occurs in the package name
redfrag() { awk -v pkg="$(printf '%s' "$PKG" | tr 'A-Z' 'a-z')" '{ out = ""; s = $0; n = length(s); i = 1
  while (i <= n) { hit = 0
    for (L = n - i + 1; L >= 4; L--) if (index(pkg, tolower(substr(s, i, L)))) { hit = L; break }
    if (hit) { out = out "<APP-part>"; i += hit } else { out = out substr(s, i, 1); i++ } }
  print out }'; }
zpid() { for p in $(pidof zygote64); do [ "$(awk '/^PPid/{print $2}' /proc/$p/status 2>/dev/null)" = 1 ] && echo $p; done | head -1; }
# a plain loader reads no properties, so none are created for it
ahead() { plain || setprop debug.akz.until $(( $(cut -d. -f1 /proc/uptime) + 90 )); }
run_test() {
  combo_ok "$1"; C=$1; VARS=${2:-"0 1"}; B=$(boot_now); OUT=$OUTDIR/akar-swap-v$VER-$C-$(build)-b$B.txt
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
  want_l=$(sum "$(src "$C" L lib64/libzygisk.so lib/arm64-v8a/libzygisk.so)"); have_l=$(sum /data/adb/akar-zygisk-tmp/lib64/libzygisk.so)
  want_d=$(sum "$(src "$C" D bin/zygiskd64 bin/arm64-v8a/zygiskd)"); have_d=$(sum "/proc/$D64/exe")
  want_p=$(sum "$(src "$C" P bin/zygisk-ptrace64 lib/arm64-v8a/libzygisk_ptrace.so)"); have_p=$(sum "/proc/$T64/exe")
  [ "$want_l" = "$have_l" ] || die "running libzygisk.so is not the one for $C"
  [ "$want_d" = "$have_d" ] || die "running zygiskd64 is not the one for $C"
  [ "$want_p" = "$have_p" ] || die "running zygisk-ptrace64 is not the one for $C"
  hold

  LOGF=$W/test.$$.log; : > "$LOGF"; LC=""
  trap '[ -n "$LC" ] && kill "$LC" 2>/dev/null; rm -f "$W"/test.$$.*; am force-stop "$PKG" 2>/dev/null; plain || { setprop debug.akz.var 0; setprop debug.akz.proof 0; setprop debug.akz.until 0; }' EXIT
  trap 'exit 130' INT TERM
  {
    echo "===== Akar log-switch test v$VER, combination $C (L=libzygisk.so D=zygiskd P=zygisk-ptrace; D=debug 38, T=test build $(build)) ====="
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
    echo "boot files  : $B   values of debug.akz.var to test: $VARS"
  } > "$OUT"
  Z0=$(zpid); [ -n "$Z0" ] || die "no zygote64"
  SUMMARY=""
  for v in $VARS; do
    [ "$(zpid)" = "$Z0" ] || die "zygote64 restarted (was $Z0)"
    if plain; then
      CHECK="check: none, this loader has no test code"; echo "var $v $CHECK"
    else
      setprop debug.akz.var "$v"; [ "$(getprop debug.akz.var)" = "$v" ] || die "could not set debug.akz.var"
      hold; ahead; selfcheck "$v"
      case "$CHECK" in *no-proof-line*) sleep 3; hold; ahead; selfcheck "$v" ;; esac
      case "$CHECK" in *"akz boot=$B "*) ;; *) die "the loader does not report boot switches $B: $CHECK" ;; esac
    fi
    DIED=0; LIVED=0
    r=0
    while [ $((DIED+LIVED)) -lt 3 ] && [ $r -lt 12 ]; do
      r=$((r+1)); hold; ahead; am force-stop "$PKG"; sleep 3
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
      res="$res [loader lines: child $(awk -v p="${first:-none}" '$3 == p && ($6 ~ /^zygisk-core/ || $6 ~ /^LSPlt/)' "$LOGF.cut" | wc -l), zygote $(awk -v p="$Z0" '$3 == p && ($6 ~ /^zygisk-core/ || $6 ~ /^LSPlt/)' "$LOGF.cut" | wc -l)]"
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
  plain || { setprop debug.akz.var 0; setprop debug.akz.until 0; }
  { echo; echo "===== result $C, build $(build), boot switches $B =====$SUMMARY"; } >> "$OUT"
  echo "result $C, build $(build), boot switches $B:$SUMMARY"
  echo "raw -> $OUT"
}

# Is the switch doing what its number says? Start Calculator once, read the loader's proof line
# and count the loader's log lines in zygote and in the new process.
selfcheck() { # <var>
  setprop debug.akz.proof 1; am force-stop "$HARMLESS"; sleep 1
  : > "$LOGF"; logcat -b main,events -v threadtime -T 1 > "$LOGF" 2>/dev/null & LC=$!
  sleep 1; mark=$(date '+%m-%d %H:%M:%S.%N' | cut -c1-18)
  monkey -p "$HARMLESS" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  sleep 4; kill "$LC" 2>/dev/null; LC=""; sleep 1; setprop debug.akz.proof 0
  awk -v m="$mark" '($1 " " $2) >= m' "$LOGF" > "$LOGF.cut"
  sp=$(awk '$6 == "zygisk-akz:" { print $3; exit }' "$LOGF.cut")
  zp=" $Z0 "
  nc=$(awk -v p="${sp:-none}" '$3 == p && ($6 ~ /^zygisk-core/ || $6 ~ /^LSPlt/)' "$LOGF.cut" | wc -l)
  nz=$(awk -v z="$zp" 'index(z, " " $3 " ") && ($6 ~ /^zygisk-core/ || $6 ~ /^LSPlt/)' "$LOGF.cut" | wc -l)
  pr=$(grep -o 'akz boot=[0-9]* e1=[0-9]* e2=[0-9]* z=[0-9]* late=[0-9]* mode=[0-9]*\( r=[0-9]*\)\{0,1\}' "$LOGF.cut" | head -1)
  rg=$(grep -o 'akz regs with text at fork: .*' "$LOGF.cut" | head -1 | red | redfrag)
  rh=$(grep -o 'akz regs with text after hooks: .*' "$LOGF.cut" | head -1 | red | redfrag)
  CHECK="check: loader lines zygote=$((nz)) child=$((nc)) | ${pr:-no-proof-line} | ${rg:-no-regs-line} | ${rh:-no-after-hooks-line}"
  am force-stop "$HARMLESS"
  { echo; echo "===== var $1 $CHECK"; awk -v p="${sp:-none}" -v z="$zp" '($3 == p || index(z, " " $3 " ")) && ($6 ~ /zygisk/ || $6 ~ /^LSPlt/)' "$LOGF.cut" | head -n 20 | red; } >> "$OUT"
  echo "var $1 $CHECK"
}

wait_test() {
  combo_ok "$1"; S=$W/status; echo "waiting for unlock ($1, boot $(boot_now), values ${2:-0 1})" > "$S"; n=0
  until dumpsys user 2>/dev/null | grep -q '0=RUNNING_UNLOCKED' && dumpsys window 2>/dev/null | grep -q 'isKeyguardShowing=false' && [ -f /sdcard/Download/appname.txt ]; do
    n=$((n+1)); [ $n -gt 600 ] && { echo "TIMEOUT: still locked" >> "$S"; exit 3; }; sleep 2
  done
  echo "unlocked at uptime $(cut -d' ' -f1 /proc/uptime)" >> "$S"; sleep 10
  # through a pipe: am and settings refuse to write straight into a file under /data/adb
  sh "$W/run.sh" test "$1" "$2" 2>&1 </dev/null | cat >> "$S"
  echo FINISHED >> "$S"
}

case "$1" in
  prepare) prepare "$2"; cp "$0" "$W/run.sh" ;;
  wait) wait_test "$2" "$3" ;;
  set) set_combo "$2" ;;
  boot) set_boot "$2" ;;
  test) run_test "$2" "$3" ;;
  restore) restore ;;
  clean)
    [ -d "$W" ] || exit 0
    [ "$(sum "$M/lib64/libzygisk.so")$(sum "$M/bin/zygiskd64")$(sum "$M/bin/zygisk-ptrace64")" = "$(sum "$W/backup/lib64/libzygisk.so")$(sum "$W/backup/bin/zygiskd64")$(sum "$W/backup/bin/zygisk-ptrace64")" ] \
      || die "the module is not restored yet"
    [ "$(boot_now)" = 0 ] || die "the boot switches are still set"
    rm -rf /data/adb/akar-swap-v11; echo "removed $W" ;;
  *) echo "usage: sh $0 prepare ZIP | set LDP | boot N | test LDP \"values\" | wait LDP \"values\" | restore | clean" ;;
esac
