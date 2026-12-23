// TEST BRANCH ONLY, do not merge.
//
// An app's protector makes it exit when the loader's log calls are compiled out. This build keeps
// every call and picks per fork, from the debug.akz.var property, what the calls do, so one boot
// can test each candidate reason:
//   0  silent                      what the release loader does
//   1  all lines                   what variant A does
//   2  only lines before fork()    (zygote side)
//   3  only lines in the child
//   4  silent, /dev/null held on a low fd from before fork() until modules are loaded
//   5  silent, 100 ms wait in the child
// The linker routes every __android_log_print/vprint call of libzygisk.so through here
// (--wrap in CMakeLists.txt). Log calls made at injection time, before any fork, stay silent.
#include "akz_test.hpp"

#include <android/log.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdlib.h>
#include <sys/system_properties.h>
#include <unistd.h>

extern "C" int __real___android_log_vprint(int prio, const char *tag, const char *fmt, va_list ap);

namespace {
    int mode = 0;
    bool child = false;
    bool want_proof = false;
    int held = -1;
    int held_was = -1;

    int prop_int(const char *name) {
        char value[PROP_VALUE_MAX] = {};
        return __system_property_get(name, value) > 0 ? atoi(value) : 0;
    }

    bool pass() {
        return mode == 1 || (mode == 2 && !child) || (mode == 3 && child);
    }

    void say(const char *fmt, ...) {
        va_list ap;
        va_start(ap, fmt);
        __real___android_log_vprint(ANDROID_LOG_INFO, "zygisk-akz", fmt, ap);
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
    void pick() {
        mode = prop_int("debug.akz.var");
        want_proof = prop_int("debug.akz.proof") == 1;
        child = false;
        held_was = -1;
    }

    void before_fork() {
        if (mode == 4) held = open("/dev/null", O_RDONLY);
    }

    void parent_done() {
        if (held >= 0) close(held);
        held = -1;
    }

    void enter_child() {
        child = true;
    }

    int child_done() {
        if (mode == 5) usleep(100 * 1000);
        int fd = held;
        if (fd >= 0) {
            close(fd);
            held = -1;
            held_was = fd;
        }
        return fd;
    }

    void proof() {
        if (want_proof) say("akz mode=%d held=%d", mode, held_was);
    }
}
