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
//   akz-k    no log lines, but zero the unused part of zygote's stack once the JNI hooks are
//            installed. While they are installed ART builds an exception message for every
//            method variant that does not exist, and pieces of the method signatures stay in
//            stack memory that zygote's later frames only partly overwrite, so every app
//            inherits them. A log call at that point happens to write over the same memory.
//   akz-r    no log lines, but zero the argument and scratch registers once the JNI hooks are
//            installed (after_jni_hook). The last long string routine of the hook step leaves a
//            piece of a method signature in a SIMD register. Zygote's very next variadic call,
//            CallStaticVoidMethod for ZygoteInit.main, stores q0-q7 and x1-x7 in its register
//            save area, a frame that never returns, so every app inherits that piece in its
//            main stack. The registers as they were on entry are kept for the proof line.
//   akz-zj   of the zygote lines only those of the JNI hook step ("strdup", "replaced")
//   akz-zf   of the zygote lines only the others (managed forks)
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
//   5  zygote clears the SIMD registers right before fork(), child silent
//   6  the child clears the SIMD registers right before it unmaps the loader, child silent
// 5 and 6 test one suspect: text that string routines leave in SIMD registers of zygote's main
// thread (ART builds exception messages while the JNI hooks are installed) and that every app
// inherits through fork. ReZygisk clears registers after its JNI hooks for this reason.
// The registers as they were when zygote entered fork() are kept, and the proof line of the
// child lists those that hold text.
// A value other than 0 only counts while the uptime in seconds is below debug.akz.until, so a
// forgotten or crashing setting ends by itself.
#include "akz_test.hpp"

#include <android/log.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/system_properties.h>
#include <time.h>
#include <unistd.h>

#include "logging.h"

extern "C" int __real___android_log_vprint(int prio, const char *tag, const char *fmt, va_list ap);

namespace {
    enum Phase { ENTRY_FIRST, ENTRY_REST, ZYGOTE, SERVER, CHILD };
    enum { BOOT_E1 = 1, BOOT_E2 = 2, BOOT_Z = 4, BOOT_S = 8, BOOT_K = 16, BOOT_R = 32,
           BOOT_ZJ = 64, BOOT_ZF = 128 };

    Phase phase = ENTRY_FIRST;
    int boot = 0;
    int mode = 0;
    bool want_proof = false;
    // lines that reached logd in zygote, by phase; a child inherits the counts for its proof line
    int n_e1 = 0, n_e2 = 0, n_z = 0, n_late = 0;
    // how often the registers were zeroed after the JNI hooks (akz-r)
    int n_r = 0;

    uint8_t regs_at_fork[32 * 16];
    uint8_t regs_after_hooks[32 * 16];

    // Copy q0..q31 to buf. Must run before anything else in the fork hook touches them.
    [[gnu::noinline]] void save_regs(uint8_t *buf) {
#ifdef __aarch64__
        __asm__ volatile(
            "stp q0, q1, [%0, #0]\n"    "stp q2, q3, [%0, #32]\n"
            "stp q4, q5, [%0, #64]\n"   "stp q6, q7, [%0, #96]\n"
            "stp q8, q9, [%0, #128]\n"  "stp q10, q11, [%0, #160]\n"
            "stp q12, q13, [%0, #192]\n" "stp q14, q15, [%0, #224]\n"
            "stp q16, q17, [%0, #256]\n" "stp q18, q19, [%0, #288]\n"
            "stp q20, q21, [%0, #320]\n" "stp q22, q23, [%0, #352]\n"
            "stp q24, q25, [%0, #384]\n" "stp q26, q27, [%0, #416]\n"
            "stp q28, q29, [%0, #448]\n" "stp q30, q31, [%0, #480]\n"
            : : "r"(buf) : "memory");
#else
        (void) buf;
#endif
    }

    // Zero every SIMD register a function is allowed to change: v0-v7 and v16-v31 whole, and
    // the upper halves of v8-v15 (their lower halves belong to the caller).
    [[gnu::noinline]] void clear_regs() {
#ifdef __aarch64__
        __asm__ volatile(
            "movi v0.16b, #0\n"  "movi v1.16b, #0\n"  "movi v2.16b, #0\n"  "movi v3.16b, #0\n"
            "movi v4.16b, #0\n"  "movi v5.16b, #0\n"  "movi v6.16b, #0\n"  "movi v7.16b, #0\n"
            "movi v16.16b, #0\n" "movi v17.16b, #0\n" "movi v18.16b, #0\n" "movi v19.16b, #0\n"
            "movi v20.16b, #0\n" "movi v21.16b, #0\n" "movi v22.16b, #0\n" "movi v23.16b, #0\n"
            "movi v24.16b, #0\n" "movi v25.16b, #0\n" "movi v26.16b, #0\n" "movi v27.16b, #0\n"
            "movi v28.16b, #0\n" "movi v29.16b, #0\n" "movi v30.16b, #0\n" "movi v31.16b, #0\n"
            "mov v8.d[1], xzr\n"  "mov v9.d[1], xzr\n"  "mov v10.d[1], xzr\n" "mov v11.d[1], xzr\n"
            "mov v12.d[1], xzr\n" "mov v13.d[1], xzr\n" "mov v14.d[1], xzr\n" "mov v15.d[1], xzr\n"
            : : : "v0", "v1", "v2", "v3", "v4", "v5", "v6", "v7",
                  "v16", "v17", "v18", "v19", "v20", "v21", "v22", "v23",
                  "v24", "v25", "v26", "v27", "v28", "v29", "v30", "v31");
#endif
    }

    // Zero what a variadic callee stores in its register save area (q0-q7, x1-x7) and every
    // other register a function may change (x8-x17, v16-v31). x18 is the platform register and
    // stays. Nothing of the loader may run string routines between this and the return to zygote.
    [[gnu::noinline]] void clear_arg_regs() {
#ifdef __aarch64__
        __asm__ volatile(
            "movi v0.16b, #0\n"  "movi v1.16b, #0\n"  "movi v2.16b, #0\n"  "movi v3.16b, #0\n"
            "movi v4.16b, #0\n"  "movi v5.16b, #0\n"  "movi v6.16b, #0\n"  "movi v7.16b, #0\n"
            "movi v16.16b, #0\n" "movi v17.16b, #0\n" "movi v18.16b, #0\n" "movi v19.16b, #0\n"
            "movi v20.16b, #0\n" "movi v21.16b, #0\n" "movi v22.16b, #0\n" "movi v23.16b, #0\n"
            "movi v24.16b, #0\n" "movi v25.16b, #0\n" "movi v26.16b, #0\n" "movi v27.16b, #0\n"
            "movi v28.16b, #0\n" "movi v29.16b, #0\n" "movi v30.16b, #0\n" "movi v31.16b, #0\n"
            "mov x1, xzr\n"  "mov x2, xzr\n"  "mov x3, xzr\n"  "mov x4, xzr\n"  "mov x5, xzr\n"
            "mov x6, xzr\n"  "mov x7, xzr\n"  "mov x8, xzr\n"  "mov x9, xzr\n"  "mov x10, xzr\n"
            "mov x11, xzr\n" "mov x12, xzr\n" "mov x13, xzr\n" "mov x14, xzr\n" "mov x15, xzr\n"
            "mov x16, xzr\n" "mov x17, xzr\n"
            : : : "x1", "x2", "x3", "x4", "x5", "x6", "x7", "x8", "x9", "x10", "x11", "x12", "x13",
                  "x14", "x15", "x16", "x17",
                  "v0", "v1", "v2", "v3", "v4", "v5", "v6", "v7",
                  "v16", "v17", "v18", "v19", "v20", "v21", "v22", "v23",
                  "v24", "v25", "v26", "v27", "v28", "v29", "v30", "v31");
#endif
    }

    // Zero the stack below the caller. The frame of this function is that memory.
    [[gnu::noinline]] void scrub_stack() {
        char dead[128 * 1024];
        memset(dead, 0, sizeof(dead));
        __asm__ volatile("" : : "r"(dead) : "memory");
    }

    int prop_int(const char *name) {
        char value[PROP_VALUE_MAX] = {};
        return __system_property_get(name, value) > 0 ? atoi(value) : 0;
    }

    // Is this zygote line one of the JNI hook step?
    bool jni_line(const char *fmt) {
        return fmt != nullptr && (strncmp(fmt, "strdup", 6) == 0 || strncmp(fmt, "replaced", 8) == 0);
    }

    bool pass(const char *fmt) {
        switch (phase) {
            case ENTRY_FIRST: if (boot & BOOT_E1) { n_e1++; return true; } return false;
            case ENTRY_REST:  if (boot & BOOT_E2) { n_e2++; return true; } return false;
            case ZYGOTE:
                if ((boot & BOOT_Z) || (boot & (jni_line(fmt) ? BOOT_ZJ : BOOT_ZF))) { n_z++; return true; }
                return false;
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
    return pass(fmt) ? __real___android_log_vprint(prio, tag, fmt, ap) : 0;
}

extern "C" int __wrap___android_log_print(int prio, const char *tag, const char *fmt, ...) {
    if (!pass(fmt)) return 0;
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
        if (access("/data/adb/akar-zygisk/akz-k", F_OK) == 0) boot |= BOOT_K;
        if (access("/data/adb/akar-zygisk/akz-r", F_OK) == 0) boot |= BOOT_R;
        if (access("/data/adb/akar-zygisk/akz-zj", F_OK) == 0) boot |= BOOT_ZJ;
        if (access("/data/adb/akar-zygisk/akz-zf", F_OK) == 0) boot |= BOOT_ZF;
    }

    void entry_rest() {
        if (phase == ENTRY_FIRST) phase = ENTRY_REST;
    }

    void entry_done() {
        if (phase == ENTRY_FIRST || phase == ENTRY_REST) phase = ZYGOTE;
    }

    void after_jni_hook() {
        if (phase != ZYGOTE) return;
        save_regs(regs_after_hooks);
        if (boot & BOOT_K) scrub_stack();
        // last, so that nothing of the loader runs between the zeroing and the return to zygote
        if (boot & BOOT_R) {
            n_r++;
            clear_arg_regs();
        }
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

    void at_fork() {
        if (phase != ZYGOTE) return;
        save_regs(regs_at_fork);
        pick();
        if (mode == 2 || mode == 3) {
            n_late++;
            say(ANDROID_LOG_VERBOSE, LOG_TAG, "akz line in zygote, before fork");
        }
        if (mode == 5) clear_regs();
    }

    void before_unmap() {
        if (phase == CHILD && mode == 6) clear_regs();
    }

    void enter_child() {
        phase = CHILD;
    }

    void enter_server() {
        phase = SERVER;
    }

    // registers that hold 6 or more text bytes in a row, as " v7=[sixteen bytes]"
    static int text_regs(const uint8_t *regs, char *out, size_t size) {
        size_t len = 0;
        int listed = 0;
        for (int r = 0; r < 32; r++) {
            const uint8_t *q = regs + r * 16;
            int run = 0, best = 0;
            for (int i = 0; i < 16; i++) {
                run = (q[i] >= 0x20 && q[i] < 0x7f) ? run + 1 : 0;
                if (run > best) best = run;
            }
            if (best < 6 || len + 32 > size) continue;
            len += snprintf(out + len, size - len, " v%d=[", r);
            for (int i = 0; i < 16; i++) out[len++] = (q[i] >= 0x20 && q[i] < 0x7f) ? (char) q[i] : '.';
            out[len++] = ']';
            listed++;
        }
        out[len] = 0;
        return listed;
    }

    void proof() {
        if (phase == CHILD && want_proof) {
            say(ANDROID_LOG_INFO, "zygisk-akz", "akz boot=%d e1=%d e2=%d z=%d late=%d mode=%d r=%d",
                boot, n_e1, n_e2, n_z, n_late, mode, n_r);
            char out[900];
            // zygote's main thread when it entered the fork hook
            int listed = text_regs(regs_at_fork, out, sizeof(out));
            say(ANDROID_LOG_INFO, "zygisk-akz", "akz regs with text at fork: %d%s", listed, out);
            // zygote's main thread right after the JNI hooks were installed, before any zeroing
            listed = text_regs(regs_after_hooks, out, sizeof(out));
            say(ANDROID_LOG_INFO, "zygisk-akz", "akz regs with text after hooks: %d%s", listed, out);
        }
    }
}
