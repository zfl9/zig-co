// [coroutine cost: C++ prototype nesting] sizeof of 1..5 nested z_call frames.
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §3.4.
#include <cstdio>
#include "z_task.hpp"

struct OneLevel { z_leaf_fields(); bool operator()(int*, z_Task*) noexcept { return true; } };
struct TwoLevels { z_fields(OneLevel c;); bool operator()(int*, z_Task*) noexcept { return true; } };
struct ThreeLevels { z_fields(TwoLevels c;); bool operator()(int*, z_Task*) noexcept { return true; } };
struct FourLevels { z_fields(ThreeLevels c;); bool operator()(int*, z_Task*) noexcept { return true; } };
struct FiveLevels { z_fields(FourLevels c;); bool operator()(int*, z_Task*) noexcept { return true; } };
int main() {
    std::printf("one=%zu two=%zu three=%zu four=%zu five=%zu\n",
        sizeof(OneLevel), sizeof(TwoLevels), sizeof(ThreeLevels), sizeof(FourLevels), sizeof(FiveLevels));
    return 0;
}
