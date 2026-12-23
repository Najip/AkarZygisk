# Denylisted app exits on release builds only

Written 2026-12-22. Covers the investigation of 2026-12-19 (v7 snapshot and v8
syscall trace, both on build 38-e297c6c). Nothing here says
which app is affected or what kind of app it is. It is `<APP>` everywhere,
including in any later notes, logs or commits. The real name is kept only on the
test phone, in `/sdcard/Download/appname.txt`: read `<APP>` from there.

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

## Conclusion so far

Syscall results do not differ between builds. So the input that makes the
protector decide must be **content** it reads (memory bytes from
`/proc/self/mem`, maps or smaps text, thread names, fd link targets, property
areas, mounts), which a syscall trace does not show, or it lies in the last
~50 ms of the release run that the v8 trace did not record.

Leading suspects to test, none confirmed:

- The persistent LSPosed companion on release vs fresh one on debug.
- Timing: the protector runs much earlier on release; something it checks may
  not be settled yet at that moment.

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

- Other Zygisk modules are not needed for the exit. That clears the first suspect
  above (the persistent LSPosed companion), so next step 2 below can be skipped.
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
- Raw output: `/sdcard/Download/akar-swap-v3-<LDP>.txt` (L loader, D daemon, P ptracer; R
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
  The phone is back on the original debug 38, checked by checksum of the running files.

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
- `<APP>` and other apps come up through `nativeSpecializeAppProcess` ("pre specialize"): the
  process was forked by zygote earlier, although `dalvik.vm.usap_pool_enabled` is false. The
  switch for 2 and 4 sits in `nativeForkAndSpecialize`, so those two values did nothing.
- Picture of zygote64 and of a fresh Calculator process on this boot against a boot with
  debug 38 (`akar-zygote-snap-v2-T.txt` and `-D.txt`): same fd targets (96 in zygote), same
  mapping names (one font file shows as deleted on the test boot), no loader mapping in the
  app, and in the app no mapping that starts with an ELF, dex or zip header away from a file
  start. Otherwise only the linker's random gaps between libraries differ.
- Raw output: `/sdcard/Download/akar-swap-v6-TDD.txt`. `akar-swap-v5-TDD.txt` is a cut-off
  first run: the phone was locked again seconds after the unlock. v6 waits while it is locked.

## Next steps

Do this first, then step 1 only if it is still needed. Steps 2 and 3 are done.

- **Boot switches**: the same wrapper with a second switch read at injection (a `persist.`
  property), one bit each for: log lines in zygote during `entry()`, in zygote afterwards,
  in the system_server child. First boot with all three on and `debug.akz.var` 0. If the app
  runs, logging before the app process exists is the cause: then turn the bits off one by one
  (a reboot each). If it still dies, repeat variant A to see whether the wrapper is the reason.

1. **v9 capture** (versioned script, output in `/sdcard/Download`):
   - lossless trace: accept the rounded buffer size, bigger buffer, narrow
     `set_event_pid` to the app's own threads once its pid is known, filter
     noisy syscalls at the source;
   - print `lseek`/`pread64` offsets and list `mprotect` after the protector's
     code is mapped;
   - unfrozen captures at first sight and about 80 ms later of the app's full
     maps, full smaps, thread names and fd link targets, then diff the content
     between builds.
2. **Zero-build test on release**: kill the persistent
   `zygiskd64-zygisk_lsposed` before launch so the daemon spawns a fresh one on
   request, like on debug. `RequestCompanionSocket` in `zygiskd.rs` already
   detects a dead companion ("Poll companion ... crashed", `companion.take()`)
   and calls `spawn_companion`. If the app then survives on release, the
   companion lifetime is the trigger.
3. **Swap test**: put the debug `zygiskd64` into the release zip (and the other
   way round) to split daemon from loader. Not done yet.
4. Keep USB debugging the same on both builds during launch tests: many
   protectors check `adb_enabled`.

## Phone access

The phone can now be reached directly through the AkarLink connector
(read, act and root shell; tested 2026-12-21), with adb planned as a fallback.
Test runs no longer need scripts copied by hand.

## Not in this repo

Build commits 48dfc83, 87fb404 and ef43aa8 are not on any branch here, so their code
could not be read. Build 38 (e297c6c) is the tip of branch `zn-api`; `main` has the module
code of build 34 (6b3c323), without the ZN runtime. There is no record of a test
of `<APP>` on a build of `main` (41-e362c5a).
