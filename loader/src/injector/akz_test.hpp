// TEST BRANCH ONLY, do not merge. See akz_test.cpp.
#pragma once

namespace akz {
    void pick();         // zygote, at the start of each fork: read debug.akz.var
    void before_fork();  // mode 4: take a low fd
    void parent_done();  // mode 4: give it back in zygote
    void enter_child();  // from here on, log calls count as child-side
    int child_done();    // mode 5: wait; mode 4: close the held fd and return it, else -1
    void proof();        // one line after specialization, only when debug.akz.proof is 1
}
