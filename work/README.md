# work

Inventory of the `work/` tree. Cross-cutting layout, cache, logging, script and naming contracts
live in the documents indexed by `docs/README.md`; each tool's header or docstring owns its exact
criterion and options.

| directory | what it holds |
|---|---|
| `gates/` | one file per gate `gates.sh` runs, plus allowlists and the fixtures under `testdata/` |
| `gates-tests/` | gate-test case registry, fixtures and runner used by `gates-tests.sh` |
| `lib/` | shared helpers sourced or imported by tools |
| `source-ast/` | the Zig source-index bridge, its client, fixtures and test runner |
| `instruments/` | read-only measurement tools |
| `work/` root | entry points and hand-run tools |

## Entries

`run-tests.sh`, `run-reject.sh`, `run-probe.sh`, `run-bug.sh` and `run-shape.sh` drive the shared
`run.sh` engine and take `[-jN] [keyword...]`. A matrix run keeps its transcript and per-case
evidence under `work/log/run-<suite>-<stamp>/`; instruments and one-off scratch output go under
`work/tmp/`.

| entry | role |
|---|---|
| `build.sh` | build `build/stage3/bin/zig`: auto, `--full` (CMake) or `--incremental`; runs `gates.sh --preflight` before compiling when a suitable stage3 exists |
| `gates.sh` | run the gates (`--list`, `--only`, `--quick`, `--preflight`, `-jN`); summary verdict is `pass/red/skip` |
| `gates-tests.sh` | run the gate tests (`--only`, `--list`, `--check-names`); summary verdict is `pass/fail/skip` |
| `run.sh` | serve as the shared matrix engine for the five suite wrappers; direct invocation exits 2 |
| `run-tests.sh` | run the `tests/` forward matrix after generating batch roots and the plan |
| `run-reject.sh` | run `tests-reject/` reverse matrix |
| `run-probe.sh` | run `tests-probe/*.zig` probe matrix |
| `run-bug.sh` | run `tests-bug/` expected-crash matrix |
| `run-shape.sh` | generate, run and report the shape matrix through `shape-matrix.py` |
| `run-unit.sh` | run `zig build test-unit` (optional `[filter]`) through the shared run directory, lock, cache and prune layout |
| `run-cross-targets.sh` | run the cross-compile capability matrix over `tests-probe/cross-targets/`; options in the script header; requires `qemu`, Node, `flock` and `file` |
| `run-coroutine-cost.sh` | run the per-task memory and per-resume probe over `tests-probe/coroutine-cost/`; print the table to stdout and write temporary binaries under `work/tmp/` |
| `probe-zfn-debug.sh` | run the gdb end-to-end probe for the zfn debug corpus; skip when gdb is absent |
| `fetch-upstream-baseline.sh` | maintain `.git-upstream` at the pinned upstream tag and print divergence totals |
| `rename-identifiers.py` | rename identifiers on word boundaries in source files with per-file round-trip proof and `--verify-sweep` |
| `extract-declarations.py` | move declarations byte-exactly from a TSV manifest; dry-run by default, `--apply` writes |
| `zig-tidy.py` | normalize layout, literal style and declaration order; check dead declarations and typed literals in lowering-pass sources |
| `audit-pub-visibility.py` | report and optionally remove surplus `pub` declarations in the lowering pass; back the `pub-visibility` gate |
| `gen-case-batches.py` | generate `tests/.z-batch-*.zig` batch roots and the case plan for `run-tests.sh`; also accepts `--check`, `--plan`, `--no-batch` and `--gc` |
| `shape-matrix.py` | drive the shape matrix over `tests-shape/`: `gen`, `run`, `report`, `metrics` and `list` |
| `gen-perf-probe.py` | generate depth or suspend-point perf probes under `tests-probe/` |

## Gates

Each gate prints its own verdict and reason. `gates.sh` runs them in parallel, logs each gate under
`work/log/run-gates-<stamp>/`, and reports one summary. The three transcript readers (`annot`,
`dup`, `z-unlowered`) need `work/log/run-reject`; when it is absent, they are skipped and the
runner exits 2. The `--quick` and `--preflight` profiles are feedback subsets; the default full run
is the acceptance verdict.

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
| `cache-isolation` | `check-cache-isolation.sh` | compiles write only project caches |
| `cache-lock` | `check-cache-lock.sh` | per-group flock refuses, releases, and lets nested owners reuse parent groups only |
| `ir-verifier` | `check-ir-verifier.py` | LLVM assertions stay on and both `VerifierPass` sites remain active |
| `build-config` | `check-build-config.sh` | build-system options, stage3 arguments and CMake option pairing stay aligned |
| `build-summary` | `check-build-summary-default.sh` | `zig build` default summary and help text stay as documented |
| `c-opt` | `check-c-opt-flags.sh` | C/C++ optimization-level forwarding and cache keys |
| `main-module-context` | `check-main-module-context.sh` | `ZContext` comes from `main_mod`; reserved import-name behavior matches the contract |
| `unused-decls` | `zig-tidy.py --unused-decls` | no unreachable file-scope declaration or import |
| `literal-types` | `zig-tidy.py --literal-check` | no rewritable typed struct or array literal |
| `source-layout` | `zig-tidy.py --check` | no pending blank-line, test-order or root-order rewrite |
| `test-registration` | `check-test-registration.py` | every internal lowering module is imported by the facade test block |
| `test-scope` | `check-test-scopes.py` | every lowering `test` is at file scope |
| `source-set-rebase` | `check-source-set-rebase.py` | merged pass spans equal per-file spans plus file offsets |
| `borrows` | `check-borrow-lifetimes.py` | value borrows stay within their storage lifetime |
| `view-liveness` | `check-air-view-liveness.py` | no `airOf` view is read after an append |
| `unwrap` | `check-optional-unwraps.py` | no `.?`, `unreachable` or eager type query in the lowering pass |
| `zir-lockstep` | `check-zir-data-lockstep.py` | `Zir.Inst.Data` and `Data.FieldEnum` stay in lockstep |
| `glossary` | `check-glossary-anchors.py` | every code anchor in `docs/glossary.md` resolves |
| `spec-refs` | `check-spec-refs.py` | tests state their constraint directly; the allowlist of spec-number citations only shrinks |
| `source-doc-refs` | `check-source-doc-refs.py` | compiler comments state rules directly; doc-file names in comments fail the gate |
| `import-boundaries` | `check-import-boundaries.py` | facade/internal import graph matches the boundary rule |
| `pub-visibility` | `check-pub-visibility.py` | every `pub` in the lowering pass is named from another file |
| `alloc-placement-reach` | `check-alloc-placement-reach.py` | alloc placement counts, reason lines and escape attribution match the pins |
| `alloc-load` | `check-alloc-load.py` | single-store alloc load forwarding and preheader placement match the pins |
| `placement-reach` | `check-placement-reach.py` | every placement gear is reachable and its counts match the pins |
| `dispatch-shape` | `check-dispatch-shape.py` | lowered zfn dispatch is a dense switch |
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
| `source-parsing` | `check-source-parsing.py` | tools query source structure through the AST bridge; hand-written lexing and window bounds fail the gate |
| `enum-casts` | `check-enum-casts.py` | fork-added chained enum casts carry a same-line invariant comment |

## lib/

| file | role |
|---|---|
| `dir.sh` | provide root discovery, run/cache/log directories, locks, pruning and `TMPDIR`; sourced by entries |
| `repo.py` | discover the repository root and define path anchors for Python tools |
| `source-stamp.sh` | query the source fingerprint used for stale-compiler checks |
| `optimize-mode.sh` | parse the optimize mode and per-unit compile budget from `ZIG_CO_ZFLAGS` |
| `pins.py` | run a gate's corpus pins in a private log root and verify the run happened |
| `ir_facts.py` | parse pre-optimization LLVM IR for pointer, frame, load, store and reachability facts |
| `strip_comments.py` | blank Zig comments and string literals while preserving byte offsets |
| `mode_scope.py` | parse `// mode-scope:` directives and map optimize modes to runtime-safety state |
| `lowering_sources.py` | merge the source set and rebase spans for the lowering pass |
| `pub_visibility.py` | analyze the lowering pass's external declarations and `pub` surface |

Shell helpers are kebab-case because entries source them by path; Python modules are snake_case
because they are imported by name.

## source-ast/

The bridge indexes Zig source into spans and facts and exposes them to Python as JSON records.

| entry | role |
|---|---|
| `zig_source_ast_cli.zig` | CLI entry point rendering the JSON index |
| `zig_source_ast.zig` | shared `Document`, `Span` and AST node-span helpers |
| `zig_source_ast_index.zig` | declaration, container, function and control-flow facts |
| `zig_source_ast_facts.zig` | expression and token-span facts |
| `zig_source_ast_client.py` | Python loader and query helpers (`load_file`, `load_files`, `SourceText`, `find_container`, `fields_for_container`, `members_for_container`, `declarations`) |
| `air_facts.py` | AIR tag documentation and extra-struct field queries over AST facts |
| `expression_facts.py` | expression-fact queries for one source file |
| `run.sh` | bridge builder and test runner under the fork-version guard |
| `testdata/` | baseline fixtures |

## instruments/

Read-only measurement tools; each exits nonzero when it cannot answer or when its inputs disagree.

| tool | role |
|---|---|
| `frame-bytes.py` | report frame group totals, promotion reasons, on-demand ratios and the slot-reuse ceiling from a per-case lowering log |
| `loop-census.py` | classify per-zfn same-drive cycles and LoopInfo states (`straight`, `natural`, `lost`), with loop-invariant work and `--lost-from` comparison |
| `slot-load-census.py` | resolve pre-opt IR loads to frame slots or allocas and report uses, stores and dead loads |
| `source-metrics.py` | report function size, comment/code split, switch-arm lines, nesting and repeated-call findings from AST spans |
| `corpus-footprint.py` | report task-head and allocator size-class contributions to frame counts |
| `spawn-result.py` | compare spawn target return types with the unit's `ZContext.Result` |
| `zir-union-layout.zig` | print the hidden ZIR safety-tag offset and width |
