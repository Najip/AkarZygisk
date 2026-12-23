#pragma once

// Zero the registers the JNI hook step leaves text in.
//
// The hook step looks the Zygote natives up by name and signature, and ART builds an exception
// message for every variant that does not exist. The string routines behind that leave pieces
// of the signatures in the SIMD registers: on arm64, v7 was seen holding "ring;Z[Ljava/lan"
// right after the hooks were installed. Zygote's next variadic call, CallStaticVoidMethod for
// ZygoteInit.main, stores q0-q7 and x1-x7 in its register save area. That frame never returns,
// so the piece stays in the main stack of zygote and of every app forked from it, where an app
// that looks for it can tell that the natives were hooked. A loader that logs after each hook
// overwrites the registers by accident, which is why only release builds were caught.
//
// Zeroes every register a function may change except the return register: on arm64 x1-x17,
// v0-v7 and v16-v31 (x18 is the platform register; the lower halves of v8-v15 belong to the
// caller). The other ABIs get the same treatment for their own scratch registers.
//
// Call it last, right before returning to zygote's own code: any string routine of the loader
// that runs after it fills the registers again.
void clear_scratch_registers();
