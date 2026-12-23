// TEST BRANCH ONLY, do not merge. See akz_test.cpp.
#pragma once

namespace akz {
    void boot_init();      // entry(), before the first log call: read the boot switches
    void entry_rest();     // entry(), after the first log call
    void entry_done();     // entry() is about to return
    void at_log_close();   // zygote, in the __android_log_close hook
    void pick();           // zygote, before a fork: read debug.akz.var
    void before_fork();    // zygote, right before fork()
    void enter_child();    // app child: log calls now follow the mode picked in zygote
    void enter_server();   // system_server child
    void proof();          // child, after specialization: one line, only if debug.akz.proof is 1
}
