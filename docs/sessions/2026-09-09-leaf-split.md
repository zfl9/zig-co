# lowerLeaf session-ization design (Y-split pattern, Step A pending)

> Status: design only (surveyed 2026-09-09 night). Implementation starts fresh.
> lowerLeaf: lines 1237-2494 (1258), 32 top-level vars (+26 defers), 37 consts.

## Inventory

- Scalar vars (assign-once, read-later; ctx-owned candidates): task_arg,
  frame_arg, result_arg.
- Storage vars (defer deinit; STAY in lowerLeaf frame, ctx borrows pointers,
  PlantCtx borrow-only contract): user_args, spill_edges, void_users,
  spill_defs, spill_ty_of, spill_slot_of, yield_defs, orig_body, survey(?),
  pos_of, yields, alloc_defs, resume_id_of, z_merge_userset, frame_types,
  frame_values, alloc_slot_of, lw, param_loads, result_ptr_ref,
  result_ptr_insts, dispatch_ids, z_store_mat, z_load_of, z_merge_ld, z_r_ld,
  znest, z_main, alloc_ptr_of.
- Entry consts (ctx-owned copies): r_ty, task_ty_opt, func, z_exit_id,
  z_done_id, zpoint_n (+ pt/func_index/sema pass-through).
- Product consts (stage outputs consumed downstream; ctx-owned): frame_ref,
  actor block (9 refs), prologue products (5), dispatch products (5), tail
  products (5).
- Views (main_body/tags/gate_tags/py_tags): NEVER stored in ctx (Part 2 law:
  appends may reallocate; views rebuild per call via airViewOf(sema)).

## Stage partition (phase comments already delimit)

- S1 survey (~1237-1610): user_ret/task_ty lookup, args/spill/yield/alloc
  collection, narrow gate, R-map.
- S2 frame (~1610-1980): frame_types/values/slots, lw, prologue synthesis.
- S3 assembly (~1980-2280): nested edges, resume, dispatch, result delivery.
- S4 tail (~2280-2494): z_main, entry/done labels, setMainBody.

## Step plan (mirrors Y-split A-D)

- Step A: LeafCtx struct (pass-through 3 + entry consts + ids + scalar vars +
  storage pointers + product slots) + threading + rewire; dual-green.
- Step B: cut S1 survey; Step C: cut S2 frame; Step D: cut S3+S4.
- Each step: ast + build + singles + dual matrix + commit, same as Y-split.

## Risks

- View staleness (views must not cross appends; stage boundaries re-derive).
- Defer ownership (storage never moves into ctx; borrow-only).
- Undefined scalars (task/frame/result_arg start undefined; ctx init needs
  explicit undefined + assign-before-read discipline, same as PlantCtx).
- z_cont_id-class misjudgment (Step A reviewed use-sites to decide
  declared-vs-used; do the same for every LeafCtx candidate).
