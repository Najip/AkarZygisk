// TEST BRANCH ONLY, do not merge.
//
// An app's protector makes it exit when the loader's log calls are compiled out, and build
// 41-31757b1 showed that log lines written in the app process do not prevent it. This build
// keeps every log call and decides at run time which ones reach logd, to find the ones that
// matter. The linker routes every __android_log_print/vprint call of libzygisk.so through here
// (--wrap in CMakeLists.txt).
//
// Boot switches, read once at injection. Each is an empty file in /data/adb/akar-zygisk:
//   akz-e1   the first log line of entry()
//   akz-e2   the rest of entry(): hooking, LSPlt
//   akz-z    zygote after entry(): JNI hooks, managed forks
//   akz-s    the system_server child
// Files, not properties: an existence check leaves nothing behind in zygote.
//
// Launch switch, the debug.akz.var property, read in zygote before each fork. The child only
// inherits the value and reads nothing itself:
//   0  child silent
//   1  child writes all lines
//   2  zygote writes one line right before fork(), child silent
//   3  2 and 1 together
//   4  zygote writes one line in the __android_log_close hook (liblog closes its socket again
//      before the fork), child silent
// A value other than 0 only counts while the uptime in seconds is below debug.akz.until, so a
// forgotten or crashing setting ends by itself.
#include "akz_test.hpp"

#include <android/log.h>
#include <stdarg.h>
#include <stdlib.h>
#include <sys/system_properties.h>
#include <time.h>
#include <unistd.h>

#include "logging.h"

extern "C" int __real___android_log_vprint(int prio, const char *tag, const char *fmt, va_list ap);

namespace {
    enum Phase { ENTRY_FIRST, ENTRY_REST, ZYGOTE, SERVER, CHILD };
    enum { BOOT_E1 = 1, BOOT_E2 = 2, BOOT_Z = 4, BOOT_S = 8 };

    Phase phase = ENTRY_FIRST;
    int boot = 0;
    int mode = 0;
    bool want_proof = false;
    // lines that reached logd in zygote, by phase; a child inherits the counts for its proof line
    int n_e1 = 0, n_e2 = 0, n_z = 0, n_late = 0;

    int prop_int(const char *name) {
        char value[PROP_VALUE_MAX] = {};
        return __system_property_get(name, value) > 0 ? atoi(value) : 0;
    }

    bool pass() {
        switch (phase) {
            case ENTRY_FIRST: if (boot & BOOT_E1) { n_e1++; return true; } return false;
            case ENTRY_REST:  if (boot & BOOT_E2) { n_e2++; return true; } return false;
            case ZYGOTE:      if (boot & BOOT_Z) { n_z++; return true; } return false;
            case SERVER:      return boot & BOOT_S;
            case CHILD:       return mode == 1 || mode == 3;
        }
        return false;
    }

    void say(int prio, const char *tag, const char *fmt, ...) {
        va_list ap;
        va_start(ap, fmt);
        __real___android_log_vprint(prio, tag, fmt, ap);
        va_end(ap);
    }
}

extern "C" int __wrap___android_log_vprint(int prio, const char *tag, const char *fmt, va_list ap) {
    return pass() ? __real___android_log_vprint(prio, tag, fmt, ap) : 0;
}

extern "C" int __wrap___android_log_print(int prio, const char *tag, const char *fmt, ...) {
    if (!pass()) return 0;
    va_list ap;
    va_start(ap, fmt);
    int res = __real___android_log_vprint(prio, tag, fmt, ap);
    va_end(ap);
    return res;
}

namespace akz {
    void boot_init() {
        if (access("/data/adb/akar-zygisk/akz-e1", F_OK) == 0) boot |= BOOT_E1;
        if (access("/data/adb/akar-zygisk/akz-e2", F_OK) == 0) boot |= BOOT_E2;
        if (access("/data/adb/akar-zygisk/akz-z", F_OK) == 0) boot |= BOOT_Z;
        if (access("/data/adb/akar-zygisk/akz-s", F_OK) == 0) boot |= BOOT_S;
    }

    void entry_rest() {
        if (phase == ENTRY_FIRST) phase = ENTRY_REST;
    }

    void entry_done() {
        if (phase == ENTRY_FIRST || phase == ENTRY_REST) phase = ZYGOTE;
    }

    void pick() {
        if (phase != ZYGOTE) return;
        mode = prop_int("debug.akz.var");
        want_proof = prop_int("debug.akz.proof") == 1;
        if (mode != 0) {
            timespec now = {};
            clock_gettime(CLOCK_BOOTTIME, &now);
            if (now.tv_sec >= prop_int("debug.akz.until")) mode = 0;
        }
    }

    void at_log_close() {
        if (phase != ZYGOTE) return;
        pick();
        if (mode == 4) {
            n_late++;
            say(ANDROID_LOG_VERBOSE, LOG_TAG, "akz line in zygote, at log close");
        }
    }

    void before_fork() {
        if (phase != ZYGOTE) return;
        if (mode == 2 || mode == 3) {
            n_late++;
            say(ANDROID_LOG_VERBOSE, LOG_TAG, "akz line in zygote, before fork");
        }
    }

    void enter_child() {
        phase = CHILD;
    }

    void enter_server() {
        phase = SERVER;
    }

    void proof() {
        if (phase == CHILD && want_proof) {
            say(ANDROID_LOG_INFO, "zygisk-akz", "akz boot=%d e1=%d e2=%d z=%d late=%d mode=%d",
                boot, n_e1, n_e2, n_z, n_late, mode);
        }
    }
}
