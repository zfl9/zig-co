// [coroutine cost: C++ prototype] sizeof of the ~/ztask task base, a leaf, and a root
// with a 16-byte body. Build: see the suite README (needs the ztask headers).
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §3.5.
#include <cstdio>
#include <cstddef>
#include "z_task.hpp"

struct Leaf {
    z_leaf_fields();
    char pad[16];
    bool operator()(int *_r, z_Task *_t) noexcept { return true; }
};

struct Root : z_Task {
    z_fields(Leaf leaf;);
    z_root_deinit(Root);
    char body[16];
    bool operator()(int *_r, z_Task *_t) noexcept { return true; }
};
void Root::deinit() noexcept {}

int main() {
    std::printf("z_Task=%zu z_Waiter=%zu z_Timer=%zu Leaf=%zu Root=%zu\n",
        sizeof(z_Task), sizeof(z_Waiter), sizeof(z_Timer), sizeof(Leaf), sizeof(Root));
    return 0;
}
