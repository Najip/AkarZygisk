#!/system/bin/sh
# akar-zygote-snap v2 -- read-only picture of zygote64 and of one freshly started app (Calculator):
# status, thread names, fd targets, mappings by name, and the first 16 bytes of every mapping.
# Used to compare a boot with the silent (release-like) loader against a boot with the debug one.
# What it changes on the phone: starts the Calculator app once and stops it again (v1 used Settings, which did not start a new process); writes
# /sdcard/Download/akar-zygote-snap-v2-<label>.txt. Nothing else. Safe to run twice.
# Usage: sh akar-zygote-snap-v2.sh <label>

VER=2; L=${1:-X}; OUT=/sdcard/Download/akar-zygote-snap-v$VER-$L.txt; T=/data/local/tmp/akz-snap.$$
[ "$(id -u)" = 0 ] || { echo "Run this as root."; exit 1; }
mkdir -p "$T" || exit 1
trap 'rm -rf "$T"; am force-stop com.miui.calculator 2>/dev/null' EXIT
trap 'exit 130' INT TERM

snap() { # <pid> <title>
  p=$1
  [ -r "/proc/$p/maps" ] || { echo "===== $2: pid $p is gone"; return; }
  cat "/proc/$p/smaps" > "$T/smaps" 2>/dev/null; cat "/proc/$p/maps" > "$T/maps" 2>/dev/null
  echo "===== $2 (pid $p, ppid $(awk '/^PPid/{print $2}' /proc/$p/status), $(tr '\0' ' ' < /proc/$p/cmdline))"
  echo "--- status"; grep -E '^(Name|Uid|Threads|VmRSS|RssAnon|RssFile|TracerPid|Seccomp|NoNewPrivs):' "/proc/$p/status"
  echo "--- thread names"; for t in /proc/$p/task/*; do cat "$t/comm" 2>/dev/null; done | sort | uniq -c
  echo "--- fds"; for f in /proc/$p/fd/*; do echo "${f##*/} $(readlink "$f" 2>/dev/null)"; done | sort -n
  echo "--- mappings by name: count, kB, private-dirty kB, swap kB"
  awk '/^[0-9a-f]+-[0-9a-f]+ /{n=$6; for(i=7;i<=NF;i++) n=n" "$i; if(n=="") n="(none)"; c[n]++; cur=n}
       /^Size:/{s[cur]+=$2} /^Private_Dirty:/{d[cur]+=$2} /^Swap:/{w[cur]+=$2}
       END{for(k in c) print c[k], s[k], d[k], w[k], k}' "$T/smaps" | sort -k5
  echo "--- every mapping: perms kB offset name | first 16 bytes ($(wc -l < "$T/maps") mappings)"
  while read -r range perms off dev ino name; do
    start=${range%-*}; end=${range#*-}
    case "$perms" in r*) h=$(xxd -p -l 16 -s "0x$start" "/proc/$p/mem" 2>/dev/null) ;; *) h=noread ;; esac
    echo "$perms $(( (0x$end - 0x$start) / 1024 )) $off ${name:-(none)} | ${h:-unreadable}"
  done < "$T/maps"
}

{
  echo "===== akar-zygote-snap v$VER, label $L"
  echo "date   : $(date)   uptime $(cut -d' ' -f1 /proc/uptime) s   boot_id $(cat /proc/sys/kernel/random/boot_id)"
  echo "module : $(grep ^version= /data/adb/modules/akar-zygisk/module.prop)"
  echo "loader : $(sha256sum /data/adb/akar-zygisk-tmp/lib64/libzygisk.so | cut -d' ' -f1)"
  echo "akz    : var=$(getprop debug.akz.var) proof=$(getprop debug.akz.proof)"
} > "$OUT"

Z=""; for p in $(pidof zygote64); do [ "$(awk '/^PPid/{print $2}' /proc/$p/status)" = 1 ] && Z=$p; done
[ -n "$Z" ] || { echo "no main zygote64 found"; exit 1; }
snap "$Z" "zygote64 (main)" >> "$OUT"
C=""; for p in $(pidof zygote64); do [ "$(awk '/^PPid/{print $2}' /proc/$p/status)" = "$Z" ] && { C=$p; break; }; done
[ -n "$C" ] && snap "$C" "zygote64 (child kept ready, not yet an app)" >> "$OUT"

am force-stop com.miui.calculator; sleep 1
logcat -b events -v threadtime -T 1 > "$T/ev" 2>/dev/null & LC=$!
sleep 1; monkey -p com.miui.calculator -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1; sleep 4; kill "$LC" 2>/dev/null
A=$(grep ' am_proc_start' "$T/ev" | grep -F 'com.miui.calculator' | head -1 | sed 's/.*am_proc_start: \[[0-9]*,\([0-9]*\),.*/\1/')
if [ -n "$A" ]; then snap "$A" "fresh app process" >> "$OUT"; else echo "===== fresh app process: none started" >> "$OUT"; fi
echo "written $OUT ($(wc -l < "$OUT") lines); zygote $Z, ready child ${C:-none}, app ${A:-none}"
