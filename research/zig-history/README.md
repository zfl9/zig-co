# Zig async/await Historical Evolution Report

> Method: fetch `zig_llvm.cpp`, `codegen.cpp`, `parser.cpp`, the langref, and release notes by
> version tag; count occurrences of `llvm.coro*` (LLVM coroutine intrinsics) and `resume_index`
> (self-hosted state machine).

## Conclusion: Zig tried both routes and chose a self-hosted state machine

| Phase | Version | Mechanism | Evidence |
|---|---|---|---|
| Introduction | **0.3.0** (2018-09) | **LLVM coro** (switched ABI) | `codegen`: `llvm.coro` = 12 occurrences, `resume_index` = 0 |
| Stabilization | **0.4.0** (2019-04) | **LLVM coro** (full C++20 protocol) | all 12 coro intrinsics used + `addCoroutinePassesToExtensionPoints` |
| **Rewrite** | **0.5.0** (2019-09) | **Self-hosted state machine** | `llvm.coro` = 0, `resume_index` = 9; release notes: "Async Functions redesigned" |
| Event-loop era | 0.6.0 (2020-04) | Self-hosted | `std/event/`: `batch`/`channel`/`future`/`group`/`loop`/`lock`... (`epoll`/`kqueue`/`io_uring`) |
| Long-term maintenance | 0.6.0–0.10.1 | Self-hosted | `resume_index` mechanism throughout; 0.10.1 sources in `src/stage1/` |
| Removal | **0.11.0** (2023-08) | — | C++ `stage1` **deleted entirely** (release notes: "the C++ implementation of Zig was deleted"); async semantics disappeared with `stage1`, no separate diff |
| Syntax-layer survival | **0.10.1–0.14.1** | Full syntax chain retained | async nodes in stage2 `lib/std/zig`: `Ast` (22–23), `AstGen` (25), `Parse` (5); `Sema` error "async has not been implemented in the self-hosted compiler yet" (0.11.0 line 2242 to 0.14.1 line 2432); behavior tests: 1,911 lines all `SkipZigTest` |
| Syntax-layer deletion | **0.15.0** (2025) | — | async reaches zero in `Ast`/`AstGen`/`Parse`/tokenizer; `Sema` error remains through 0.15.2 (:2478) |
| Cleanup | **0.16-dev** PR #24362 (2025-07-08) | — | Removed async/await keyword tokens, `@frameSize`, `Sema` error, old test files |

> Counts verified against the GitHub API in 2026-08.

## Intrinsics used by 0.4.0 (the LLVM coro era)

```
llvm.coro.alloc / begin / destroy / end / frame / free / id /
promise / resume / save / size.i / suspend        <- 12 total
```

The 12 intrinsics are exactly the switched ABI and C++20-style alloc/free/promise protocol used by
the earlier LLVM coroutine prototype work. That prototype unwittingly retraced Zig 0.4.0's path,
down to the protocol details.

### 0.4.0 frame model: opaque handle + heap allocation (evidence)

1. **Frame is not a value type**: `@Frame`/`@frame` occur 0 times in `ir.cpp` / `analyze.cpp`;
   the frame is a completely opaque handle (`entry_promise` type = frame pointer).
2. **Heap allocation by default**: async fn has hidden allocator arguments
   (`get_async_allocator_arg_index`: `err_ret_stack`, `allocator_ptr`, `err_code`, `args`...),
   and the frame is allocated via `__zig_coro_alloc_helper` (calls allocator + `coro.size`);
   **allocation failure -> store error code, return null handle** (`ir_render_coro_alloc_fail`).
3. There is also a `new_stack` custom-buffer path: take an aligned address from the end of the
   user slice to store the frame, and emit a symbolic size check `given_len >= coro.size()`
   (folded after passes); **the frontend never needs the frame-size value**.

### Key conclusion: the comptime frame-size requirement never coexisted with LLVM coro

- 0.3/0.4: opaque frame -> **no compile-time size needed** -> no sema/codegen circular dependency ->
  LLVM coro usable (the requirement did not exist; the problem was bypassed, not solved);
- 0.5.0 rewrite: introduces `@Frame`/`@frame` (value-type frame, comptime size, user-controlled layout,
  exposed awaiter fields) -> fundamentally conflicts with LLVM coro (frame layout is pass-private;
  size is unavailable at sema) -> **Zig chose to rewrite the state machine rather than use a read-back hack**.
- That is, Zig never solved the `coro.size` read-back circular dependency; it abandoned the route that produced it.

## 0.5.0 rewrite to a self-hosted mechanism (continuing through 0.10.1)

- Each async fn = one LLVM function + entry `switch (frame.resume_index)` dispatcher
- Suspend = allocate a new index, create a resume block, add a switch case, store the index, `ret void`
- Await = atomic `xchg` the frame pointer into the target frame's awaiter field (0 = suspended / all ones = done / other = panic `BadAwait`)
- Completion = set `resume_index` to all ones + tail-call cascade `resume(awaiter)`
- Frame = `{ fn_ptr, resume_index, awaiter, result slot, err_trace, locals_struct }` (built by Zig)
- Frame size = **prefix data on the function machine code**, a compile-time constant read directly by
  `gen_frame_size` -> no `coro.size` read-back problem at all

## Why LLVM coro was abandoned (inference, for route decisions)

1. **Frame layout must be frontend-controlled**: `anyframe` type erasure and `@Frame` exposing fields
   (awaiter, etc.) require a custom frame structure, while LLVM coro's frame layout is pass-private.
2. **Frame size must be comptime-known**: value-type frames require a compile-time size, and the
   LLVM route needs a read-back hack.
3. **The alloc/free protocol is a burden**: the `coro.alloc`/`promise` protocol is designed for C++20
   heap allocation and conflicts with the "frame = value, caller controls storage" semantics.
4. **Event loops need fine-grained control**: 0.6.0's suspend blocks and callback wakeups need
   semantics beyond `save` (the atomic awaiter protocol); LLVM coro's pass behavior is not controllable.

## 0.11.0 official statement (langref verbatim)

- "Async functions are being temporarily regressed and will be re-introduced."
- Roadmap item: "**The overhead of Async Functions becomes equivalent to function call overhead.**"

The roadmap target matches this project's zero-allocation, near-call-overhead goal.

## Implications for this project

1. **Strongest evidence for the route decision**: Zig walked the LLVM coro route (0.3–0.4) and then
   **actively abandoned it**, moving to a self-hosted state machine and maintaining it for more than
   four years. If coroutines are reintroduced, the self-hosted route has precedent showing it is the
   right shape.
2. **The earlier LLVM coroutine prototypes recreate the 0.4.0 route**; their value is confirming
   that the LLVM coro route is still viable (as an alternative/control) and validating the target
   semantics (zero allocation, awaiter chain, nested frames).
3. **The 0.10.1 stage1 snapshots (`research/zig-0.10.1/`) are the complete blueprint of the
   self-hosted route**: spill decisions in `stage1_ir.cpp`, frame construction in
   `stage1_analyze.cpp`, and suspend/await/resume rendering in `stage1_codegen.cpp`.
4. **Porting sources**: the 0.5.0 rewrite diff (0.4.0 to 0.5.0), the 0.10.1 stage1 final form
   (**semantic blueprint**), and the 0.14.1 syntax layer (syntax porting source with the same
   architecture, separated only by one deletion). The 0.11.0 removal diff adds no signal.
