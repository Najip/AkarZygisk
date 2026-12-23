#include <cstddef>
#include "daemon.h"
#include "logging.h"
#include "zygisk.hpp"
#include "module.hpp"
#include "zn_loader.hpp"
#include "akz_test.hpp"

using namespace std;

void *self_handle = nullptr;

// Base and size of our own remote mapping, handed to us by the ptracer's remote loader
// (rl_inject_loader). The pthread_attr_setstacksize hook in hook.cpp munmaps this region to
// unload the loader from app children after specialization. See that hook for the full rationale.
void *g_self_start = nullptr;
size_t g_self_size = 0;

extern "C" [[gnu::visibility("default")]]
void entry(void* addr, size_t size) {
    akz::boot_init();
    LOGI("Zygisk library injected, version %s", ZKSU_VERSION);
    akz::entry_rest();
    g_self_start = addr;
    g_self_size = size;
    zygiskd::Init("/data/adb/akar-zygisk-tmp");

    if (!zygiskd::PingHeartbeat()) {
        LOGE("Zygisk daemon is not running");
        akz::entry_done();
        return;
    }

    // No daemon log socket in release. It used to be opened here (NDEBUG) and routed
    // all logging to the daemon, but that fd was inherited by every forked app and a
    // write to it could crash hardened/detection apps. Release builds now emit no
    // logs at all (see logging.h), so there is nothing to redirect.

    set_zygisk_settings(zygiskd::GetSettings());

    LOGI("Start hooking");
    hook_functions();

    // Load ZN (Zygisk Next) API modules that target zygote, once, here in zygote.
    // They stay resident and are inherited by forked apps. Non-zygote and HYOS
    // targets come in later milestones.
    zn::loadAllModules();
    akz::entry_done();
}
