# Denylisted app exits on release builds only

Started 2026-12-22, rewritten 2026-12-23 after a day of tests that did not find the cause.

Rules for everything written about this bug, in this file, in logs, scripts and commits:

- The app is `<APP>` and nothing else. Never write its name or label, what kind of app it is,
  its uid, its version, the names of its screens or classes, or line numbers of its frames.
- The real package name is kept only on the test phone, in `/sdcard/Download/appname.txt`.
  Scripts read it from there at run time and replace it in what they write.
- The raw output files of the tests stay on the phone. They contain start and crash events of
  `<APP>` with its uid, and one line with its version. Do not copy them, or lines from them,
  into a repo. `docs/dev/release-exit/results-summary.txt` holds the result lines only.

## State on 2026-12-23: not fixed, cause not found

What is certain:

1. `<APP>` exits on purpose when the loader (`libzygisk.so`) is a release build and runs
   normally when it is a debug build. The daemon and the ptracer do not matter.
2. Of the two differences between those loaders, the compiler flags do not matter. Logging
   does: a loader built with release flags and logging on runs, one built with debug flags and
   logging off dies.
3. It is not the logging in the app process. A loader that writes every log line in the app
   process but none in zygote dies. So what matters happens in zygote64, or in the
   system_server child, before the app process exists.
4. In zygote it is not a log line written later: neither one written right before the fork
   nor the lines written while the loader is injected keep the app alive.

What is not known: which log lines matter (the ones zygote writes after injection, the ones in
the system_server child, or a combination), and what they change that the app can see.

The test phone is back on the original debug build 38 (checked by checksum of the running
files, 2026-12-23 10:07). Nothing of the tests is left in `/data/adb`. The test code is on
branch `loader-variants` (tip 0e2d802), not for merging. `main` has no test code.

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

Not tried yet, and the reason the cause is still open:

- All zygote-side lines on at boot with a silent app process (boot switches 15). This is the
  control that shows the test loader can keep `<APP>` alive at all. Without it, "the wrapper
  itself breaks something" is not excluded.
- Only the lines zygote writes after injection (switch 4), only the system_server child
  (switch 8).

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

In this order. Steps 1 and 2 need no new build.

1. **Stack text on a debug boot** (no reboot if the phone runs debug 38): run
   `sh akar-zstack-v2.sh D` and look for `ring;Z[Ljava/lan`. If it is there too, drop the
   stack idea. If it is missing, find what writes it and when: that would be a difference
   between a logging and a silent loader that apps can read.
2. **The missing control**: install the loader of build 44 (`set TDD`), `boot 15`, reboot,
   `wait TDD "0 1"`. Expected: `<APP>` runs with value 0.
   - If it dies, the test loader differs from variant A in more than output. Rebuild
     variant A (95682a8), test it again, then compare the two builds.
   - If it runs, go on with `boot 4` and `boot 8` (a reboot each) to see whether zygote or
     the system_server child matters.
3. **Inside the phase that matters**: add switches to `akz_test.cpp`. For zygote: the lines of
   the JNI hook step ("strdup", "replaced") apart from "pre forkSystemServer" and
   "pre forkAndSpecialize".
4. **Find what those lines change.** Ideas, none tested:
   - Timing: the lines slow zygote's main thread by a few milliseconds while other ART
     threads run. Replace the lines by a wait of the same length.
   - The page of the ART methods the JNI hooks write to. ReZygisk treats that as a detection
     point (commit e7a66f5, "dirtying ART method pages"). It is the same on release and debug
     here, so it cannot explain the split alone.
   - A stale `ptrace_message` from the injection, which ReZygisk clears. Branches
     `ptrace-scrub-retry` and `fix/ptrace-scrub-revert` hold earlier work on it. Same on both
     builds here, same caveat.
5. **See what the protector reads** instead of guessing: the v9 capture below.
6. A way to ship without knowing the cause, only if step 2 shows `<APP>` running: a release
   loader that keeps its log lines in zygote and system_server and stays silent in app
   processes. Apps cannot read those lines. This would be a workaround, not a fix.

v9 capture, still open from 2026-12-22 (versioned script, output in `/sdcard/Download`):

- lossless trace: accept the rounded buffer size, bigger buffer, narrow `set_event_pid` to
  the app's own threads once its pid is known, filter noisy syscalls at the source;
- print `lseek`/`pread64` offsets and list `mprotect` after the protector's code is mapped;
- unfrozen captures at first sight and about 80 ms later of the app's full maps, full smaps,
  thread names and fd link targets, then diff the content between builds.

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

- **Scripts**, in `docs/dev/release-exit/scripts` and on the phone in `/sdcard/Download`.
  Each one says at its top what it changes. The newest of each kind:
  - `akar-swap-v9.sh`: `prepare` (backup of the installed module, unpack the zips),
    `set <L><D><P>` (R release 38, D debug 38, T test loader), `boot <0..31>`,
    `wait TDD "0 1"` (waits for the unlock, then tests each value), `restore`, `clean`.
    It expects the build 38 release and debug zips and the test zip in the folder named in
    its `Z=` line, and the zip name of the test build in `prepare`. In the copies here that
    folder is written as `/sdcard/Download/akarzygisk-zips`. The zips of the test builds were
    deleted from the phone after the tests.
  - `akar-zstack-v2.sh <label>`: text in the main stack of zygote64 and of a fresh Calculator.
  - `akar-zygote-snap-v2.sh <label>`: fds, threads and mappings of zygote64 and a fresh app.
  - Older versions are kept because the results name them. v1 and v5 have known faults.
- **Results**: `docs/dev/release-exit/results-summary.txt`, the result lines of every
  `akar-swap` run. The full files are on the phone as `akar-swap-v<n>-<LDP>[-b<boot>].txt`.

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

## Working on the test phone

- The phone is the owner's daily phone and is shared with other work. Say so a few seconds
  before every reboot, wait until the boot has finished before the next step, and put the
  original module back when a round of tests ends.
- Write raw results to `/sdcard/Download` under versioned names.
- Builds run on the self-hosted runner and start only on code changes or by hand.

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

## Phone access

The phone can now be reached directly through the AkarLink connector
(read, act and root shell; tested 2026-12-21), with adb planned as a fallback.
Test runs no longer need scripts copied by hand.

## Not in this repo

Build commits 48dfc83, 87fb404 and ef43aa8 are not on any branch here, so their code
could not be read. Build 38 (e297c6c) is the tip of branch `zn-api`; `main` has the module
code of build 34 (6b3c323), without the ZN runtime. There is no record of a test
of `<APP>` on a build of `main` (41-e362c5a).
