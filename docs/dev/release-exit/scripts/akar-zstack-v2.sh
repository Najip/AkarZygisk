#!/system/bin/sh
# akar-zstack v2 -- read-only: the text that sits in the main-thread stack of zygote64 and of a
# freshly started app (Calculator). Used to see what the loader leaves there for apps to inherit.
# What it changes on the phone: starts the Calculator app once and stops it again; writes
# /sdcard/Download/akar-zstack-v2-<label>.txt. Nothing else. Safe to run twice.
# Pieces of the package name in /sdcard/Download/appname.txt are replaced before writing.
# v2: lines are cut at 160 characters, v1 took minutes on the long environment lines.
# Usage: sh akar-zstack-v2.sh <label>
VER=2; L=${1:-X}; OUT=/sdcard/Download/akar-zstack-v$VER-$L.txt; T=/data/local/tmp/akz-zstack.$$
[ "$(id -u)" = 0 ] || { echo "Run this as root."; exit 1; }
PKG=$(head -n1 /sdcard/Download/appname.txt 2>/dev/null | tr -d ' \t\r\n'); [ -n "$PKG" ] || PKG=no.package.given
mkdir -p "$T" || exit 1
trap 'rm -rf "$T"; am force-stop com.miui.calculator 2>/dev/null' EXIT
trap 'exit 130' INT TERM
redfrag() { awk -v pkg="$(printf '%s' "$PKG" | tr 'A-Z' 'a-z')" '{ out = ""; s = $0; n = length(s); i = 1
  while (i <= n) { hit = 0
    for (L = n - i + 1; L >= 4; L--) if (index(pkg, tolower(substr(s, i, L)))) { hit = L; break }
    if (hit) { out = out "<APP-part>"; i += hit } else { out = out substr(s, i, 1); i++ } }
  print out }'; }
dump() { # <pid> <title>
  r=$(awk '/\[stack\]/{split($1,a,"-"); print a[1], a[2]}' "/proc/$1/maps"); s=${r% *}; e=${r#* }
  [ -n "$s" ] || { echo "===== $2: pid $1 has no [stack]"; return; }
  sp=$((0x${s%???})); ep=$((0x${e%???}))
  dd if="/proc/$1/mem" of="$T/s.bin" bs=4096 skip=$sp count=$((ep-sp)) 2>/dev/null
  echo "===== $2 (pid $1): stack $s-$e, sp now $(cut -d' ' -f8 "/proc/$1/syscall" 2>/dev/null), bytes with data $(tr -d '\0' < "$T/s.bin" | wc -c)"
  echo "--- text of 6 or more characters; the number is the distance from the top of the stack (hex)"
  strings -a -n 6 -t d "$T/s.bin" | awk -v tot=$(( (ep-sp)*4096 )) '{ o = $1; sub(/^ *[0-9]+ /, ""); printf "-%x %s\n", tot - o, substr($0, 1, 160) }' | redfrag
}
{
  echo "===== akar-zstack v$VER, label $L"
  echo "date   : $(date)   uptime $(cut -d' ' -f1 /proc/uptime) s   boot_id $(cat /proc/sys/kernel/random/boot_id)"
  echo "module : $(grep ^version= /data/adb/modules/akar-zygisk/module.prop)"
  echo "loader : $(sha256sum /data/adb/akar-zygisk-tmp/lib64/libzygisk.so | cut -d' ' -f1)"
  echo "akz    : $(ls /data/adb/akar-zygisk | grep '^akz-' | tr '\n' ' ') var=$(getprop debug.akz.var)"
} > "$OUT"
Z=""; for p in $(pidof zygote64); do [ "$(awk '/^PPid/{print $2}' /proc/$p/status)" = 1 ] && Z=$p; done
[ -n "$Z" ] || { echo "no main zygote64 found"; exit 1; }
dump "$Z" "zygote64 (main)" >> "$OUT"
am force-stop com.miui.calculator; sleep 1
logcat -b events -v threadtime -T 1 > "$T/ev" 2>/dev/null & LC=$!
sleep 1; monkey -p com.miui.calculator -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1; sleep 4; kill "$LC" 2>/dev/null
A=$(grep ' am_proc_start' "$T/ev" | grep -F 'com.miui.calculator' | head -1 | sed 's/.*am_proc_start: \[[0-9]*,\([0-9]*\),.*/\1/')
if [ -n "$A" ]; then dump "$A" "fresh app process" >> "$OUT"; else echo "===== fresh app process: none started" >> "$OUT"; fi
echo "written $OUT ($(wc -l < "$OUT") lines); zygote $Z, app ${A:-none}"
