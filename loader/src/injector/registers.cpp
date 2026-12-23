#include "registers.hpp"

// See registers.hpp for why. Only the arm64 part has been tested on a device.
[[gnu::noinline]] void clear_scratch_registers() {
#if defined(__aarch64__)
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
#elif defined(__arm__)
    // r1-r3 and ip are scratch; q0-q3 and q8-q15 are the NEON registers a callee may change
    __asm__ volatile(
        "mov r1, #0\n" "mov r2, #0\n" "mov r3, #0\n" "mov ip, #0\n"
        "veor q0, q0, q0\n"    "veor q1, q1, q1\n"    "veor q2, q2, q2\n"    "veor q3, q3, q3\n"
        "veor q8, q8, q8\n"    "veor q9, q9, q9\n"    "veor q10, q10, q10\n" "veor q11, q11, q11\n"
        "veor q12, q12, q12\n" "veor q13, q13, q13\n" "veor q14, q14, q14\n" "veor q15, q15, q15\n"
        : : : "r1", "r2", "r3", "ip",
              "q0", "q1", "q2", "q3", "q8", "q9", "q10", "q11", "q12", "q13", "q14", "q15");
#elif defined(__x86_64__)
    __asm__ volatile(
        "xor %%ecx, %%ecx\n" "xor %%edx, %%edx\n" "xor %%esi, %%esi\n" "xor %%edi, %%edi\n"
        "xor %%r8d, %%r8d\n" "xor %%r9d, %%r9d\n" "xor %%r10d, %%r10d\n" "xor %%r11d, %%r11d\n"
        "pxor %%xmm0, %%xmm0\n"   "pxor %%xmm1, %%xmm1\n"   "pxor %%xmm2, %%xmm2\n"   "pxor %%xmm3, %%xmm3\n"
        "pxor %%xmm4, %%xmm4\n"   "pxor %%xmm5, %%xmm5\n"   "pxor %%xmm6, %%xmm6\n"   "pxor %%xmm7, %%xmm7\n"
        "pxor %%xmm8, %%xmm8\n"   "pxor %%xmm9, %%xmm9\n"   "pxor %%xmm10, %%xmm10\n" "pxor %%xmm11, %%xmm11\n"
        "pxor %%xmm12, %%xmm12\n" "pxor %%xmm13, %%xmm13\n" "pxor %%xmm14, %%xmm14\n" "pxor %%xmm15, %%xmm15\n"
        : : : "rcx", "rdx", "rsi", "rdi", "r8", "r9", "r10", "r11", "cc",
              "xmm0", "xmm1", "xmm2", "xmm3", "xmm4", "xmm5", "xmm6", "xmm7",
              "xmm8", "xmm9", "xmm10", "xmm11", "xmm12", "xmm13", "xmm14", "xmm15");
#elif defined(__i386__)
    __asm__ volatile(
        "xor %%ecx, %%ecx\n" "xor %%edx, %%edx\n"
        "pxor %%xmm0, %%xmm0\n" "pxor %%xmm1, %%xmm1\n" "pxor %%xmm2, %%xmm2\n" "pxor %%xmm3, %%xmm3\n"
        "pxor %%xmm4, %%xmm4\n" "pxor %%xmm5, %%xmm5\n" "pxor %%xmm6, %%xmm6\n" "pxor %%xmm7, %%xmm7\n"
        : : : "ecx", "edx", "cc",
              "xmm0", "xmm1", "xmm2", "xmm3", "xmm4", "xmm5", "xmm6", "xmm7");
#endif
}
