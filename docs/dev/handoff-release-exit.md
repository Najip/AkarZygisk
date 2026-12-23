# Denylisted app exits on release builds only

Started 2026-12-22. The cause was found on 2026-12-23, the fix passed on the phone as a
release build the same day and is on `zn-api` and `main`. What is left is the other detectors.

Rules for everything written about this bug, in this file, in logs, scripts and commits:

- The app is `<APP>` and nothing else. Never write its name or label, what kind of app it is,
  its uid, its version, the names of its screens or classes, or line numbers of its frames.
- The real package name is kept only on the test phone, in `/sdcard/Download/appname.txt`.
  Scripts read it from there at run time and replace it in what they write.
- The raw output files of the tests stay on the phone. They contain start and crash events of
  `<APP>` with its uid, and one line with its version. Do not copy them, or lines from them,
  into a repo. `docs/dev/release-exit/results-summary.txt` holds the result lines only.

## State on 2026-12-23, 12:45: cause found, fix tested and merged

The cause: the JNI hook step of the loader leaves sixteen bytes of a method signature,
`ring;Z[Ljava/lan`, in SIMD register v7 of zygote's main thread. Zygote carries them into the
main stack of every app, and `<APP>` exits when they are there. A loader that logs overwrites
v7 by accident after each hook, which is why the debug build was never caught. Detail in
"The cause" further down.

The fix: `clear_scratch_registers()` at the end of the `strdup` hook, right after the JNI
hooks are installed (branch `fix/jni-hook-registers`, 649ab5b). As a whole release build
(loader, daemon and ptracer) it keeps `<APP>` alive 6 of 6, the piece is gone from the stack,
no loader line showed up in logcat during the launches, and Duck Detector says Clean.

The same commit is on `zn-api` (1cd4f3c) and on `main` (98c8fb1, with a changelog line in
80fbb4b). The push to `main` built and published Canary 52-80fbb4b, as the owner agreed.
Only the build of the fix branch has run on the phone; the Canary and a build of `zn-api`
have not.

What is certain (the numbers are rows of the table below):

1. `<APP>` exits on purpose when the loader (`libzygisk.so`) is a release build and runs
   normally when it is a debug build. The daemon and the ptracer do not matter. (5)
2. Of the two differences between those loaders, the compiler flags do not matter. Logging
   does: a loader built with release flags and logging on runs, one built with debug flags and
   logging off dies. (6)
3. It is not the logging in the app process. A loader that writes every log line in the app
   process but none in zygote dies. (7)
4. A test loader with every zygote-side line on and a silent app process keeps `<APP>` alive,
   3 of 3. So the cause is on the zygote side, and the test loader itself breaks nothing. (14)
5. No log line is needed. The same test loader, writing none: with the argument and scratch
   registers zeroed once right after the JNI hooks `<APP>` runs 6 of 6, without the zeroing
   it dies 6 of 6. In both cases v7 held `ring;Z[Ljava/lan` when the hooks were done. (15, 16)
6. That piece is in the main stack of zygote and of a fresh app on every boot where `<APP>`
   dies (build 43 with boot switches 3, build 44 with 16, build 45 with 0) and on none where it
   runs (debug 38, build 45 with 15, build 45 with 32, the fix build). (13 to 17)
7. The fix works outside the test code: the release build of branch `fix/jni-hook-registers`
   runs `<APP>` 6 of 6. (17)

Not done:

- The Canary of `main` (52-80fbb4b) has not run on the phone. `main` has the module code of
  build 34, and there is no record of `<APP>` on any build of `main`.
- What the other detectors say is recorded under "Detectors on the fix build". Making Zygisk
  Detector, Hunter and the rest green is the next piece of work, with Zygisk Next and ReZygisk
  as the benchmark, which are clean in them. The plan is in "Where to continue".

The test phone, 2026-12-23 12:16: it runs the original debug 38 again (checksums of the
running files) and `/data/adb` holds nothing of the tests. See the end of "Where to continue"
for the files left in `/sdcard/Download`. One setting was changed at the owner's request:
BRENE's `config_hide_custom_recovery` is 1 now.

The test code is on branch `loader-variants` (tip 84a28fe), not for merging. `main` has no
test code and not the fix.

## The bug

- Device: Android 16 / arm64, KernelSU + SUSFS, HyperOS 3.
- `<APP>` is on the denylist. The loader still runs in it: the denylist
  only decides about unmounting, and every Zygisk module is loaded, called and unloaded again
  before the app starts (`run_modules_pre` in `hook.cpp` has no denylist check).
- RELEASE module builds: the app dies about 0.3 s after start.
- DEBUG module build of the same commit: the app runs normally.
- How it dies: the exception is thrown inside the app's own
  `Application.attachBaseContext` chain (three nested app frames), as `java.lang.ArithmeticException: divide by zero`, wrapped in
  `RuntimeException: Unable to instantiate application`. Process runtime 290 ms.
  This is a deliberate exit by the app's protector, not a crash in Akar code.

## Every attempt so far

All on build 38 (e297c6c, tip of branch `zn-api`) or on test loaders built from it. From
attempt 5 on: only the files named were swapped into the installed debug 38 module, a full
reboot before each test, three launches per setting, all other modules left on, and the script
checks the checksum of the running files first.

| # | Date | What was tried | Result for `<APP>` | Says |
|---|---|---|---|---|
| 1 | 12-19 | v7 snapshot of release and debug | died on both | Invalid: the script froze the app for about 2 s |
| 2 | 12-19 | v8 syscall trace, no freeze | release dies, debug runs | The split is real. Every recorded syscall result is the same on both builds |
| 3 | 12-19 | Isolated worker and app zygote | no loader in them, they start after the death | Not the cause |
| 4 | 12-23 | Release and debug with no other Zygisk module | release dies, debug runs, no Zygisk runs | Other modules and the LSPosed companion are not needed |
| 5 | 12-23 | Swap loader, daemon, ptracer between release and debug | follows the loader only | Daemon and ptracer cleared |
| 6 | 12-23 | Variant A (release flags, logging on), variant B (debug flags, logging off) | A runs, B dies | Logging decides, compiler flags do not |
| 7 | 12-23 | Build 41: all log calls kept, switched per launch in the app process: silent, all lines, child lines only, 100 ms wait | dies in all | Not the log lines, socket, fd numbers or time in the app process |
| 8 | 12-23 | Picture of zygote64 and a fresh app on a silent boot against a debug boot | same fd targets and mapping names | Nothing found |
| 9 | 12-23 | Build 42, zygote silent at boot, per launch: one zygote line where liblog closes its socket again before the fork; one zygote line right before the fork; the same plus all child lines | dies in all | A log line written by zygote later does not help |
| 10 | 12-23 | Build 43, the lines of the injection switched on at boot (25 lines written) | dies | Logging during injection alone does not help |
| 11 | 12-23 | Build 43: SIMD registers of zygote's main thread recorded at fork; cleared in zygote before the fork; cleared in the child before the loader unmaps | no text in any register; dies in all | Not text left in SIMD registers |
| 12 | 12-23 | Build 44: no log lines, 128 kB of unused stack zeroed in zygote right after the JNI hooks are installed | dies | Not stack leftovers of the JNI hook step |
| 13 | 12-23 | Text in zygote's main stack on a boot with the original debug 38, against the silent boots of rows 11 and 12 | `ring;Z[Ljava/lan` is missing on debug, `/String;` is there on both | A logging loader removes that piece: a difference an app can read |
| 14 | 12-23 | Build 45, every zygote-side and system_server line on at boot (15); app process silent, then with its lines | runs 3 of 3, then 3 of 3 | The missing control. The cause is on the zygote side |
| 15 | 12-23 | Build 45, no log lines, argument and scratch registers zeroed once right after the JNI hooks (32) | runs 6 of 6 | The cause: what the JNI hook step leaves in the registers |
| 16 | 12-23 | Build 45, no log lines and no zeroing (0): the negative control of row 15 | dies 6 of 6 | The zeroing alone decides, on the same binary |
| 17 | 12-23 | Release build of branch `fix/jni-hook-registers` (40-649ab5b), all three files, no test code | runs 6 of 6 | The fix holds as a release build |

Rows 11 and 12 were close and missed for one reason each. Row 11 looked at the registers when
zygote forks an app and cleared them there: by then the piece has long been copied into the
stack. Row 12 zeroed dead stack: the piece was still in v7 at that moment and reached the
stack afterwards.

Not tried: only the zygote lines after injection (4), only the system_server child (8), only
the lines of the JNI hook step (64) or only the others (128). Row 15 made them unnecessary.

## How an app process is made on this phone

Needed to read the tests. Seen in the logs of variant A and the test builds:

- An ordinary app start does not go through `nativeForkAndSpecialize`. Zygote forks through
  the `fork` PLT hook outside any Zygisk context, and the child then runs
  `nativeSpecializeAppProcess` (log line "pre specialize"). This is most likely AOSP's
  `forkSimpleApps` path. `dalvik.vm.usap_pool_enabled` is false.
- `nativeForkAndSpecialize` (log line "pre forkAndSpecialize", written by zygote itself) is
  used for child zygotes such as an app zygote.
- Lines a logging loader writes outside the app process, which the test builds can switch:
  - `e1`: "Zygisk library injected", the first line of `entry()`;
  - `e2`: the rest of `entry()`: "Start hooking" and the LSPlt lines (24 lines on this phone);
  - `z`: zygote after `entry()`: "strdup", one "replaced <class> <method> orig" per hooked JNI
    method, "pre forkSystemServer", and "pre forkAndSpecialize [name]" for each child zygote;
  - `s`: everything in the system_server child.
- In the app process variant A (runs) and build 41 with all child lines on (dies) wrote the
  same 45 loader and LSPlt lines. The app process is not where they differ.

## Where to continue

The owner wants every detector installed on the phone green: Duck Detector, Luna, Native
Detector, Zygisk Detector, Hunter and Chunqiu Native Check. Duck Detector and Luna are (read
on the fix build), and Native Detector is since BRENE hides `/sdcard/TWRP` (read on debug 38).
The plan for the rest, proposed on 2026-12-23. The owner asked for it to be written and has
not gone through it yet; nothing of it is done:

1. **Measure first**, without a reboot and without touching the module. Record the system
   calls of Zygisk Detector 1.7 once (the ftrace script of 2026-12-19, `akar-syscalls-v8.sh`,
   pointed at it) to see which call gives it the zygote pid, and do the same for the
   `hunter_check_ha...` child of Hunter on a release build. The older notes on branch
   `handoff` (`docs/dev/handoff.md`, "OPEN PROBLEM") take a stale `ptrace_message` for
   granted; on a 6.1 kernel every ptrace stop should reset that value, so check before
   building on it.
2. **Compare with ReZygisk** at the points the measurement names. Its ptracer seizes zygote
   with `PTRACE_O_EXITKILL | PTRACE_O_TRACESECCOMP`, goes through one syscall stop before it
   detaches, and asks for a seccomp event only when the message is stale and seccomp filters
   cannot be seen (commits 70697be, 9810eb3, d856648 there). Akar's `trace_zygote` seizes with
   `PTRACE_O_EXITKILL` only; the monitor seizes init with `PTRACE_O_TRACEFORK` and sets
   `PTRACE_O_TRACEEXEC` on the child that becomes zygote.
3. **One change per test build**, on a test branch, started by hand. Only the ptracer and the
   daemon are swapped into the installed module (`akar-swap-v11.sh`, `set DTT`).
4. **A way back before every round**, because a wrong ptracer can stop the phone from booting:
   - a guard on the phone, to be written with the first test build: a script that runs at
     post-fs-data, waits three minutes for `sys.boot_completed`, and otherwise puts the backup
     back and reboots;
   - the rescue zip, `docs/dev/rescue/akar-zygisk-rescue-v1.zip` (source: `update-binary`
     next to it), also on the phone as `/sdcard/Download/akar-zygisk-rescue-v1.zip`. Flashed
     in a custom recovery it creates the module's `disable` file and removes the test switch
     files. Dry-run on the booted phone only, never flashed in a recovery;
   - do not use adb for any of this: the owner wants the phone reached through AkarLink.
5. **Passed when**, on one release build: Zygisk Detector is green, Hunter finishes without
   stopping, Duck Detector, Luna and Native Detector stay as they are, and `<APP>` runs.
6. Then `zn-api` and `main`.

Known about the detectors that are not green:

- Zygisk Detector prints the zygote pid on debug 38 and on the fix build.
- Hunter stops itself on the fix build: after about 20 s its main process is in state T, with
  a zombie child named `hunter_check_ha...`. That is what a child that attaches to its parent
  with ptrace and dies before detaching leaves behind. On debug 38 it finishes and reports one
  high risk; which item that is was not looked up.
- Chunqiu Native Check 4.6.9 (updated from 4.6.3 on 2026-12-23, from the developer's Telegram
  channel) reports three anomalies on debug 38: bootloader unlock, abnormal boot state, and
  app list hiding is active (3). None of them names Zygisk. Not read on a release build.

Optional, one boot without any Zygisk: `akar-zstack-v2.sh`, to see what a clean phone has at
the place of the piece. `/String;` is expected there, since it is there with and without log
lines.

Left on the phone on purpose, delete when the work on this bug is closed:
`/sdcard/Download/akarzygisk-zips` (the build 45 and the fix build release zips), the rescue
zip and the result files named in "Test tools". `/data/adb` holds nothing of the tests.

Seen on the way and not looked into, because debug and release do not differ in them:

- `run_modules_pre` formats its boot-trace lines into a stack buffer in every app before
  `boot_trace` checks whether the boot is over. The lines name the loaded modules.
- The injection runs before zygote's `main` and also uses string routines. The stack listings
  show nothing of it, but they only list text of six or more characters.
- The arm, x86 and x86_64 parts of `clear_scratch_registers()` compile and have never run.

The lossless syscall trace planned on 2026-12-22 (v9 capture) is not needed for this bug any
more.

Keep USB debugging the same on both builds during launch tests: many protectors check
`adb_enabled`. It was off in every test of 2026-12-23.

## Test tools

- **Branch `loader-variants`**: build 38 plus the CI workflows of `main` plus the test code
  (`loader/src/injector/akz_test.cpp`, calls in `hook.cpp` and `entry.cpp`, `--wrap` in
  `loader/src/CMakeLists.txt`). Build it with
  `gh workflow run build.yml -R Najip/AkarZygisk --ref loader-variants`. A run started this
  way uploads the artifact `akar-zygisk-zips` and does not publish a release. The test loader
  is the release zip of the run.

  | Build | Commit | Run | What it adds |
  |---|---|---|---|
  | 40 | 95682a8 | 51211453317 | variant A (release zip), variant B (debug zip) |
  | 41 | 31757b1 | 51217825595 | log wrapper, switch read in the child |
  | 42 | 28930c5 | 51226076455 | boot switches, switch read by zygote in the fork hook |
  | 43 | 52670c5 | 51229174667 | SIMD register record and clear |
  | 44 | 0e2d802 | 51231242732 | stack scrub after the JNI hooks (`akz-k`) |
| 45 | 84a28fe | 51245534901 | registers zeroed after the JNI hooks (`akz-r`), zygote lines split (`akz-zj`, `akz-zf`), registers with text after the hooks in the proof line |

- **Branch `fix/jni-hook-registers`** (649ab5b): build 38 plus the CI workflows of `main` plus
  the fix, no test code. Built by run 51250472533 the same way; its zips are named
  `AkarZygisk-v0.1.0-40-649ab5b-*.zip`. The 40 is the commit count of that branch and has
  nothing to do with build 40 of `loader-variants`.

- **Scripts**, in `docs/dev/release-exit/scripts` and on the phone in `/sdcard/Download`.
  Each one says at its top what it changes. The newest of each kind:
  - `akar-swap-v11.sh`: `prepare <zip>` (backup of the installed module, which has to be the
    original debug 38, and unpack the test zip named), `set <L><D><P>` (each D for debug 38
    from the backup or T for the test zip, so `TDD` swaps the loader and `TTT` all three),
    `boot <0..255>`, `wait TDD "0 1"` (waits for the unlock, then tests each value), `restore`,
    `clean`. Only the test zip is needed, in `/sdcard/Download/akarzygisk-zips`. A loader
    without the test code is tested without the check, and no `debug.akz` property is set for
    it. The result file carries the build of the test loader in its name. v10 is the same
    without `TTT` and without plain loaders. v9 is the last version that can also swap the
    release 38 files; it needs the build 38 release and debug zips next to the test zip.
  - `akar-zstack-v2.sh <label>`: text in the main stack of zygote64 and of a fresh Calculator.
  - `akar-zygote-snap-v2.sh <label>`: fds, threads and mappings of zygote64 and a fresh app.
  - Older versions are kept because the results name them. v1 and v5 have known faults.
- **Results**: `docs/dev/release-exit/results-summary.txt`, the result lines of every
  `akar-swap` run. The full files are on the phone as `akar-swap-v<n>-<LDP>[-b<boot>].txt`,
  from v10 on as `akar-swap-v<n>-<LDP>-<build>-b<boot>.txt`. The stack listings are
  `akar-zstack-v2-<label>.txt` with the labels b3 (build 43), b16 (build 44), D (debug 38),
  b45-0, b45-15, b45-32 and fix40.

Things that cost time, so they do not again:

- The phone's shell does 32-bit arithmetic. Addresses from `/proc/<pid>/maps` overflow: cut
  the last three hex digits and count in pages.
- `module.prop` of the installed module is bind-mounted and cannot be replaced. The version
  label stays that of the backup; the checksums say what runs.
- `am`, `cmd` and `settings` fail with "Failed transaction" when their output goes straight
  into a file under `/data/adb`. Pipe it through `cat`.
- `pkill -f <pattern>` also kills the shell whose command line holds the pattern. Write the
  pattern so that it does not match itself.
- The phone locks itself within seconds after an unlock if the screen is switched off. The
  scripts from v6 on wait while it is locked and repeat a launch that was cut.
- `<APP>` starts itself again in the background, so a launch can be reported as "not
  started". The scripts stop it again right before each launch.
- The main log buffer holds only a few seconds on this phone. Lines from boot cannot be read
  later, which is why the test loader counts its own lines and reports them in a proof line.
- Settings does not start a new process when launched this way. Calculator does.
- After a reboot the connector answers "Bad Gateway" for a while. Check what a call did
  before repeating it.
- The call that reboots the phone itself comes back as "Bad Gateway" although the reboot
  happened. Look at the uptime about 100 s later instead of sending it again.
- The root shell of the connector has no `curl`. Termux's `curl` and `gh` run as root when
  called by their full path; `gh` then needs `GH_TOKEN` taken from Termux's own `hosts.yml`
  and a `HOME` and `GH_CONFIG_DIR` of its own, so that nothing in Termux's home changes owner.
- The phone was reset by its watchdog once (2026-12-23 11:07, kernel log: CPU 0 stalled while
  the connector's own process ran on it). It happened right when a command was sent that used
  `su <Termux user> -c ...`. Whether that was the trigger is not known; the later runs called
  the Termux tools as root instead and nothing happened.
- Two rounds of a reboot and a launch test took the battery from 21 % to 9 %. Have the phone
  on its charger.
- A detector that Hide My Applist hides accessibility from cannot be read with `ui_dump`.
  Take a screenshot; do not switch the hiding off, it changes what the detector sees.

## Working on the test phone

- The phone is the owner's daily phone and is shared with other work. Say so a few seconds
  before every reboot, wait until the boot has finished before the next step, and put the
  original module back when a round of tests ends.
- Write raw results to `/sdcard/Download` under versioned names.
- Builds run on the self-hosted runner and start only on code changes or by hand.
- Other sessions reboot the phone too, also into recovery. Before a round, ask the owner
  whether one is in the middle of something, and check the uptime before trusting a boot.

# Detail of each test

## Confirmed on build 38-e297c6c (v8, no freeze, 2026-12-19)

| Build | Plain launch | Traced launch |
|---|---|---|
| 38-e297c6c-release | dies, `am_crash` 323 ms after start | dies, `am_crash` 274 ms after start |
| 38-e297c6c-debug | still running after 5 s | still running after 5 s |

- The split is real at build 38, and tracing does not disturb the app.
- The app died on debug in the v7 run only because the v7 script froze it
  (SIGSTOP) for 1.6 to 2.1 s. Ignore that v7 death.
- Uptime is not the cause: earlier release failures happened within about
  2 minutes of boot, judging by the ascending pid order in the old logs.

## Ruled out (with evidence)

- **Isolated worker hypothesis** (uid >= 90000 gets modules, breaks the app):
  ruled out. The app-zygote carries no loader, modules or hooks on either build,
  and the worker (uid 90000/90001) only starts after the main process has died
  (release) or seconds later (debug). Patch 02 (`IS_ISOLATED_SERVICE`) is
  irrelevant to this bug.
- **Leftover memory in the app**: at first sight of the app, no loader or module
  mapping on either build. Executable mappings: 292 /system, 72 /apex,
  28 /system_ext, 18 /vendor on both. No executable mapping with private-dirty
  or anonymous pages in zygote64, the app or the app-zygote on either build.
  `libart.so` and `libandroid_runtime.so` have four mappings each, with the
  relro region file-backed again after the LSPlt restore (`mremap` back).
- **fd table, mounts, status, SELinux contexts, environment**: same on both
  builds (only per-boot ordering differs). mountinfo 172 lines identical after
  normalising loop/dm numbers, but that is root's view, not the app's.
- **Loader binary format**: `readelf -d` of debug vs release `libzygisk.so`:
  both plain RELA, same NEEDED list (liblog, libm, libdl, libc),
  INIT_ARRAYSZ 32, FINI_ARRAYSZ 24.
- **Module scripts**: identical between the zips except `DEBUG=true/false`.
  `post-fs-data.sh` line 59 (`[ "$DEBUG" = true ] && export RUST_BACKTRACE=1`)
  is dead code because `DEBUG` is not set in that file.
- **`unmount.cpp`**: the only `NDEBUG` block is logging.

## What Akar does in the child (v8 trace)

Same on both builds:

- Four module memfds (`jit-cache`, sizes 11800, 20448, 2520576, 413664) are
  loaded and all closed before specialization.
- Two companion conversations: LSPosed (write 9, read 1, write 39 in 5 calls,
  getppid, write 4, read 14) and another (write 34, read 96). Module dir check
  `openat(dfd, "packages")`, then `faccessat(<APP>)` and `".all"`, both ENOENT.
- After specialization the loader reads `/proc/self/maps` three times
  (LSPlt `hook_unloader` scan, `hook_commit`, `unhook_functions` commit), then
  4 `mremap` calls restore the PLT pages. The loader is gone before the
  protector starts.
- The logd socket on fd 3 is closed after `setresuid` and reopened in app
  context on both builds.

Differences between builds (all gone before the protector runs):

1. **fd numbering**: on debug liblog's logd socket takes fd 3 at 1.5 ms, so the
   daemon sockets use fd 6 and the module memfds land on fds 97-100, module dir
   fd 101. On release the daemon sockets use fd 3, memfds on fds 6, 97, 98, 99,
   module dir fd 100.
2. **Log writes**: about 20 extra `writev` to logd on debug (loader and LSPlt
   verbose lines under the app's pid).
3. **LSPosed companion lifetime**: on release the companion
   `zygiskd64-zygisk_lsposed` is persistent since boot; on debug it is not
   running before launch and is started per request. Debug waits about 38 ms for
   it, release about 1.5 ms. Fork to LSPosed "not in scope" took 62 ms on debug
   vs 18 ms on release in v7.
4. **Timing**: debug is 2-3x slower overall (protector code mapped at 222.9 ms
   vs 93.2 ms after fork). Partly the debug logging, partly the busier system
   (debug run was 2.4 min after boot, release 61 min).

## What the protector checks (seen in the trace)

It reads only its own process. In order (ms after fork, release | debug):

- `/sys/fs/selinux/enforce`, `prctl(PR_SET_DUMPABLE, 1)`, then reads 12 bytes
  from `/proc/self/mem` for each mapping, about 2 `mprotect` per read
  (146-155 | 413-424).
- Name of every thread (`/proc/self/task/*/comm`) (170 | not recorded).
- fd scan: `fstat`, `fgetxattr`, `getsockopt(SO_PEERSEC)` on every fd; four
  EACCES on fds 5, 6, 7, 100 on both builds (176.5 | 472.6).
- `readlinkat` on every `/proc/self/fd/N` and `/proc/self/task/<pid>/fd/N`,
  plus `/proc/self/smaps` (2.4 MB), done twice (180-212 | 480-544).
- Seen on debug only (release record was cut, see below): `process_vm_readv`
  x642 (pairs of 1 byte OK / EFAULT), `newfstatat("/sys/module/cpufreq/../akane")`,
  maps again with `getrandom` + unaligned `mincore` per mapping (3076 calls),
  all `/dev/__properties__` areas, second fd-label scan, `/proc/self/ns/net` and
  `ns/mnt`, `/proc/self/mounts` (22964 bytes), `statfs("/dev/zygisk")` = ENOENT,
  `/sys/fs/selinux/load`, `/sys/fs/selinux/status` (EACCES), and a
  create / `setxattr` (EACCES) / unlink test in its data dir.
- It never touches `/data/adb`, su paths, mountinfo or `/proc/self/status`.

Every probe result recorded on both builds matches (for example faccessat
EACCES=462 and openat ENOENT=23 on both). The fd walk sees fds 0-131 on release
and 0-128 on debug; the extra three are app/framework fds (eventfd/eventpoll
pair, ashmem), nothing from Akar.

## Conclusion after the v8 trace (2026-12-19)

Syscall results do not differ between builds. So the input that makes the
protector decide must be **content** it reads (memory bytes from
`/proc/self/mem`, maps or smaps text, thread names, fd link targets, property
areas, mounts), which a syscall trace does not show, or it lies in the last
~50 ms of the release run that the v8 trace did not record.

The two suspects named at that point were the persistent LSPosed companion (cleared by
attempts 4 and 5) and timing in the app process (cleared by attempt 7).

## Known faults in the v8 capture

- Trace buffer stayed at about 2 MB per CPU: the kernel rounds `buffer_size_kb`
  up (2048 reads back as 2051) and the read-back check did not accept that.
  Release lost 22,599 events and its main-thread record ends about 50 ms before
  the crash; debug lost 170,869 events with holes in the main thread.
- `lseek` lines were folded ignoring the return value, so the `/proc/self/mem`
  offsets are hidden; `mprotect`/`munmap`/`madvise` only counted, not listed;
  `pread64`/`lseek` offsets not printed.
- The crash record masked `java.lang.ArithmeticException` on the "Caused by"
  line (off-by-one in the redaction, `substr(c, 11)` should be 12).
- v7: the freeze was much longer than stated; its dmesg-based SELinux section
  was empty (logcat had four denials); the app-zygote's `Name:` line keeps the
  tail of the package name.

## Retest 2026-12-23

Repeated on the test phone with one Zygisk setup at a time and a reboot in between:

| Setup | `<APP>` |
|---|---|
| Release build, no other Zygisk module | dies |
| Debug build, no other Zygisk module | runs |
| No Zygisk at all | runs |

- Other Zygisk modules are not needed for the exit. That clears the persistent LSPosed
  companion as a suspect, so the companion test planned on 2026-12-22 was dropped.
- Same exception as before.
- The syscalls recorded were the same on both builds, and the app's maps showed no
  Akar mapping on either.
- What the protector reacts to is still unknown.
- The raw output of this retest was not saved, only these results.

## Swap test 2026-12-23: the release loader is the cause

Build 38 with single files swapped between the release and debug zips, a reboot before each
change, three launches each, all other modules left on. The script checks the checksum of the
running files before it launches anything.

| `libzygisk.so` | `zygiskd` | `zygisk-ptrace` | `<APP>` |
|---|---|---|---|
| release | release | release | dies 3 of 3 (and 3 of 3 in a first run) |
| debug | release | release | runs 3 of 3 |
| release | debug | debug | dies 3 of 3 |
| debug | debug | debug | runs 3 of 3, before and after the other rows |

- The result follows `libzygisk.so` alone. The daemon and the ptracer are cleared.
- On the row with the debug loader and the release daemon the app runs while the LSPosed
  companion is up since boot, which clears that suspect a second time.
- The release and debug loaders are built from the same source. They differ in logging
  (`NDEBUG` removes it) and in compiler flags (`releaseFlags` in `loader/build.gradle.kts`).
  Which of the two matters was settled next, see "Loader variants".
- "The protector runs too early on release" is weaker now: without any Zygisk nothing slows
  the start down either, and the app runs. Not tested on its own.
- Raw output on the phone: `/sdcard/Download/akar-swap-v3-<LDP>.txt` (L loader, D daemon, P ptracer; R
  release, D debug) and `akar-swap-v3.sh`. In `akar-swap-v1-DDD.txt` the third launch says
  "not started": that was a fault in the v1 script, the app was running.

## Loader variants 2026-12-23: logging is the difference

Two loaders built on branch `loader-variants` (95682a8, from build 38; not for merging). Its
`loader/src/CMakeLists.txt` adds `-UNDEBUG` to the release build and `-DNDEBUG` to the debug
build. Only the loader was swapped; daemon and ptracer were debug 38. A reboot before each.

| Loader | Compiler flags | Logging | `<APP>` |
|---|---|---|---|
| A (release zip of the branch) | release | on | runs 3 of 3 |
| B (debug zip of the branch) | debug | off | dies 3 of 3 |

- `NDEBUG` decides. The compiler flags, `-Oz` included, do not.
- The strings in the two loaders match the labels: A has the log messages, B does not.
- What `NDEBUG` changes in the loader: `include/logging.h` (LOGD/LOGV gone, the rest under
  `if (false)`), LOGD/LOGV in `remoteloader/logging.h`, one `PLOGE` in `unmount.cpp`, and
  LOGD/LOGV in LSPlt. There is no plain `assert()`, and no log argument in the injector,
  common or remoteloader code has a side effect. So the cause is what the log calls
  themselves do. The candidates inside the app process (the logd socket liblog opens, the
  fd numbers that shift with it, the time spent) were tested next and are out, see below.
- Release logging was switched off in 7d71949 (build 33) to stop crashes after build 26. The
  next commit found LTO miscompiling the loader, so the silencing may not have been needed.
- Raw output: `/sdcard/Download/akar-swap-v4-<LDP>.txt` (L is A or B) and `akar-swap-v4.sh`.

## Log switches 2026-12-23: logging in the app process is not it

Build 41-31757b1 of branch `loader-variants`: variant A plus a wrapper around every log call
of `libzygisk.so` (`loader/src/injector/akz_test.cpp`). The property `debug.akz.var` is read
at each specialization and decides what the calls do from then on. Before the first read,
that is in zygote from injection on and in system_server, the calls stay silent. Loader only,
daemon and ptracer debug 38, one boot, three launches per value.

| `debug.akz.var` | Meaning | `<APP>` |
|---|---|---|
| 0 | silent | dies 3 of 3 (and 3 of 3 again at the end) |
| 1 | all log lines | dies 3 of 3 |
| 3 | log lines in the child only | dies 3 of 3 |
| 5 | silent, 100 ms wait in the child | dies 3 of 3 |
| 2, 4 | lines before fork only; a low fd held across fork | die, but tested nothing (below) |

- With 1 and 3 the app's own pid carried dozens of loader and LSPlt lines per launch, the same
  kind debug writes, and it still died. So neither the log lines in the app process, nor the
  logd socket and fd numbers there, nor the time they take keep the app alive.
- Variant A runs and this build with everything on dies. They differ only in the log calls
  this build keeps silent: in zygote at injection (`entry()`, `hook_functions()`, LSPlt), in
  zygote when the JNI methods are replaced, and in the system_server child. That is where
  the cause has to be, unless the wrapper itself matters. Not tested yet.
- `<APP>` and other apps come up through `nativeSpecializeAppProcess` ("pre specialize"), see
  "How an app process is made" above. The switch for 2 and 4 sat in `nativeForkAndSpecialize`,
  so those two values did nothing. Build 42 moved it into the `fork` hook.
- Picture of zygote64 and of a fresh Calculator process on this boot against a boot with
  debug 38 (`akar-zygote-snap-v2-T.txt` and `-D.txt`): same fd targets (96 in zygote), same
  mapping names, no loader mapping in the app, and in the app no mapping that starts with an
  ELF, dex or zip header away from a file start. Otherwise only the linker's random gaps
  between libraries differ. One font file under `/system/fonts` shows as "(deleted)" some
  minutes after boot, on the debug boot too: not related to this bug, but visible to apps.
- Raw output: `/sdcard/Download/akar-swap-v6-TDD.txt`. `akar-swap-v5-TDD.txt` is a cut-off
  first run: the phone was locked again seconds after the unlock. v6 waits while it is locked.

## Boot switches, build 42 (28930c5), 2026-12-23

The wrapper of build 41 plus switches read once at injection. Each is an empty file in
`/data/adb/akar-zygisk`: `akz-e1` (1), `akz-e2` (2), `akz-z` (4), `akz-s` (8); the numbers add
up to the "boot" value. `debug.akz.var` is now read by zygote in its `fork` hook, the child
only inherits it: 0 child silent, 1 child writes all lines, 2 zygote writes one line right
before `fork()`, 3 is 2 and 1, 4 zygote writes one line in the `__android_log_close` hook. A
value only counts while the uptime is below `debug.akz.until`.

Boot value 0 (zygote silent from boot):

| `debug.akz.var` | `<APP>` |
|---|---|
| 0 | dies 3 of 3, three times |
| 1 | dies 3 of 3 (45 loader lines under the app's pid) |
| 4 | dies 3 of 3 (zygote wrote its line each time) |
| 2 | dies 3 of 3 (zygote wrote its line each time) |
| 3 | dies 3 of 3 |

- After 4 and 2 zygote has logged through the loader, and 0 still dies afterwards. So it is
  not a lasting state that the first log call from the loader sets up in zygote.

## Injection lines and SIMD registers, build 43 (52670c5), 2026-12-23

Boot value 3: the lines of `entry()` on, checked by the loader's own count (e1=1, e2=24).
New per-launch values: 5 zygote clears the SIMD registers right before `fork()`, 6 the child
clears them right before the loader unmaps itself. The loader also keeps q0 to q31 as they were
when zygote entered the `fork` hook and reports those that hold text.

| `debug.akz.var` | `<APP>` |
|---|---|
| 0 | dies 3 of 3, three times |
| 5 | dies 3 of 3 |
| 6 | dies 3 of 3 |

- Registers with six or more text bytes in a row at fork: none, in all five checks.
- The idea came from ReZygisk, which clears registers after its JNI hooks (commit baae3eb,
  "string leaked in NEON registers"). It does not apply here.

## Text in zygote's stack, and build 44 (0e2d802), 2026-12-23

Read with `akar-zstack-v2.sh` (main-thread stack of zygote64 and of a fresh Calculator):

- Zygote's main stack holds two pieces of a method signature of the `Zygote` class,
  `ring;Z[Ljava/lan` and `/String;`, about 0x250 bytes below the `normal` and `arm64-v8a`
  strings. They lie above the stack pointer zygote sleeps at, so inside frames that stay.
  The fresh Calculator process has the same two pieces at the same place: apps inherit them.
- Seen on the boots with build 43 (boot value 3) and build 44 (boot value 16). Not looked for
  on a debug boot or on a boot without Zygisk, so it may be ordinary Android behaviour.
- Build 44, boot switch `akz-k` (16): no log lines; right after `initialize_jni_hook()` the
  loader zeroes 128 kB of stack below its own frame. `<APP>` dies 3 of 3, twice, and the two
  pieces are still in zygote's stack. So they are not written while the JNI hooks are
  installed, or not into memory that is unused at that moment.

## The cause: a register left over from the JNI hook step, 2026-12-23

What the loader does. When zygote calls `strdup("com.android.internal.os.ZygoteInit")`, the
`strdup` hook installs the JNI hooks (`initialize_jni_hook`, `do_hook_zygote`). For each of
the three `Zygote` natives it tries every known signature with `GetMethodID` and
`GetStaticMethodID`; ART builds an exception message for each one that does not exist. The
natives are tried in the order `nativeForkAndSpecialize`, `nativeSpecializeAppProcess`,
`nativeForkSystemServer`. The last has short signatures, so a register that only long string
copies use still holds a piece of a long signature of the second when the step ends.

What was measured:

- Build 45 keeps q0 to q31 as they are when the hook step ends. Without log lines (boot
  switches 0 and 32) exactly one register holds text: `v7=[ring;Z[Ljava/lan]`. That is
  `...String;Z[Ljava/lang/String;...` of the long signatures. With the zygote lines on (15) no
  register holds text: the `replaced ...` line written after each hook goes through the same
  string routines and leaves something else in v7.
- `akar-zstack-v2.sh` lists the text in the main-thread stack of zygote and of a fresh
  Calculator process. `ring;Z[Ljava/lan` sits 0x30 below an eight-byte `/String;` and about
  0x260 below the strings `normal` and `arm64-v8a`, at the same place in both processes:

  | Boot | `ring;Z[Ljava/lan` in the stack | `<APP>` |
  |---|---|---|
  | build 43, boot switches 3 | yes | dies |
  | build 44, boot switches 16 | yes | dies |
  | build 45, boot switches 0 | yes | dies 6 of 6 |
  | debug 38 (zygote only, no app process was caught) | no | runs |
  | build 45, boot switches 15 | no | runs 3 of 3 |
  | build 45, boot switches 32 | no | runs 6 of 6 |
  | fix build 40-649ab5b | no | runs 6 of 6 |

  `/String;` is there on every one of these boots.

What is concluded, not measured:

- How v7 gets into the stack. Right after the hook, `AndroidRuntime::start` looks up
  `ZygoteInit.main` and calls `env->CallStaticVoidMethod(...)`. That function is variadic, and
  on arm64 a variadic function stores x1 to x7 and q0 to q7 in its register save area on
  entry, whatever they hold. The frame never returns: `ZygoteInit.main` runs on top of it in
  zygote and in every app. A sixteen-byte piece next to an eight-byte one, at one fixed place
  near the top of the stack, fits that save area. The eight-byte `/String;` would then be
  left from the lookup of `main` (`([Ljava/lang/String;)V`), which also runs on a phone
  without Zygisk.
- That the protector of `<APP>` looks for this piece. It was not watched doing it; reading
  its own stack needs no system call, which is why the syscall traces of 2026-12-19 showed
  nothing. The tests only show that `<APP>` dies when the piece is there and runs when it is
  not, with everything else the same (rows 15 and 16).

Why the earlier tries missed it: build 43 cleared the registers when zygote forks an app,
long after the piece was copied into the stack, and found no text in them at that time.
Build 44 zeroed unused stack right after the hook step, while the piece was still in v7.

ReZygisk fixed the same leak in its commit baae3eb ("string leaked in NEON registers") by
zeroing q0 to q7 and some scratch registers at the end of its `initialize_jni_hook`. The fix
here does the same at the end of the `strdup` hook, for every scratch register of each ABI
(`loader/src/injector/registers.cpp`).

Raw output on the phone: `akar-swap-v10-TDD-45-84a28fe-b15.txt`, `-b32.txt`, `-b0.txt`,
`akar-swap-v11-TTT-40-649ab5b-b0.txt`, and the stack listings named under "Test tools".

## Detectors on the fix build, 2026-12-23

Read on the boot with the release build 40-649ab5b (loader, daemon and ptracer), after the
launch test, each app opened once:

| Detector | Result |
|---|---|
| Duck Detector (2026.12.18 build) | Clean: 0 danger, 0 warning, 22 ready |
| Luna 1.4.4.5 | Trust Phone, 8/8 |
| Native Detector 7.7.0 | abnormal, one finding: "Detected Magisk", detail `/sdcard/TWRP` |
| Zygisk Detector 1.7 | red, "Zygisk Found", prints the zygote pid |
| Hunter 6.72 | green face while 7 items were still being checked, then "isn't responding": main process in state T, a zombie child `hunter_check_ha...`, no crash record |
| Chunqiu Native Check 4.6.3 | not readable: an update dialog that cannot be closed covers it (4.6.9 was installed later, see "Where to continue") |

Afterwards, back on debug 38:

- The owner asked for BRENE's "hide custom recovery" (`config_hide_custom_recovery`, was 0) to
  be switched on. It is on, and `/storage/emulated/0/TWRP` and `/data/recovery` were added as
  hidden paths without a reboot. Native Detector then says "The Environment is normal". Not
  read again on the fix build.
- Hunter runs to the end on debug 38: 107 items, 1 high risk, 3 not evaluated (permissions it
  was not given). Which item is the high risk was not looked up. So the stop on the fix build
  is a difference between the two builds, seen once on each.

Logcat on the fix build boot: none of the six launches showed a loader line (`zygisk-core`,
`LSPlt`) in zygote or in the app, and one look at the main and system buffers after the test
found no `zygisk-core`, `zygiskd`, `zygisk-ptrace` or `LSPlt` line. Those buffers only hold a
few seconds on this phone, so the lines of the boot itself were not checked.

## Phone access

The phone can now be reached directly through the AkarLink connector
(read, act and root shell; tested 2026-12-21), with adb planned as a fallback.
Test runs no longer need scripts copied by hand.

## Not in this repo

Build commits 48dfc83, 87fb404 and ef43aa8 are not on any branch here, so their code
could not be read. Build 38 (e297c6c) is the tip of branch `zn-api`; `main` has the module
code of build 34 (6b3c323), without the ZN runtime. There is no record of a test
of `<APP>` on a build of `main` (41-e362c5a).
