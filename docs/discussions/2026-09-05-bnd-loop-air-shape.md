# Suspend-in-loop AIR shape forensics (bnd-loop-suspend-min)

> Case: `tests/bnd-loop-suspend-min.zig`; companion design record:
> `docs/sessions/2026-09-05-zpass-step1.md` 7.10.

Leaf AIR of while (i < n) : (i += 1) { _ = @yield(); } (upstream Sema 0.15.2):

    %6  = alloc(*u32)          <- main body0 top level (var i, not inside a block)
    %7  = store_safe(%6, 0)
    %9  = block(void, {
      %10 = loop(noreturn, {
        %11 = block(void, {          <- loop body block (where cond is computed)
          %13 = load(%6)
          %14 = cmp_lt(%13, %0)
          %28 = cond_br(%14, then: {
            [yield %17] ... [load/add/store i+=1] br %11   <- arm tail jumps back to the loop body block
          }, else: {
            br %9                    <- exits the loop block
          })
        })
        %29 = repeat(%10)
      })
    })
    %31 = load(%6) ... ret

Key points:
1. The cond_br then-arm tail is br %11 (jumps back to the loop body block -> cond recomputes);
   repeat sits at the loop body tail.
2. Resume enters the R segment directly (past the yield) -> runs the arm remainder (i+=1) ->
   br %11 jumps back -> cond recomputes -> the next round re-enters from the then-arm head ->
   meets the yield again (a correct fresh-round suspend). Loop semantics hold naturally;
   resume never skips a round.
3. The suspend point actually sits in the cond_br then arm (covered by the existing splice);
   the only difference is the outer loop wrapper.
4. var i is an alloc (main top level), naturally safe cross-suspend via memory (plant still
   needs to confirm whether allocs are frame-ified).
5. With deeper nesting inside the loop body (another block/if inside loop_body), the suspend
   arm ancestor chain includes loop_body.

Gate status: the shape gate at 418 suspendInLoop() (rejects when loop_depth > 0) + the same-kind
per-yield gate at 552 + the ret pre-gate at 591. Minimal admission slice: suspend arm = cond_br
then/else or block (ancestors may include loop), slot != loop_body; direct suspends in loop_body
stay rejected. return inside loop stays rejected for now (ret-loop-nyi retained).

## var (alloc) cross-suspend = frame slots (plant var frame-ification)

First genuine reject cause on the loop-suspend probe: def=%6 tag=alloc user=%22 tag=load
(plant-nested-scalar-nyi). The alloc has type *u32 (a pointer), not a scalar -> the nested-edge
classification rejects. But the root cause is an **architecture gap**:

- Each plant resume = re-entry inside the same task frame (a fresh function call with a fresh stack frame).
- If an `alloc` (var slot) is a genuine stack alloc, re-entry after resume loses the old value
  (the fresh stack is uninitialized) -> every cross-suspend var goes wrong.
- Fix (plant var frame-ification): top-level leaf allocs gain appended frame-tail slots (T); the
  prologue (entry region) synthesizes `struct_field_ptr` (a casted derived slot pointer dominating
  the whole function); the walker swaps every Ref of the alloc to the new pointer; assembly skips
  the original alloc instruction. Stores/loads persist automatically through the pointer (frame
  memory survives across resumes).
- Division of labor with spill (SSA values cross-suspend): spill stores "computed values"
  (reloaded per R); var frame-ification stores "mutable slots" (reached directly via the pointer).
- Allocs inside nested blocks stay rejected for now (top level first); allocs take no operands,
  hence no liveness burden.
