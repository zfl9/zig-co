# work

Inventory of the `work/` tree. Cross-cutting layout, cache, logging, script and naming contracts
live in the documents indexed by `docs/README.md`; each tool's docstring owns its exact criterion
and options.

| directory | what it holds |
|---|---|
| `gates/` | one file per gate `gates.sh` runs, plus its allowlists and the fixtures under `testdata/` |
| `gates-tests/` | case registry, fixtures and runner for the gate tests run by `gates-tests.sh` |
| `lib/` | shared helpers sourced or imported by tools, never run directly |
| `source-ast/` | the Zig source-index bridge, its client, fixtures and test runner |
| `instruments/` | read-only measurement tools |
| `work/` root | entry points and hand-run tools |

## Entries

`build.sh` builds stage3, `gates.sh` runs structural gates, and `run.sh` is the shared matrix
engine. The `run-<suite>.sh` scripts name their suite and take `[-jN] [keyword...]`. A matrix run
keeps its transcript and per-case evidence under `work/log/run-<suite>-<stamp>/`; instruments and
one-off scratch output go under `work/tmp/`.

| entry | role |
|---|---|
| `build.sh` | build `build/stage3/bin/zig`: auto, `--full` (CMake) or `--incremental`; runs `gates.sh --preflight` before compiling when a suitable stage3 exists |
| `gates.sh` | run the gates (`--list`, `--only`, `--quick`, `--preflight`, `-jN`); summary verdict is `pass/red/skip` |
| `gates-tests.sh` | run the gate tests (`--only`, `--list`, `--check-names`); summary verdict is `pass/fail/skip` |
| `run-tests.sh` | run `tests/` forward matrix; generates batch roots and plan first |
| `run-reject.sh` | run `tests-reject/` reverse matrix |
| `run-probe.sh` | run `tests-probe/*.zig` probe matrix |
| `run-bug.sh` | run `tests-bug/` expected-crash matrix |
| `run-shape.sh` | generate and run the shape matrix through `shape-matrix.py` |
| `run-unit.sh` | run `zig build test-unit` through the shared run directory, lock, cache and prune layout |
| `run-cross-targets.sh` | cross-compile capability matrix over `tests-probe/cross-targets/`; options in the script header; needs qemu, Node, `flock`, `file` |
| `run-coroutine-cost.sh` | per-task memory and per-resume probe over `tests-probe/coroutine-cost/`; prints the table to stdout and keeps throwaway binaries under `work/tmp/` |
| `probe-zfn-debug.sh` | gdb end-to-end probe for the zfn debug corpus; skips when gdb is absent |
| `fetch-upstream-baseline.sh` | maintain `.git-upstream` at the pinned upstream tag and print divergence totals |
| `rename-identifiers.py` | word-boundary identifier rename with per-file round-trip proof and `--verify-sweep` |
| `extract-declarations.py` | byte-exact declaration moves from a TSV manifest; dry-run by default, `--apply` writes |
| `zig-tidy.py` | layout normalizer, literal-style rewrite, declaration ordering, and dead-declaration / literal checks |
| `audit-pub-visibility.py` | report and optionally remove surplus `pub` declarations; backs the `pub-visibility` gate |
| `gen-case-batches.py` | generate batch roots and the case plan for `run-tests.sh`; also supports `--check`, `--plan`, `--no-batch`, `--gc` |
| `shape-matrix.py` | shape-matrix driver: `gen`, `run`, `report`, `metrics`, `list` |
| `gen-perf-probe.py` | generate depth or suspend-point perf probes under `tests-probe/` |

## Gates

Each gate prints its own verdict and reason. `gates.sh` runs them in parallel, logs each gate under
`work/log/run-gates-<stamp>/`, and reports one summary. The three transcript readers (`annot`,
`dup`, `z-unlowered`) need `work/log/run-reject`; without it they are skipped and the runner exits
2. The `--quick` and `--preflight` profiles are feedback subsets; the default full run is the
acceptance verdict.

| gate | tool | checks |
|---|---|---|
| `format` | `check-format.sh` | fork formatter accepts compiler sources, build script and source bridge |
| `ast` | `check-ast.sh` | compiler sources and build script parse |
| `annot` | `check-reject-annotations.py` | every `// error:` and `// note:` matches the case's actual diagnostic; stale transcript cases fail |
| `dup` | `check-duplicate-diagnostics.py` | no reject log repeats the same error line |
| `z-unlowered` | `check-z-unlowered.sh` | no unlowered z instruction reaches the backend |
| `guard` | `check-guard-coverage.py` | every user-facing guard is pinned by a reject case or an allowlist entry with a checked pin |
| `zon` | `check-zon-z-keywords.sh` | ZON rejects z keywords with diagnostics, no panic |
| `layout` | `check-repo-layout.py` | upstream entries match their baseline copies |
| `work-tree` | `check-work-tree-hygiene.sh` | `work/log`, `work/tmp`, `work/cache` and source hygiene match their contracts and budgets |
| `case-batches` | `check-case-batches.py` | batch plan covers every case once; no generated root is tracked |
| `cache-isolation` | `check-cache-isolation.sh` | compiles use project caches and never write the host cache |
| `cache-lock` | `check-cache-lock.sh` | per-group flock refuses, releases, and lets nested owners reuse parent groups only |
| `ir-verifier` | `check-ir-verifier.py` | LLVM assertions stay on and both `VerifierPass` sites remain active |
| `build-config` | `check-build-config.sh` | build-system options, stage3 arguments and CMake option pairing stay aligned |
| `build-summary` | `check-build-summary-default.sh` | `zig build` default summary and help text stay as documented |
| `main-module-context` | `check-main-module-context.sh` | `ZContext` comes from `main_mod`; reserved import-name behavior matches the contract |
| `unused-decls` | `zig-tidy.py --unused-decls` | no unreachable file-scope declaration or import |
| `literal-types` | `zig-tidy.py --literal-check` | no rewritable typed struct or array literal |
| `source-layout` | `zig-tidy.py --check` | no pending blank-line, test-order or root-order rewrite |
| `test-registration` | `check-test-registration.py` | every internal lowering module is imported by the facade test block |
| `test-scope` | `check-test-scopes.py` | every lowering `test` is at file scope |
| `source-set-rebase` | `check-source-set-rebase.py` | merged pass spans equal per-file spans plus file offsets |
| `borrows` | `check-borrow-lifetimes.py` | value borrows do not outlive their storage |
| `view-liveness` | `check-air-view-liveness.py` | no `airOf` view is read after an append |
| `unwrap` | `check-optional-unwraps.py` | no `.?`, `unreachable` or eager type query in the lowering pass |
| `zir-lockstep` | `check-zir-data-lockstep.py` | `Zir.Inst.Data` and `Data.FieldEnum` stay in lockstep |
| `glossary` | `check-glossary-anchors.py` | every code anchor in `docs/glossary.md` resolves |
| `spec-refs` | `check-spec-refs.py` | tests state their constraint instead of citing spec numbers; allowlist only shrinks |
| `source-doc-refs` | `check-source-doc-refs.py` | compiler comments state rules instead of naming docs files |
| `import-boundaries` | `check-import-boundaries.py` | facade/internal import graph matches the boundary rule |
| `pub-visibility` | `check-pub-visibility.py` | every `pub` in the lowering pass is named from another file |
| `alloc-placement-reach` | `check-alloc-placement-reach.py` | alloc placement counts, reason lines and escape attribution match the pins |
| `alloc-load` | `check-alloc-load.py` | single-store alloc load forwarding and preheader placement match the pins |
| `placement-reach` | `check-placement-reach.py` | every placement gear is reachable and its counts match the pins |
| `dispatch-shape` | `check-dispatch-shape.py` | lowered zfn dispatch is a dense switch, not a computed address |
| `release-lowering` | `check-release-lowering.sh` | emitted-body checks hold under `-fstrip` and `-OReleaseFast` |
| `mode-scope` | `check-mode-scope.py` | `safety-only` markers remain true under `-OReleaseFast` |
| `zcall-frame-transfer` | `check-zcall-frame-transfer.py` | zcall hidden parameters transfer through frames as expected |
| `zcall-pc-store` | `check-zcall-pc-store.py` | caller pc is stored only on the yielded edge |
| `zcall-tail-cancel` | `check-zcall-tail-cancel.py` | pure-tail cancel-guard elision, weights and cold markers match the pins |
| `zcall-inline` | `check-zcall-inline.py` | eligible sites inline and denied sites keep their call edges |
| `param-crossing` | `check-param-crossing.py` | `param-crossing` events match stack/frame classification |
| `param-stack` | `check-param-stack.py` | `StackParams` tuple storage, merge and spawn tuple shapes match |
| `param-load` | `check-param-load.py` | frame and stack parameter loads sit at grouped anchors |
| `block-param-load` | `check-block-param-load.py` | block-parameter placement/load counts and phi/slot IR shapes match |
| `register-value-load` | `check-register-value-load.py` | spilled register values park at def and load at grouped anchors |
| `resume-value-load` | `check-resume-value-load.py` | direct and framed resume-value loads match grouped anchors |
| `call-result-load` | `check-call-result-load.py` | stack/frame call-result loads match grouped anchors; delegated calls lay no load |
| `zfn-abi-attrs` | `check-zfn-abi-attrs.py` | hidden parameter align/extent attributes match the regions they address |
| `branch-hints` | `check-branch-hint.py` | lowered branch hints keep weights and cold markers |
| `zfn-coverage` | `check-zfn-coverage.py` | lowered fuzz coverage points keep counters and PC entries |
| `zfn-debug-info` | `check-zfn-debug-info.py` | zfn parameter and local debug records stay named and homed |
| `zfn-debug-info-strip` | `check-zfn-debug-info-strip.py` | stripped modes emit no zfn debug records |
| `live-across-suspend-reach` | `check-live-across-suspend-reach.py` | loop-carried crossings remain visible in spill, slot, parameter and alloc events |
| `air-data` | `check-air-data-lockstep.py` | AIR payload schema, docs, walker, readers and writers agree |
| `walk` | `check-walk-lockstep.py` | operand-walk forms match upstream liveness and payload declarations |
| `body-containers` | `check-body-container-lockstep.py` | emitter, order check and body locators agree on container sets |
| `suspension-graph-arms` | `check-suspension-graph-arms.py` | suspension graph covers control-flow tags with exact arm sets |
| `role-coverage` | `check-role-coverage.py` | every tag is classified or allowlisted with a reason; closed gaps leave the allowlist |
| `tag-placement` | `check-tag-placement.py` | emitter arms, tag tables and debug-arm mirrors agree |
| `terminator-arms` | `check-terminator-arms.py` | explicit-terminator arms keep their split |
| `failure-origins` | `check-failure-origins.py` | `failure:` logs come only from helpers with one sticky writer and consumer |
| `log-schema` | `check-log-schema.py` | log event and field grammar stays closed and documented |
| `source-ast` | `check-source-ast-bridge.sh` | source bridge tests and baseline pass under the fork-version guard |
| `source-parsing` | `check-source-parsing.py` | tools use the AST bridge for source structure, not hand-written lexing or window bounds |
| `enum-casts` | `check-enum-casts.py` | fork-added chained enum casts carry a same-line invariant comment |

On-demand tools outside the default gate set:

| entry | role |
|---|---|
| `gates-tests.sh` | prove each gate rejects seeded violations and accepts clean boundaries |
| `gates/check-c-opt-flags.sh` | check C optimization-level forwarding and cache keys |

`gates/allowlist-guard-coverage.txt`, `gates/allowlist-role-coverage.txt` and
`gates/allowlist-spec-refs.txt` are gate allowlists. `gates/testdata/` holds the inputs consumed by
the production gates.

## lib/

| file | role |
|---|---|
| `dir.sh` | root discovery, run/cache/log directories, locks, pruning and `TMPDIR`; sourced by entries |
| `repo.py` | repository root discovery and path anchors for Python tools |
| `source-stamp.sh` | query the source fingerprint used for stale-compiler checks |
| `optimize-mode.sh` | parse the optimize mode and per-unit compile budget from `ZIG_CO_ZFLAGS` |
| `pins.py` | run a gate's corpus pins in a private log root and verify the run happened |
| `ir_facts.py` | parse pre-optimization LLVM IR for pointer, frame, load, store and reachability facts |
| `strip_comments.py` | blank Zig comments and string literals while preserving byte offsets |
| `mode_scope.py` | parse `// mode-scope:` directives and map optimize modes to runtime-safety state |
| `lowering_sources.py` | merged source set and span rebasing for the lowering pass |
| `pub_visibility.py` | analyze the lowering pass's external declarations and `pub` surface |

Shell helpers are kebab-case because entries source them by path; Python modules are snake_case
because they are imported by name.

## source-ast/

The bridge turns Zig source into an index of spans and facts, exposed to Python as JSON records.
`zig_source_ast_cli.zig` is the entry point; `zig_source_ast_index.zig`,
`zig_source_ast_facts.zig` and `zig_source_ast.zig` build the index and facts;
`zig_source_ast_client.py` is the Python loader (`load_file`, `load_files`, `SourceText`,
`find_container`, `fields_for_container`, `members_for_container`, `declarations`);
`air_facts.py` and `expression_facts.py` expose AIR payload and expression shapes;
`run.sh` builds and tests the bridge; `testdata/` holds the baseline fixtures.

## instruments/

Read-only measurement tools; each exits nonzero when it cannot answer or when its inputs disagree.

| tool | role |
|---|---|
| `frame-bytes.py` | frame group totals, promotion reasons, on-demand ratios and slot-reuse ceiling from a per-case lowering log |
| `loop-census.py` | per-zfn same-drive cycle and LoopInfo classification (`straight`, `natural`, `lost`) with loop-invariant work and `--lost-from` comparison |
| `slot-load-census.py` | resolve pre-opt IR loads to frame slots or allocas and report uses, stores and dead loads |
| `source-metrics.py` | function size, comment/code split, switch-arm lines, nesting and repeated-call findings from AST spans |
| `corpus-footprint.py` | task head and allocator size-class contribution to frame counts |
| `spawn-result.py` | compare spawn target return types with the unit's `ZContext.Result` |
| `zir-union-layout.zig` | print the hidden ZIR safety-tag offset and width |

## hand-run tools

| tool | writes | result |
|---|---|---|
| `fetch-upstream-baseline.sh` | `.git-upstream` | pinned upstream baseline and diff totals |
| `rename-identifiers.py` | source files | checked identifier renames and `--verify-sweep` |
| `extract-declarations.py` | source files | byte-exact declaration moves from a manifest |
| `zig-tidy.py` | lowering pass sources | layout, literal, order, dead-declaration and literal checks |
| `audit-pub-visibility.py` | lowering pass sources | report or apply surplus `pub` removals |
| `gen-case-batches.py` | `tests/.z-batch-*.zig` and plan | batch roots and `case -> unit -> run_arg` plan |
| `shape-matrix.py` | `tests-shape/` | generate, run, report or measure the shape matrix |
| `gen-perf-probe.py` | `tests-probe/` | depth or suspend-point perf probes |

Options and exit status are in each tool's `--help` or docstring.
